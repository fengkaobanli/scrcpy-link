//
//  MultiIPEndpointResolutionTests.swift
//  Scrcpy Remote Tests
//
//  Unit tests covering structured multi-endpoint migration (no 8-item cap),
//  LAN + Tailscale consolidation under one physical device, mDNS multi-NIC
//  address preservation, IPv6 bracketing/parsing, strict no-speculative-5555
//  candidate aggregation, tiered concurrent LAN probing, optional Tailscale
//  fallback, manual-retry fallback on total failure, non-destructive success
//  recording (never overwrites primary, previews last connected), and
//  Tailscale ADB latency parameter override fix.
//

import Foundation
import Testing
@testable import Scrcpy_Remote

@Suite(.serialized)
struct MultiIPEndpointResolutionTests {

    // MARK: - 1. Structured Model & Lossless Legacy JSON Migration (No 8-Item Cap)

    @Test func legacySessionMigration_preservesMoreThanEightEndpointsLosslessly() throws {
        let id = UUID()
        let legacyKnown = (1...12).map { "192.168.1.\(10 + $0):\(38000 + $0)" }
        let jsonObject: [String: Any] = [
            "id": id.uuidString,
            "host": "adb://192.168.1.10",
            "port": "38000",
            "sessionName": "My Phone",
            "useTailscale": false,
            "knownEndpoints": legacyKnown,
            "vncOptions": [:],
            "adbOptions": [:]
        ]
        let data = try JSONSerialization.data(withJSONObject: jsonObject)
        let decoded = try JSONDecoder().decode(ScrcpySessionModel.self, from: data)

        // Original primary + 12 legacy endpoints = 13 total (old 8-item cap completely removed!)
        #expect(decoded.allSavedEndpoints.count == 13)
        #expect(decoded.normalizedKnownEndpoints.count == 13)
        #expect(decoded.hostReal == "192.168.1.10")
        #expect(decoded.port == "38000")
        #expect(decoded.normalizedKnownEndpoints.contains("192.168.1.22:38012"))
        #expect(decoded.autoFallbackToTailscale == true)
    }

    // MARK: - 2. IPv6 Formatting & Parsing

    @Test func addressFormattingAndParsing_handlesIPv4IPv6AndHostnames() {
        #expect(DeviceEndpointAddress.formatSerial(host: "192.168.1.50", port: 5555) == "192.168.1.50:5555")
        #expect(DeviceEndpointAddress.formatSerial(host: "adb://[2001:db8::1]", port: 38123) == "[2001:db8::1]:38123")
        #expect(DeviceEndpointAddress.formatSerial(host: "fd7a:115c:a1e0::1234", port: 5555) == "[fd7a:115c:a1e0::1234]:5555")
        #expect(DeviceEndpointAddress.formatSerial(host: "fe80::1%en0", port: "5555") == "[fe80::1]:5555")

        let parsedV4 = DeviceEndpointAddress.parseEndpointString("192.168.1.50:5555")
        #expect(parsedV4?.host == "192.168.1.50")
        #expect(parsedV4?.port == 5555)

        let parsedV6 = DeviceEndpointAddress.parseEndpointString("adb://[fd7a:115c:a1e0::1]:39111")
        #expect(parsedV6?.host == "fd7a:115c:a1e0::1")
        #expect(parsedV6?.port == 39111)

        let parsedHost = DeviceEndpointAddress.parseEndpointString("my-pixel.ts.net:5555")
        #expect(parsedHost?.host == "my-pixel.ts.net")
        #expect(parsedHost?.port == 5555)

        // Reject unbracketed IPv6 or invalid port
        #expect(DeviceEndpointAddress.parseEndpointString("fd7a:115c:a1e0::1:5555") == nil)
        #expect(DeviceEndpointAddress.parseEndpointString("192.168.1.50:99999") == nil)

        #expect(DeviceEndpointAddress.looksLikeTailscaleHost("100.101.20.3") == true)
        #expect(DeviceEndpointAddress.looksLikeTailscaleHost("pixel.tail1234.ts.net") == true)
        #expect(DeviceEndpointAddress.looksLikeTailscaleHost("192.168.1.50") == false)
    }

    // MARK: - 3. LAN + Tailscale Unified Device Consolidation

    @Test func consolidate_mergesLANAndTailscaleCardsSharingCanonicalDeviceKey() {
        let lanCard = ScrcpySessionModel(host: "adb://192.168.1.50", port: "38123", sessionName: "主力机")
        lanCard.hasCustomSessionName = true
        lanCard.groupName = "Daily"
        lanCard.deviceCanonicalKey = "serial:abc12345"
        lanCard.useTailscale = false
        lanCard.lastConnectedAt = Date(timeIntervalSince1970: 1_700_000_000)

        let tsCard = ScrcpySessionModel(host: "adb://100.88.12.34", port: "5555", sessionName: "")
        tsCard.deviceCanonicalKey = "serial:abc12345"
        tsCard.useTailscale = true
        tsCard.lastConnectedAt = Date(timeIntervalSince1970: 1_700_050_000)

        let otherDevice = ScrcpySessionModel(host: "adb://100.88.99.99", port: "5555", sessionName: "Other")
        otherDevice.deviceCanonicalKey = "serial:zzz99999"
        otherDevice.useTailscale = true

        let res = SessionDeviceIdentityOperations.consolidate([lanCard, tsCard, otherDevice])
        #expect(res.didMerge == true)
        #expect(res.sessions.count == 2)

        let merged = res.sessions.first { $0.effectiveCanonicalDeviceKey == "serial:abc12345" }
        #expect(merged != nil)
        #expect(merged?.sessionName == "主力机")
        #expect(merged?.normalizedGroupName == "Daily")
        #expect(merged?.hostReal == "192.168.1.50")
        #expect(merged?.port == "38123")
        #expect(merged?.autoFallbackToTailscale == true)
        #expect(merged?.hasTailscaleEndpoint == true)

        let eps = merged?.allSavedEndpoints ?? []
        #expect(eps.contains { $0.host == "192.168.1.50" && $0.port == 38123 && $0.transport == .lan })
        #expect(eps.contains { $0.host == "100.88.12.34" && $0.port == 5555 && $0.transport == .tailscale })
    }

    // MARK: - 4. mDNS Multi-NIC Address Preservation

    @Test func selectAllUsableAddresses_preservesMultipleIPv4AndIPv6WithoutDroppingExtras() {
        let raw = [
            "127.0.0.1",
            "fe80::1%en0",
            "2001:db8::42%en0",
            "169.254.10.2",
            "192.168.1.50",
            "10.0.0.88",
            "192.168.1.50" // duplicate
        ]
        let usable = LANSubnetScannerMath.selectAllUsableAddresses(from: raw)
        #expect(usable == ["192.168.1.50", "10.0.0.88", "2001:db8::42"])

        let svc = DiscoveredADBService(
            kind: .tlsConnect,
            serviceName: "adb-SER999-abc123",
            host: "192.168.1.50",
            port: 39456,
            txtRecord: [:],
            discoveredAt: Date(),
            alternateEndpoints: ["10.0.0.88:39456", "[2001:db8::42]:39456"]
        )
        let endpoints = svc.structuredEndpoints
        #expect(endpoints.count == 3)
        #expect(endpoints.map(\.formattedSerial) == [
            "192.168.1.50:39456",
            "10.0.0.88:39456",
            "[2001:db8::42]:39456"
        ])
    }

    // MARK: - 5. Candidate Aggregation Strictly Never Guesses Unsaved :5555

    @Test func collectCandidates_neverSpeculativelyAddsPort5555() {
        let session = ScrcpySessionModel(host: "adb://192.168.1.50", port: "38123", sessionName: "Pixel")
        session.upsertEndpoint(
            DeviceEndpoint(host: "100.90.1.2", port: 41000, transport: .tailscale, source: .tailscale),
            promotePrimary: false
        )
        let liveDiscovered = [
            DeviceEndpoint(host: "192.168.1.50", port: 42999, transport: .lan, source: .mdnsTLS, lastSeenAt: Date())
        ]

        let candidates = DeviceEndpointResolver.collectCandidates(for: session, discoveredEndpoints: liveDiscovered)
        let serials = candidates.map(\.endpoint.formattedSerial)

        #expect(serials.count == 3)
        #expect(serials.contains("192.168.1.50:38123"))
        #expect(serials.contains("192.168.1.50:42999"))
        #expect(serials.contains("100.90.1.2:41000"))
        #expect(!serials.contains("192.168.1.50:5555"))
    }

    // MARK: - 6. Tiered Concurrent Probing, Fallback & Unauthorized Short-Circuit

    @Test func resolveForConnection_selectsReachableLANAndFallsBackOnOffline() async {
        let session = ScrcpySessionModel(host: "adb://192.168.1.10", port: "38001", sessionName: "OnePlus")
        session.upsertEndpoint(
            DeviceEndpoint(host: "192.168.1.20", port: 38002, transport: .lan, source: .manual),
            promotePrimary: false
        )
        let liveMDNS = DeviceEndpoint(host: "192.168.1.30", port: 41234, transport: .lan, source: .mdnsTLS, lastSeenAt: Date())

        var disconnectedSerials: [String] = []
        let deps = DeviceEndpointResolverDependencies(
            tcpProbe: { host, port, _ in
                if host == "192.168.1.10" { return nil }       // dead primary
                if host == "192.168.1.30" { return 4.0 }       // live mDNS, but ADB offline -> should disconnect & fallback
                if host == "192.168.1.20" && port == 38002 { return 8.0 } // healthy fallback!
                return nil
            },
            localADBTransportCheck: { _ in false },
            adbConnectCheck: { serial, _ in
                if serial == "192.168.1.30:41234" { return .offline("device offline") }
                if serial == "192.168.1.20:38002" { return .connected }
                return .failed("unreachable")
            },
            adbDisconnect: { serial in
                disconnectedSerials.append(serial)
            },
            isTailscaleConfigured: { false },
            setupTailscaleTunnel: { _, _, _ in nil },
            discoveredEndpointsProvider: { _ in [liveMDNS] }
        )

        let resolver = DeviceEndpointResolver(dependencies: deps)
        let outcome = await resolver.resolveForConnection(session: session)

        switch outcome {
        case .resolved(let ep, let info, _, _):
            #expect(ep.formattedSerial == "192.168.1.20:38002")
            #expect(info.host == "192.168.1.20")
            #expect(info.port == "38002")
            #expect(info.isUsingTailscale == false)
        default:
            Issue.record("Expected resolved fallback LAN endpoint, got \(outcome)")
        }
        #expect(disconnectedSerials.contains("192.168.1.30:41234"))
    }

    @Test func resolveForConnection_respectsTailscaleAutoFallbackSwitchAndManualSelectionOnTotalFailure() async {
        let session = ScrcpySessionModel(host: "adb://192.168.1.10", port: "38001", sessionName: "OnePlus")
        let tsEndpoint = DeviceEndpoint(host: "100.77.88.99", port: 5555, transport: .tailscale, source: .tailscale)
        session.upsertEndpoint(tsEndpoint, promotePrimary: false)

        // Case A: autoFallbackToTailscale == true -> falls back to Tailscale and succeeds
        session.autoFallbackToTailscale = true
        var tailscaleInvoked = false
        let depsEnabled = DeviceEndpointResolverDependencies(
            tcpProbe: { _, _, _ in nil },
            localADBTransportCheck: { _ in false },
            adbConnectCheck: { serial, _ in
                serial == "127.0.0.1:21234" ? .connected : .failed("fail")
            },
            adbDisconnect: { _ in },
            isTailscaleConfigured: { true },
            setupTailscaleTunnel: { _, remoteHost, remotePort in
                tailscaleInvoked = true
                return NetworkConnectionInfo(
                    host: "127.0.0.1",
                    port: "21234",
                    isUsingTailscale: true,
                    originalHost: remoteHost,
                    originalPort: String(remotePort),
                    localForwardPort: 21234
                )
            },
            discoveredEndpointsProvider: { _ in [] }
        )

        let outcomeA = await DeviceEndpointResolver(dependencies: depsEnabled).resolveForConnection(session: session)
        #expect(tailscaleInvoked == true)
        if case .resolved(let ep, let info, _, _) = outcomeA {
            #expect(ep.transport == .tailscale)
            #expect(info.isUsingTailscale == true)
            #expect(info.originalHost == "100.77.88.99")
        } else {
            Issue.record("Expected Tailscale fallback success when autoFallbackToTailscale=true")
        }

        // Case B: autoFallbackToTailscale == false -> MUST NOT auto-invoke Tailscale;
        // instead transitions to `.requiresManualSelection` listing ALL saved endpoints!
        session.autoFallbackToTailscale = false
        tailscaleInvoked = false
        let outcomeB = await DeviceEndpointResolver(dependencies: depsEnabled).resolveForConnection(session: session)
        #expect(tailscaleInvoked == false)
        if case .requiresManualSelection(let candidates, _) = outcomeB {
            #expect(candidates.count == 2)
            #expect(candidates.contains { $0.endpoint.formattedSerial == "192.168.1.10:38001" })
            #expect(candidates.contains { $0.endpoint.formattedSerial == "100.77.88.99:5555" && $0.endpoint.transport == .tailscale })
        } else {
            Issue.record("Expected .requiresManualSelection when LAN fails and autoFallbackToTailscale=false")
        }

        // Case C: User manually taps the Tailscale endpoint from the manual retry list -> succeeds directly!
        let outcomeC = await DeviceEndpointResolver(dependencies: depsEnabled).resolveForConnection(
            session: session,
            forcedEndpoint: tsEndpoint
        )
        #expect(tailscaleInvoked == true)
        if case .resolved(let ep, let info, _, _) = outcomeC {
            #expect(ep.formattedSerial == "100.77.88.99:5555")
            #expect(info.isUsingTailscale == true)
        } else {
            Issue.record("Expected manual Tailscale retry to resolve")
        }

        // Case D: Manual single-endpoint retry fails -> returns final `.failed` error (not looping manual selection)
        let depsAllFail = DeviceEndpointResolverDependencies(
            tcpProbe: { _, _, _ in nil },
            localADBTransportCheck: { _ in false },
            adbConnectCheck: { _, _ in .failed("refused") },
            adbDisconnect: { _ in },
            isTailscaleConfigured: { true },
            setupTailscaleTunnel: { _, _, _ in nil },
            discoveredEndpointsProvider: { _ in [] }
        )
        let outcomeD = await DeviceEndpointResolver(dependencies: depsAllFail).resolveForConnection(
            session: session,
            forcedEndpoint: tsEndpoint
        )
        if case .failed(let ep, _) = outcomeD {
            #expect(ep?.formattedSerial == "100.77.88.99:5555")
        } else {
            Issue.record("Expected final .failed when manual single-endpoint retry fails")
        }
    }

    // MARK: - 7. Success Recording Never Overwrites Original Primary & Previews Last Connected

    @Test func recordSuccessfulEndpoint_preservesOriginalPrimaryAndPreviewsLastConnected() {
        let session = ScrcpySessionModel(host: "adb://192.168.1.10", port: "5555", sessionName: "Work Phone")
        #expect(session.preferredDisplayAddress == "192.168.1.10:5555")

        let liveMDNS = DeviceEndpoint(
            host: "192.168.1.20",
            port: 39876,
            transport: .lan,
            source: .mdnsTLS
        )
        session.recordSuccessfulEndpoint(liveMDNS, at: Date())

        // Original primary MUST stay untouched!
        #expect(session.hostReal == "192.168.1.10")
        #expect(session.port == "5555")
        #expect(session.primaryEndpoint?.formattedSerial == "192.168.1.10:5555")

        // Card preview MUST prioritize last connected endpoint!
        #expect(session.lastConnectedEndpoint == "192.168.1.20:39876")
        #expect(session.preferredDisplayAddress == "192.168.1.20:39876")
        #expect(ScrcpySession(sessionModel: session).addressDisplay == "192.168.1.20:39876")

        // Both original primary and newly connected endpoint exist in allSavedEndpoints
        let allSerials = session.allSavedEndpoints.map(\.formattedSerial)
        #expect(allSerials.contains("192.168.1.10:5555"))
        #expect(allSerials.contains("192.168.1.20:39876"))
    }

    // MARK: - 8. Home Latency Test Dict Fix for Tailscale ADB Forward

    @Test func latencyTestSessionDictionary_usesResolvedForwardedHostAndPort() {
        let session = ScrcpySessionModel(host: "adb://100.77.88.99", port: "5555", sessionName: "Remote TS")
        session.useTailscale = true

        let dict = SessionsView.latencyTestSessionDictionary(
            for: session,
            resolvedHost: "127.0.0.1",
            resolvedPort: "20456"
        )
        #expect(dict["hostReal"] as? String == "127.0.0.1")
        #expect(dict["port"] as? String == "20456")
    }

    // MARK: - 9. Same-IP Different Ports Strictly Collapse to 1 Entry (Per (transport, host))

    @Test func sameIPDifferentPorts_collapseStrictlyToSingleLatestEndpoint() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let session = ScrcpySessionModel(host: "adb://192.168.1.50", port: "38123", sessionName: "OnePlus")

        session.upsertEndpoint(
            DeviceEndpoint(host: "192.168.1.50", port: 41289, transport: .lan, source: .mdnsTLS, lastSeenAt: t0.addingTimeInterval(10)),
            promotePrimary: false
        )
        session.upsertEndpoint(
            DeviceEndpoint(host: "192.168.1.50", port: 5555, transport: .lan, source: .lan5555, lastSeenAt: t0.addingTimeInterval(20)),
            promotePrimary: false
        )
        session.upsertEndpoint(
            DeviceEndpoint(host: "192.168.1.50", port: 44901, transport: .lan, source: .mdnsTLS, lastSeenAt: t0.addingTimeInterval(30)),
            promotePrimary: false
        )

        let saved = session.allSavedEndpoints
        #expect(saved.count == 1)
        #expect(saved.first?.host == "192.168.1.50")
        #expect(saved.first?.port == 44901)
        #expect(saved.first?.source == .mdnsTLS)
        #expect(session.normalizedKnownEndpoints == ["192.168.1.50:44901"])
    }

    @Test func differentIPs_homeCompanyAndTailscaleEachKeepSingleEntry() {
        let now = Date()
        let session = ScrcpySessionModel(host: "adb://192.168.1.50", port: "38123", sessionName: "Daily Phone")
        session.upsertEndpoint(
            DeviceEndpoint(host: "10.0.2.88", port: 41000, transport: .lan, source: .mdnsTLS, lastSeenAt: now),
            promotePrimary: false
        )
        session.upsertEndpoint(
            DeviceEndpoint(host: "100.77.88.99", port: 5555, transport: .tailscale, source: .tailscale, lastSeenAt: now),
            promotePrimary: false
        )
        // Rotate port on the home IP -> total unique IPs must stay 3!
        session.upsertEndpoint(
            DeviceEndpoint(host: "192.168.1.50", port: 45123, transport: .lan, source: .mdnsTLS, lastSeenAt: now.addingTimeInterval(60)),
            promotePrimary: false
        )

        #expect(session.allSavedEndpoints.count == 3)
        let display = DeviceEndpointResolver.collectDisplayEndpoints(for: session, discoveredEndpoints: [])
        #expect(display.count == 3)
        #expect(display.contains { $0.endpoint.host == "192.168.1.50" && $0.endpoint.port == 45123 })
        #expect(display.contains { $0.endpoint.host == "10.0.2.88" && $0.endpoint.port == 41000 })
        #expect(display.contains { $0.endpoint.host == "100.77.88.99" && $0.endpoint.port == 5555 && $0.endpoint.transport == .tailscale })
    }

    @Test func legacyMigration_cleansDuplicateZombiePortsOnSameIP() throws {
        let id = UUID()
        let jsonObject: [String: Any] = [
            "id": id.uuidString,
            "host": "adb://192.168.1.50",
            "port": "44901",
            "sessionName": "Legacy Zombie Ports",
            "useTailscale": false,
            "knownEndpoints": [
                "192.168.1.50:44901",
                "192.168.1.50:41289",
                "192.168.1.50:38123",
                "192.168.1.50:5555",
                "10.0.0.88:42000",
                "10.0.0.88:39000"
            ],
            "vncOptions": [:],
            "adbOptions": [:]
        ]
        let data = try JSONSerialization.data(withJSONObject: jsonObject)
        let decoded = try JSONDecoder().decode(ScrcpySessionModel.self, from: data)

        #expect(decoded.allSavedEndpoints.count == 2)
        #expect(decoded.allSavedEndpoints.contains { $0.host == "192.168.1.50" && $0.port == 44901 })
        #expect(decoded.allSavedEndpoints.contains { $0.host == "10.0.0.88" && $0.port == 42000 })
    }

    @Test func sameIPDifferentMDNSServiceNames_mergeAndGuardConflictingCanonicalKeys() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Case A: Same IP, rotated mDNS service name & port (one lacks canonical key) -> MUST merge to 1 card & 1 IP row!
        let savedManual = ScrcpySessionModel(host: "adb://192.168.1.50", port: "38123", sessionName: "My Android")
        savedManual.hasCustomSessionName = true
        savedManual.discoveryServiceName = "adb-OLD-service"
        savedManual.lastConnectedAt = t0

        let rotatedMDNS = ScrcpySessionModel(host: "adb://192.168.1.50", port: "44901", sessionName: "")
        rotatedMDNS.discoverySource = "mdns_tls"
        rotatedMDNS.discoveryServiceName = "adb-SER999-new999"
        rotatedMDNS.deviceCanonicalKey = "serial:ser999"
        rotatedMDNS.lastConnectedAt = t0.addingTimeInterval(120)

        let mergedResult = SessionDeviceIdentityOperations.consolidate([savedManual, rotatedMDNS])
        #expect(mergedResult.didMerge == true)
        #expect(mergedResult.sessions.count == 1)
        #expect(mergedResult.sessions[0].sessionName == "My Android")
        #expect(mergedResult.sessions[0].allSavedEndpoints.count == 1)
        #expect(mergedResult.sessions[0].allSavedEndpoints[0].formattedSerial == "192.168.1.50:44901")

        // Case B: Two physical devices with DIFFERENT canonical keys happen to share the same DHCP IP -> MUST NOT merge!
        let phoneA = ScrcpySessionModel(host: "adb://192.168.1.50", port: "5555", sessionName: "Phone A")
        phoneA.deviceCanonicalKey = "serial:phone_a"
        let phoneB = ScrcpySessionModel(host: "adb://192.168.1.50", port: "44901", sessionName: "Phone B")
        phoneB.deviceCanonicalKey = "serial:phone_b"

        let guardedResult = SessionDeviceIdentityOperations.consolidate([phoneA, phoneB])
        #expect(guardedResult.sessions.count == 2)

        // matchingSavedSession must also respect canonical key conflict guard
        let discoveredForB = DiscoveredADBService(
            kind: .tlsConnect,
            serviceName: "adb-PHONE_B-xyz123",
            host: "192.168.1.50",
            port: 46000,
            txtRecord: [:],
            discoveredAt: Date()
        )
        let matched = ADBDiscoveryService.shared.matchingSavedSession(for: discoveredForB, in: [phoneA])
        #expect(matched == nil)
    }

    @Test func displayEndpoints_prefersLiveRotatedMDNSPortOverOlderSavedPortOnSameIP() {
        let yesterday = Date().addingTimeInterval(-86_400)
        let now = Date()
        let session = ScrcpySessionModel(host: "adb://192.168.1.50", port: "38123", sessionName: "OnePlus")
        session.recordSuccessfulEndpoint(
            DeviceEndpoint(host: "192.168.1.50", port: 38123, transport: .lan, source: .mdnsTLS),
            at: yesterday
        )

        let liveRotated = DeviceEndpoint(
            host: "192.168.1.50",
            port: 44901,
            transport: .lan,
            source: .mdnsTLS,
            lastSeenAt: now
        )
        let display = DeviceEndpointResolver.collectDisplayEndpoints(for: session, discoveredEndpoints: [liveRotated])
        #expect(display.count == 1)
        #expect(display[0].endpoint.formattedSerial == "192.168.1.50:44901")
        #expect(display[0].isLiveDiscovered == true)
        #expect(display[0].isLastConnected == true)
    }
}
