//
//  DeviceEndpointResolver.swift
//  Scrcpy Remote
//
//  Structured multi-endpoint model (`DeviceEndpoint`) and unified lock-free
//  endpoint discovery / tiered probing / fallback engine shared across all
//  ADB and VNC entry points (main stream, app launcher, multi-window,
//  encoder probe, device identity probe, ecosystem check, latency test).
//

import Darwin
import Foundation

// MARK: - Structured Multi-Endpoint Model

public enum EndpointTransport: String, Codable, CaseIterable, Hashable, Sendable {
    case lan = "lan"
    case tailscale = "tailscale"

    public var localizedTitle: String {
        switch self {
        case .lan:
            return NSLocalizedString("LAN", comment: "Endpoint transport badge: local network")
        case .tailscale:
            return "Tailscale"
        }
    }

    public var symbolName: String {
        switch self {
        case .lan:
            return "wifi"
        case .tailscale:
            return "network"
        }
    }
}

public enum EndpointSource: String, Codable, CaseIterable, Hashable, Sendable {
    case manual = "manual"
    case mdnsTLS = "mdns_tls"
    case mdnsLegacy = "mdns_legacy"
    case lan5555 = "lan_5555"
    case qrPaired = "qr_paired"
    case tailscale = "tailscale"

    public static func from(discoverySource: String?, transport: EndpointTransport) -> EndpointSource {
        if transport == .tailscale {
            return .tailscale
        }
        guard let raw = discoverySource?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return .manual
        }
        switch raw {
        case "mdns_tls": return .mdnsTLS
        case "mdns_legacy": return .mdnsLegacy
        case "lan_5555": return .lan5555
        case "qr_paired": return .qrPaired
        case "tailscale": return .tailscale
        default: return .manual
        }
    }

    public var localizedBadgeTitle: String {
        switch self {
        case .manual:
            return NSLocalizedString("Manual", comment: "Endpoint source badge: manually configured")
        case .mdnsTLS:
            return NSLocalizedString("Wireless ADB", comment: "Discovery source badge: mDNS TLS wireless debugging")
        case .mdnsLegacy:
            return NSLocalizedString("mDNS ADB", comment: "Discovery source badge: legacy _adb._tcp.")
        case .lan5555:
            return NSLocalizedString("LAN 5555", comment: "Discovery source badge: subnet port 5555 scan")
        case .qrPaired:
            return NSLocalizedString("QR Paired", comment: "Endpoint source badge: QR paired wireless debugging")
        case .tailscale:
            return "Tailscale"
        }
    }

    /// Higher rank indicates more specific / authoritative discovery metadata.
    var specificityRank: Int {
        switch self {
        case .mdnsTLS: return 5
        case .qrPaired: return 4
        case .mdnsLegacy: return 3
        case .lan5555: return 2
        case .tailscale: return 2
        case .manual: return 1
        }
    }
}

public struct DeviceEndpoint: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var host: String
    public var port: Int
    public var transport: EndpointTransport
    public var source: EndpointSource
    public var lastSuccessAt: Date?
    public var lastSeenAt: Date?

    public init(
        host: String,
        port: Int,
        transport: EndpointTransport = .lan,
        source: EndpointSource = .manual,
        lastSuccessAt: Date? = nil,
        lastSeenAt: Date? = nil
    ) {
        self.host = DeviceEndpointAddress.normalizeHost(host)
        self.port = port
        self.transport = transport
        self.source = transport == .tailscale ? .tailscale : source
        self.lastSuccessAt = lastSuccessAt
        self.lastSeenAt = lastSeenAt
    }

    /// Stable per-IP identity key (`transport::normalizedHost`), ensuring one physical IP
    /// never accumulates duplicate historical port rows under the same transport.
    public var hostKey: String {
        "\(transport.rawValue)::\(host.lowercased())"
    }

    public var id: String {
        hostKey
    }

    public var formattedSerial: String {
        DeviceEndpointAddress.formatSerial(host: host, port: port)
    }

    public var endpointKey: String {
        formattedSerial.lowercased()
    }

    public var isValid: Bool {
        !host.isEmpty && port >= 1 && port <= 65535
    }

    /// Merges metadata from `other` referring to the same `(transport, host)` (even if `port` changed
    /// because Android Wireless Debugging rotated its dynamic port). Always yields ONE record with
    /// the fresher port and combined timestamps.
    public func merged(with other: DeviceEndpoint, preferIncomingPort: Bool = true) -> DeviceEndpoint {
        let mergedTransport: EndpointTransport = (self.transport == .tailscale || other.transport == .tailscale) ? .tailscale : .lan
        let chooseOtherPort: Bool = {
            if self.port == other.port { return false }
            // Prefer whichever endpoint has a newer successful connection timestamp
            if let a = self.lastSuccessAt, let b = other.lastSuccessAt, a != b {
                return b > a
            }
            if other.lastSuccessAt != nil && self.lastSuccessAt == nil {
                // If `self` was observed MORE recently than `other`'s historical success (e.g. fresh mDNS rotation), keep `self`'s fresher port!
                if let aSeen = self.lastSeenAt, let bSuccess = other.lastSuccessAt, aSeen > bSuccess {
                    return false
                }
                return true
            }
            if self.lastSuccessAt != nil && other.lastSuccessAt == nil {
                if let bSeen = other.lastSeenAt, let aSuccess = self.lastSuccessAt, bSeen > aSuccess {
                    return true
                }
                return false
            }
            // Otherwise prefer whichever endpoint was seen more recently (e.g. fresh mDNS port rotation)
            if let a = self.lastSeenAt, let b = other.lastSeenAt, a != b {
                return b > a
            }
            if other.lastSeenAt != nil && self.lastSeenAt == nil {
                return true
            }
            if self.lastSeenAt != nil && other.lastSeenAt == nil {
                return preferIncomingPort
            }
            return preferIncomingPort
        }()

        let chosenPort = chooseOtherPort ? other.port : self.port
        let mergedSource: EndpointSource = {
            if mergedTransport == .tailscale { return .tailscale }
            if self.port != other.port {
                return chooseOtherPort ? other.source : self.source
            }
            return other.source.specificityRank >= self.source.specificityRank ? other.source : self.source
        }()
        let newestSuccess: Date? = {
            switch (self.lastSuccessAt, other.lastSuccessAt) {
            case let (a?, b?): return max(a, b)
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return nil
            }
        }()
        let newestSeen: Date? = {
            switch (self.lastSeenAt, other.lastSeenAt) {
            case let (a?, b?): return max(a, b)
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return nil
            }
        }()
        return DeviceEndpoint(
            host: self.host.isEmpty ? other.host : self.host,
            port: chosenPort,
            transport: mergedTransport,
            source: mergedSource,
            lastSuccessAt: newestSuccess,
            lastSeenAt: newestSeen
        )
    }
}

/// Pure deduplicator enforcing the "1 record per (transport, normalizedHost)" rule across
/// persistence, legacy migration, consolidation, and UI display.
public enum DeviceEndpointDeduplicator {
    /// Collapses any endpoints sharing `(transport, host.lowercased())` into a single entry,
    /// picking the best/freshest port (`live > newer lastSuccessAt > newer lastSeenAt > higher source specificity > primary`).
    public static func deduplicateByHost(
        _ endpoints: [DeviceEndpoint],
        liveHostKeys: Set<String> = [],
        preferredPrimaryHostKey: String? = nil
    ) -> [DeviceEndpoint] {
        var order: [String] = []
        var bestByHostKey: [String: DeviceEndpoint] = [:]

        for ep in endpoints where ep.isValid {
            let key = ep.hostKey
            if let existing = bestByHostKey[key] {
                let preferIncoming = shouldPreferIncoming(
                    incoming: ep,
                    over: existing,
                    isLiveKey: liveHostKeys.contains(key),
                    isPrimaryKey: preferredPrimaryHostKey == key
                )
                bestByHostKey[key] = existing.merged(with: ep, preferIncomingPort: preferIncoming)
            } else {
                order.append(key)
                bestByHostKey[key] = ep
            }
        }
        return order.compactMap { bestByHostKey[$0] }
    }

    private static func shouldPreferIncoming(
        incoming: DeviceEndpoint,
        over existing: DeviceEndpoint,
        isLiveKey: Bool,
        isPrimaryKey: Bool
    ) -> Bool {
        if incoming.port == existing.port { return false }
        // Newer successful connection wins
        if let incS = incoming.lastSuccessAt, let exS = existing.lastSuccessAt, incS != exS {
            return incS > exS
        }
        if incoming.lastSuccessAt != nil && existing.lastSuccessAt == nil {
            // Unless existing is a live fresher mDNS advertisement newer than the old success
            if let exSeen = existing.lastSeenAt, let incS = incoming.lastSuccessAt, exSeen > incS, isLiveKey {
                return false
            }
            return true
        }
        if existing.lastSuccessAt != nil && incoming.lastSuccessAt == nil {
            if let incSeen = incoming.lastSeenAt, let exS = existing.lastSuccessAt, incSeen > exS {
                return true
            }
            return false
        }
        // Newer seen timestamp wins (e.g. rotated wireless debugging port)
        if let incSeen = incoming.lastSeenAt, let exSeen = existing.lastSeenAt, incSeen != exSeen {
            return incSeen > exSeen
        }
        if incoming.lastSeenAt != nil && existing.lastSeenAt == nil {
            return true
        }
        if existing.lastSeenAt != nil && incoming.lastSeenAt == nil {
            return false
        }
        // Higher source specificity (e.g. mdnsTLS > manual) wins
        if incoming.source.specificityRank != existing.source.specificityRank {
            return incoming.source.specificityRank > existing.source.specificityRank
        }
        // Tie-breaker: keep earlier entry (which preserves primary or newest-first legacy order)
        return !isPrimaryKey && false
    }
}

// MARK: - Address Formatting & Parsing (IPv4 / IPv6 / Hostname)

public enum DeviceEndpointAddress {
    /// Strips scheme prefixes (`adb://`, `vnc://`), trailing path segments, whitespace, and outer `[...]` brackets.
    public static func normalizeHost(_ rawHost: String) -> String {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = host.lowercased()
        if lower.hasPrefix("adb://") || lower.hasPrefix("vnc://") {
            host = String(host.dropFirst(6))
        }
        host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if let slashIdx = host.firstIndex(of: "/") {
            host = String(host[..<slashIdx])
        }
        if host.hasPrefix("["), host.hasSuffix("]"), host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        if let percentIdx = host.firstIndex(of: "%"), host.contains(":") {
            host = String(host[..<percentIdx])
        }
        return host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func parseValidPort(_ rawPort: String) -> Int? {
        let trimmed = rawPort.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(trimmed), port >= 1, port <= 65535 else {
            return nil
        }
        return port
    }

    /// Formats `host` and `port` into a valid ADB/network serial, wrapping bare IPv6 literals in `[...]`.
    public static func formatSerial(host: String, port: Int) -> String {
        let cleanHost = normalizeHost(host)
        if cleanHost.contains(":") {
            return "[\(cleanHost)]:\(port)"
        }
        return "\(cleanHost):\(port)"
    }

    public static func formatSerial(host: String, port: String) -> String {
        let cleanHost = normalizeHost(host)
        let cleanPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty, !cleanPort.isEmpty else {
            return cleanHost.isEmpty ? cleanPort : cleanHost
        }
        if cleanHost.contains(":") {
            return "[\(cleanHost)]:\(cleanPort)"
        }
        return "\(cleanHost):\(cleanPort)"
    }

    /// Parses `"192.168.1.50:5555"`, `"[2001:db8::1]:5555"`, `"adb://[fe80::1]:38123"`, or `"phone.ts.net:5555"`.
    public static func parseEndpointString(_ raw: String) -> (host: String, port: Int)? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("adb://") || lower.hasPrefix("vnc://") {
            trimmed = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty else { return nil }

        // Bracketed IPv6: `[addr]:port`
        if trimmed.hasPrefix("[") {
            guard let closeIdx = trimmed.firstIndex(of: "]") else { return nil }
            let hostPart = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx])
            let remainder = trimmed[trimmed.index(after: closeIdx)...]
            guard remainder.hasPrefix(":") else { return nil }
            let portPart = String(remainder.dropFirst())
            guard let port = parseValidPort(portPart) else { return nil }
            let cleanHost = normalizeHost(hostPart)
            guard !cleanHost.isEmpty else { return nil }
            return (cleanHost, port)
        }

        // Unbracketed IPv4 or hostname: must contain exactly one `:` separating host and port.
        guard let lastColon = trimmed.lastIndex(of: ":") else { return nil }
        let hostPart = String(trimmed[..<lastColon])
        // Reject ambiguous unbracketed IPv6 strings containing multiple colons
        guard !hostPart.contains(":") else { return nil }
        let portPart = String(trimmed[trimmed.index(after: lastColon)...])
        guard let port = parseValidPort(portPart) else { return nil }
        let cleanHost = normalizeHost(hostPart)
        guard !cleanHost.isEmpty else { return nil }
        return (cleanHost, port)
    }

    /// Heuristic helper for migrating legacy untyped endpoint strings:
    /// detects Tailscale CGNAT (`100.64.0.0/10`), Tailscale IPv6 (`fd7a:115c:a1e0::/48`), or `.ts.net` MagicDNS.
    public static func looksLikeTailscaleHost(_ rawHost: String) -> Bool {
        let host = normalizeHost(rawHost).lowercased()
        if host.hasSuffix(".ts.net") {
            return true
        }
        if host.hasPrefix("fd7a:115c:a1e0:") {
            return true
        }
        if let v4 = LANSubnetScannerMath.parseIPv4(host) {
            let first = (v4 >> 24) & 0xFF
            let second = (v4 >> 16) & 0xFF
            if first == 100 && (64...127).contains(second) {
                return true
            }
        }
        return false
    }
}

// MARK: - Resolution Diagnostics & Outcomes

public struct EndpointProbeDiagnostic: Identifiable, Equatable, Sendable {
    public var id: String { endpoint.id }
    public let endpoint: DeviceEndpoint
    public let isLiveDiscovered: Bool
    public let isPrimaryOriginal: Bool
    public let isLastConnected: Bool
    public let reachable: Bool
    public let rttMs: Double?
    public let failureReason: String?

    public init(
        endpoint: DeviceEndpoint,
        isLiveDiscovered: Bool = false,
        isPrimaryOriginal: Bool = false,
        isLastConnected: Bool = false,
        reachable: Bool = false,
        rttMs: Double? = nil,
        failureReason: String? = nil
    ) {
        self.endpoint = endpoint
        self.isLiveDiscovered = isLiveDiscovered
        self.isPrimaryOriginal = isPrimaryOriginal
        self.isLastConnected = isLastConnected
        self.reachable = reachable
        self.rttMs = rttMs
        self.failureReason = failureReason
    }
}

public enum ADBEndpointConnectAttempt: Equatable, Sendable {
    case connected
    case unauthorized(String)
    case offline(String)
    case failed(String)
}

enum EndpointResolutionOutcome {
    case resolved(
        endpoint: DeviceEndpoint,
        connectionInfo: NetworkConnectionInfo,
        rttMs: Double?,
        alreadyADBConnected: Bool
    )
    case unauthorized(endpoint: DeviceEndpoint, message: String)
    case requiresManualSelection(candidates: [EndpointProbeDiagnostic], summaryMessage: String)
    case failed(endpoint: DeviceEndpoint?, message: String)
}

public struct ResolvedADBTarget: Equatable, Sendable {
    public let endpoint: DeviceEndpoint
    public let serial: String
    public let host: String
    public let port: Int
    public let isUsingTailscale: Bool
    public let usedLiveSession: Bool
}

public struct DeviceCandidateEntry: Equatable, Sendable {
    public let endpoint: DeviceEndpoint
    public let isLiveDiscovered: Bool
    public let isPrimaryOriginal: Bool
    public let isLastConnected: Bool
}

// MARK: - Dependency Hooks for Deterministic Testing

struct DeviceEndpointResolverDependencies: @unchecked Sendable {
    var tcpProbe: (String, Int, TimeInterval) async -> Double?
    var localADBTransportCheck: (String) -> Bool
    var adbConnectCheck: (String, TimeInterval) async -> ADBEndpointConnectAttempt
    var adbDisconnect: (String) -> Void
    var isTailscaleConfigured: () -> Bool
    var setupTailscaleTunnel: (UUID, String, Int) async -> NetworkConnectionInfo?
    var discoveredEndpointsProvider: (ScrcpySessionModel) -> [DeviceEndpoint]

    init(
        tcpProbe: @escaping (String, Int, TimeInterval) async -> Double?,
        localADBTransportCheck: @escaping (String) -> Bool,
        adbConnectCheck: @escaping (String, TimeInterval) async -> ADBEndpointConnectAttempt,
        adbDisconnect: @escaping (String) -> Void,
        isTailscaleConfigured: @escaping () -> Bool,
        setupTailscaleTunnel: @escaping (UUID, String, Int) async -> NetworkConnectionInfo?,
        discoveredEndpointsProvider: @escaping (ScrcpySessionModel) -> [DeviceEndpoint]
    ) {
        self.tcpProbe = tcpProbe
        self.localADBTransportCheck = localADBTransportCheck
        self.adbConnectCheck = adbConnectCheck
        self.adbDisconnect = adbDisconnect
        self.isTailscaleConfigured = isTailscaleConfigured
        self.setupTailscaleTunnel = setupTailscaleTunnel
        self.discoveredEndpointsProvider = discoveredEndpointsProvider
    }

    static let live = DeviceEndpointResolverDependencies(
        tcpProbe: { host, port, timeout in
            await DeviceEndpointResolver.probeTCPReachabilityAsync(host: host, port: port, timeoutSeconds: timeout)
        },
        localADBTransportCheck: { serial in
            DeviceEndpointResolver.isLocalADBTransportOnline(serial: serial)
        },
        adbConnectCheck: { serial, timeout in
            await DeviceEndpointResolver.connectAndVerifyADB(serial: serial, timeout: timeout)
        },
        adbDisconnect: { serial in
            ADBClient.shared().executeADBCommandAsync(["disconnect", serial]) { _, _ in }
        },
        isTailscaleConfigured: {
            TailscaleManager.shared.isConfigurationValid()
        },
        setupTailscaleTunnel: { sessionId, remoteHost, remotePort in
            await SessionNetworking.shared.getTailscaleConnectionInfo(
                sessionId: sessionId,
                remoteHost: remoteHost,
                remotePort: remotePort
            )
        },
        discoveredEndpointsProvider: { session in
            ADBDiscoveryService.shared.activeDiscoveredEndpoints(for: session)
        }
    )
}

// MARK: - Unified Device Endpoint Resolver

final class DeviceEndpointResolver: @unchecked Sendable {
    static let shared = DeviceEndpointResolver(dependencies: .live)

    private let deps: DeviceEndpointResolverDependencies

    init(dependencies: DeviceEndpointResolverDependencies) {
        self.deps = dependencies
    }

    // MARK: - Pure Candidate Collection (Strictly No Speculative :5555 Guessing)

    /// Aggregates probe candidates for connection resolution:
    /// 1. Live discovered LAN/mDNS endpoints matching this physical device (including both TLS + 5555 if both are live right now).
    /// 2. All saved per-IP endpoints on the session (original primary + merged LAN/Tailscale endpoints).
    /// Deliberately NEVER fabricates speculative `:5555` endpoints that were neither saved nor discovered.
    static func collectCandidates(
        for session: ScrcpySessionModel,
        discoveredEndpoints: [DeviceEndpoint]
    ) -> [DeviceCandidateEntry] {
        let primaryHostKey = session.primaryEndpoint?.hostKey
        let lastConnectedHostKey = session.lastConnectedEndpointModel?.hostKey
            ?? session.lastConnectedEndpoint.flatMap { DeviceEndpointAddress.parseEndpointString($0) }.map {
                "\((DeviceEndpointAddress.looksLikeTailscaleHost($0.host) ? EndpointTransport.tailscale : EndpointTransport.lan).rawValue)::\($0.host.lowercased())"
            }

        var orderedKeys: [String] = []
        var endpointMap: [String: DeviceEndpoint] = [:]
        var liveKeys = Set<String>()

        func ingest(_ ep: DeviceEndpoint, isLive: Bool) {
            guard ep.isValid else { return }
            // Probe list allows testing both a live rotated port AND a saved port on the same IP
            // during connection racing, while persistence & UI display strictly collapse to 1 row per IP.
            let probeKey = "\(ep.transport.rawValue)::\(ep.endpointKey)"
            if let existing = endpointMap[probeKey] {
                endpointMap[probeKey] = existing.merged(with: ep, preferIncomingPort: false)
            } else {
                orderedKeys.append(probeKey)
                endpointMap[probeKey] = ep
            }
            if isLive {
                liveKeys.insert(probeKey)
            }
        }

        // 1. Live discovered LAN/mDNS endpoints first (only for ADB sessions)
        if session.deviceType == .adb {
            for ep in discoveredEndpoints where ep.transport == .lan {
                ingest(ep, isLive: true)
            }
        }

        // 2. All saved endpoints (already deduplicated to 1 entry per (transport, host))
        for ep in session.allSavedEndpoints {
            ingest(ep, isLive: false)
        }

        let entries: [DeviceCandidateEntry] = orderedKeys.compactMap { key in
            guard let ep = endpointMap[key] else { return nil }
            let isPrimary = (primaryHostKey != nil && ep.hostKey == primaryHostKey)
            let isLast = (lastConnectedHostKey != nil && ep.hostKey == lastConnectedHostKey)
            return DeviceCandidateEntry(
                endpoint: ep,
                isLiveDiscovered: liveKeys.contains(key),
                isPrimaryOriginal: isPrimary,
                isLastConnected: isLast
            )
        }

        return entries.sorted { lhs, rhs in
            let lRank = priorityScore(lhs)
            let rRank = priorityScore(rhs)
            if lRank != rRank {
                return lRank > rRank
            }
            let lDate = lhs.endpoint.lastSuccessAt ?? lhs.endpoint.lastSeenAt ?? .distantPast
            let rDate = rhs.endpoint.lastSuccessAt ?? rhs.endpoint.lastSeenAt ?? .distantPast
            if lDate != rDate {
                return lDate > rDate
            }
            return lhs.endpoint.formattedSerial < rhs.endpoint.formattedSerial
        }
    }

    /// Aggregates UI-facing endpoints with STRICT 1-row-per-(transport, normalizedHost) deduplication:
    /// same IP across different ports ALWAYS collapses to a single row (preferring live mDNS port > latest saved port).
    static func collectDisplayEndpoints(
        for session: ScrcpySessionModel,
        discoveredEndpoints: [DeviceEndpoint]
    ) -> [DeviceCandidateEntry] {
        let probeEntries = collectCandidates(for: session, discoveredEndpoints: discoveredEndpoints)
        var order: [String] = []
        var bestByHostKey: [String: DeviceCandidateEntry] = [:]

        for entry in probeEntries {
            let key = entry.endpoint.hostKey
            if let existing = bestByHostKey[key] {
                // `probeEntries` is already sorted highest-priority first (live mDNS > last connected > primary),
                // so strictly preserve `existing`'s winning port & source while merging timestamps and role flags.
                var winner = existing.endpoint
                if let otherSuccess = entry.endpoint.lastSuccessAt {
                    if let curSuccess = winner.lastSuccessAt {
                        winner.lastSuccessAt = max(curSuccess, otherSuccess)
                    } else {
                        winner.lastSuccessAt = otherSuccess
                    }
                }
                if let otherSeen = entry.endpoint.lastSeenAt {
                    if let curSeen = winner.lastSeenAt {
                        winner.lastSeenAt = max(curSeen, otherSeen)
                    } else {
                        winner.lastSeenAt = otherSeen
                    }
                }
                bestByHostKey[key] = DeviceCandidateEntry(
                    endpoint: winner,
                    isLiveDiscovered: existing.isLiveDiscovered || entry.isLiveDiscovered,
                    isPrimaryOriginal: existing.isPrimaryOriginal || entry.isPrimaryOriginal,
                    isLastConnected: existing.isLastConnected || entry.isLastConnected
                )
            } else {
                order.append(key)
                bestByHostKey[key] = entry
            }
        }
        return order.compactMap { bestByHostKey[$0] }
    }

    private static func priorityScore(_ entry: DeviceCandidateEntry) -> Int {
        var score = 0
        if entry.endpoint.transport == .lan {
            score += 1000
        }
        if entry.isLiveDiscovered {
            score += 400
            if entry.endpoint.source == .mdnsTLS {
                score += 120
            } else if entry.endpoint.source == .mdnsLegacy {
                score += 80
            } else if entry.endpoint.source == .lan5555 {
                score += 40
            }
        }
        if entry.isLastConnected {
            score += 200
        }
        if entry.isPrimaryOriginal {
            score += 60
        }
        if entry.endpoint.lastSuccessAt != nil {
            score += 40
        }
        return score
    }

    // MARK: - Main Connection Resolution

    /// Resolves the best reachable endpoint for a session (or directly connects to `forcedEndpoint`
    /// in single-endpoint override / manual retry mode).
    func resolveForConnection(
        session: ScrcpySessionModel,
        forcedEndpoint: DeviceEndpoint? = nil,
        lanProbeTimeout: TimeInterval = 1.1,
        adbConnectTimeout: TimeInterval = 5.0,
        progressCallback: ((_ message: String, _ targetAddress: String?) -> Void)? = nil
    ) async -> EndpointResolutionOutcome {
        let discovered = deps.discoveredEndpointsProvider(session)
        let allCandidates = Self.collectCandidates(for: session, discoveredEndpoints: discovered)

        // Single-endpoint forced direct connection (user tapped a specific IP chip or manual retry row)
        if let forced = forcedEndpoint {
            return await resolveSingleForcedEndpoint(
                session: session,
                endpoint: forced,
                adbConnectTimeout: adbConnectTimeout,
                progressCallback: progressCallback
            )
        }

        guard !allCandidates.isEmpty else {
            return .failed(
                endpoint: nil,
                message: NSLocalizedString("No valid IP address or port is configured for this device.", comment: "No candidate endpoints error")
            )
        }

        let lanCandidates = allCandidates.filter { $0.endpoint.transport == .lan }
        let tailscaleCandidates = allCandidates.filter { $0.endpoint.transport == .tailscale }
        var diagnosticsByID: [String: EndpointProbeDiagnostic] = [:]

        func recordDiagnostic(
            for entry: DeviceCandidateEntry,
            reachable: Bool,
            rttMs: Double?,
            failureReason: String?
        ) {
            diagnosticsByID[entry.endpoint.id] = EndpointProbeDiagnostic(
                endpoint: entry.endpoint,
                isLiveDiscovered: entry.isLiveDiscovered,
                isPrimaryOriginal: entry.isPrimaryOriginal,
                isLastConnected: entry.isLastConnected,
                reachable: reachable,
                rttMs: rttMs,
                failureReason: failureReason
            )
        }

        // Stage 0 (<5ms): Lock-free check if local ADB daemon already holds an active transport for any LAN candidate
        if session.deviceType == .adb && !lanCandidates.isEmpty {
            for entry in lanCandidates {
                let serial = entry.endpoint.formattedSerial
                if deps.localADBTransportCheck(serial) {
                    progressCallback?(
                        String(format: NSLocalizedString("Reusing active connection to %@", comment: "Reusing active ADB transport"), serial),
                        serial
                    )
                    let info = NetworkConnectionInfo(
                        host: entry.endpoint.host,
                        port: String(entry.endpoint.port),
                        isUsingTailscale: false,
                        originalHost: entry.endpoint.host,
                        originalPort: String(entry.endpoint.port),
                        localForwardPort: nil
                    )
                    return .resolved(endpoint: entry.endpoint, connectionInfo: info, rttMs: nil, alreadyADBConnected: true)
                }
            }
        }

        // Stage 1: Concurrent lock-free TCP probe across all LAN/mDNS candidates
        if !lanCandidates.isEmpty {
            if lanCandidates.count > 1 {
                progressCallback?(
                    String(
                        format: NSLocalizedString("Probing %d LAN address(es)...", comment: "Probing multiple LAN endpoints"),
                        lanCandidates.count
                    ),
                    lanCandidates.first?.endpoint.formattedSerial
                )
            } else if let only = lanCandidates.first {
                progressCallback?(
                    String(format: NSLocalizedString("Connecting to %@", comment: "Connecting to target"), only.endpoint.formattedSerial),
                    only.endpoint.formattedSerial
                )
            }

            let tcpResults = await probeLANEndpointsConcurrently(lanCandidates, timeout: lanProbeTimeout)
            var reachableLAN: [(entry: DeviceCandidateEntry, rttMs: Double)] = []

            for (entry, rttMs) in tcpResults {
                if let rttMs {
                    reachableLAN.append((entry, rttMs))
                    recordDiagnostic(for: entry, reachable: true, rttMs: rttMs, failureReason: nil)
                } else {
                    recordDiagnostic(
                        for: entry,
                        reachable: false,
                        rttMs: nil,
                        failureReason: NSLocalizedString("Unreachable on LAN", comment: "LAN TCP probe unreachable")
                    )
                }
            }

            // Rank reachable LAN candidates: live mDNS wireless debugging > other live > lower RTT / last connected
            reachableLAN.sort { lhs, rhs in
                let lLiveMDNS = lhs.entry.isLiveDiscovered && lhs.entry.endpoint.source == .mdnsTLS
                let rLiveMDNS = rhs.entry.isLiveDiscovered && rhs.entry.endpoint.source == .mdnsTLS
                if lLiveMDNS != rLiveMDNS {
                    return lLiveMDNS
                }
                if lhs.entry.isLiveDiscovered != rhs.entry.isLiveDiscovered {
                    return lhs.entry.isLiveDiscovered
                }
                if abs(lhs.rttMs - rhs.rttMs) > 15.0 {
                    return lhs.rttMs < rhs.rttMs
                }
                if lhs.entry.isLastConnected != rhs.entry.isLastConnected {
                    return lhs.entry.isLastConnected
                }
                return lhs.rttMs < rhs.rttMs
            }

            // Stage 2: Establish ADB/VNC on the winning TCP-reachable candidate(s) with automatic fallback
            for (entry, rttMs) in reachableLAN {
                let serial = entry.endpoint.formattedSerial
                progressCallback?(
                    String(format: NSLocalizedString("Connecting to %@", comment: "Connecting to target"), serial),
                    serial
                )

                if session.deviceType == .vnc {
                    let info = NetworkConnectionInfo(
                        host: entry.endpoint.host,
                        port: String(entry.endpoint.port),
                        isUsingTailscale: false,
                        originalHost: entry.endpoint.host,
                        originalPort: String(entry.endpoint.port),
                        localForwardPort: nil
                    )
                    return .resolved(endpoint: entry.endpoint, connectionInfo: info, rttMs: rttMs, alreadyADBConnected: false)
                }

                let attempt = await deps.adbConnectCheck(serial, adbConnectTimeout)
                switch attempt {
                case .connected:
                    let info = NetworkConnectionInfo(
                        host: entry.endpoint.host,
                        port: String(entry.endpoint.port),
                        isUsingTailscale: false,
                        originalHost: entry.endpoint.host,
                        originalPort: String(entry.endpoint.port),
                        localForwardPort: nil
                    )
                    return .resolved(endpoint: entry.endpoint, connectionInfo: info, rttMs: rttMs, alreadyADBConnected: true)
                case .unauthorized(let msg):
                    // Stop immediately on unauthorized so user sees the auth prompt rather than probing dead IPs.
                    return .unauthorized(endpoint: entry.endpoint, message: msg)
                case .offline(let msg):
                    deps.adbDisconnect(serial)
                    recordDiagnostic(for: entry, reachable: true, rttMs: rttMs, failureReason: msg)
                case .failed(let msg):
                    deps.adbDisconnect(serial)
                    recordDiagnostic(for: entry, reachable: true, rttMs: rttMs, failureReason: msg)
                }
            }
        }

        // Stage 3: Optional Tailscale fallback when LAN failed (or only Tailscale endpoints exist)
        let shouldTryTailscale = !tailscaleCandidates.isEmpty && (lanCandidates.isEmpty || session.autoFallbackToTailscale)
        if shouldTryTailscale {
            if !deps.isTailscaleConfigured() {
                for entry in tailscaleCandidates {
                    recordDiagnostic(
                        for: entry,
                        reachable: false,
                        rttMs: nil,
                        failureReason: NSLocalizedString("Tailscale not configured", comment: "Tailscale not configured diagnostic")
                    )
                }
            } else {
                for entry in tailscaleCandidates {
                    let targetLabel = entry.endpoint.formattedSerial
                    let statusMsg = lanCandidates.isEmpty
                        ? String(format: NSLocalizedString("Connecting via Tailscale to %@", comment: "Tailscale connect status"), targetLabel)
                        : String(format: NSLocalizedString("LAN unreachable, trying Tailscale (%@)...", comment: "Tailscale fallback status"), targetLabel)
                    progressCallback?(statusMsg, targetLabel)

                    guard let tunnelInfo = await deps.setupTailscaleTunnel(session.id, entry.endpoint.host, entry.endpoint.port) else {
                        recordDiagnostic(
                            for: entry,
                            reachable: false,
                            rttMs: nil,
                            failureReason: NSLocalizedString("Tailscale tunnel setup failed", comment: "Tailscale tunnel setup failed")
                        )
                        continue
                    }

                    if session.deviceType == .vnc {
                        return .resolved(endpoint: entry.endpoint, connectionInfo: tunnelInfo, rttMs: nil, alreadyADBConnected: false)
                    }

                    let forwardedSerial = DeviceEndpointAddress.formatSerial(host: tunnelInfo.host, port: tunnelInfo.port)
                    let attempt = await deps.adbConnectCheck(forwardedSerial, adbConnectTimeout + 1.5)
                    switch attempt {
                    case .connected:
                        return .resolved(endpoint: entry.endpoint, connectionInfo: tunnelInfo, rttMs: nil, alreadyADBConnected: true)
                    case .unauthorized(let msg):
                        return .unauthorized(endpoint: entry.endpoint, message: msg)
                    case .offline(let msg):
                        deps.adbDisconnect(forwardedSerial)
                        recordDiagnostic(for: entry, reachable: false, rttMs: nil, failureReason: msg)
                    case .failed(let msg):
                        deps.adbDisconnect(forwardedSerial)
                        recordDiagnostic(for: entry, reachable: false, rttMs: nil, failureReason: msg)
                    }
                }
            }
        } else if !tailscaleCandidates.isEmpty {
            for entry in tailscaleCandidates {
                recordDiagnostic(
                    for: entry,
                    reachable: false,
                    rttMs: nil,
                    failureReason: NSLocalizedString("Auto Tailscale fallback is off (tap to try manually)", comment: "Tailscale skipped diagnostic")
                )
            }
        }

        // Stage 4: All automatic candidates failed -> hand over to manual endpoint selection UI!
        // Collapse to strictly 1 row per (transport, host) so the user never sees duplicate rows for the same IP.
        let displayCandidates = Self.collectDisplayEndpoints(for: session, discoveredEndpoints: discovered)
        let orderedDiagnostics: [EndpointProbeDiagnostic] = displayCandidates.map { entry in
            diagnosticsByID[entry.endpoint.id] ?? EndpointProbeDiagnostic(
                endpoint: entry.endpoint,
                isLiveDiscovered: entry.isLiveDiscovered,
                isPrimaryOriginal: entry.isPrimaryOriginal,
                isLastConnected: entry.isLastConnected,
                reachable: false,
                rttMs: nil,
                failureReason: NSLocalizedString("Not reached during auto-probe", comment: "Unreached diagnostic")
            )
        }

        let summary = String(
            format: NSLocalizedString("Could not connect automatically after checking %d address(es). Select a saved address below to retry directly.", comment: "Manual fallback summary message"),
            orderedDiagnostics.count
        )
        return .requiresManualSelection(candidates: orderedDiagnostics, summaryMessage: summary)
    }

    private func resolveSingleForcedEndpoint(
        session: ScrcpySessionModel,
        endpoint: DeviceEndpoint,
        adbConnectTimeout: TimeInterval,
        progressCallback: ((_ message: String, _ targetAddress: String?) -> Void)?
    ) async -> EndpointResolutionOutcome {
        guard endpoint.isValid else {
            return .failed(
                endpoint: endpoint,
                message: NSLocalizedString("Invalid host or port.", comment: "Invalid endpoint")
            )
        }

        let label = endpoint.formattedSerial

        if endpoint.transport == .tailscale {
            guard deps.isTailscaleConfigured() else {
                return .failed(
                    endpoint: endpoint,
                    message: NSLocalizedString("Tailscale is not configured. Please set Auth Key in Settings.", comment: "Tailscale not configured")
                )
            }
            progressCallback?(
                String(format: NSLocalizedString("Connecting via Tailscale to %@", comment: "Tailscale connect status"), label),
                label
            )
            guard let tunnelInfo = await deps.setupTailscaleTunnel(session.id, endpoint.host, endpoint.port) else {
                return .failed(
                    endpoint: endpoint,
                    message: String(
                        format: NSLocalizedString("Could not establish Tailscale tunnel to %@.", comment: "Tailscale single retry failed"),
                        label
                    )
                )
            }
            if session.deviceType == .vnc {
                return .resolved(endpoint: endpoint, connectionInfo: tunnelInfo, rttMs: nil, alreadyADBConnected: false)
            }
            let forwardedSerial = DeviceEndpointAddress.formatSerial(host: tunnelInfo.host, port: tunnelInfo.port)
            let attempt = await deps.adbConnectCheck(forwardedSerial, adbConnectTimeout + 2.0)
            switch attempt {
            case .connected:
                return .resolved(endpoint: endpoint, connectionInfo: tunnelInfo, rttMs: nil, alreadyADBConnected: true)
            case .unauthorized(let msg):
                return .unauthorized(endpoint: endpoint, message: msg)
            case .offline(let msg), .failed(let msg):
                deps.adbDisconnect(forwardedSerial)
                return .failed(endpoint: endpoint, message: msg)
            }
        }

        // Direct LAN forced connection
        progressCallback?(
            String(format: NSLocalizedString("Connecting to %@", comment: "Connecting to target"), label),
            label
        )

        if session.deviceType == .adb && deps.localADBTransportCheck(label) {
            let info = NetworkConnectionInfo(
                host: endpoint.host,
                port: String(endpoint.port),
                isUsingTailscale: false,
                originalHost: endpoint.host,
                originalPort: String(endpoint.port),
                localForwardPort: nil
            )
            return .resolved(endpoint: endpoint, connectionInfo: info, rttMs: nil, alreadyADBConnected: true)
        }

        let rtt = await deps.tcpProbe(endpoint.host, endpoint.port, 2.5)
        guard let rtt else {
            return .failed(
                endpoint: endpoint,
                message: String(
                    format: NSLocalizedString("Could not reach %@. Check that the device is online, on the same network, and ADB/VNC is running.", comment: "Single forced endpoint unreachable"),
                    label
                )
            )
        }

        if session.deviceType == .vnc {
            let info = NetworkConnectionInfo(
                host: endpoint.host,
                port: String(endpoint.port),
                isUsingTailscale: false,
                originalHost: endpoint.host,
                originalPort: String(endpoint.port),
                localForwardPort: nil
            )
            return .resolved(endpoint: endpoint, connectionInfo: info, rttMs: rtt, alreadyADBConnected: false)
        }

        let attempt = await deps.adbConnectCheck(label, adbConnectTimeout)
        switch attempt {
        case .connected:
            let info = NetworkConnectionInfo(
                host: endpoint.host,
                port: String(endpoint.port),
                isUsingTailscale: false,
                originalHost: endpoint.host,
                originalPort: String(endpoint.port),
                localForwardPort: nil
            )
            return .resolved(endpoint: endpoint, connectionInfo: info, rttMs: rtt, alreadyADBConnected: true)
        case .unauthorized(let msg):
            return .unauthorized(endpoint: endpoint, message: msg)
        case .offline(let msg), .failed(let msg):
            deps.adbDisconnect(label)
            return .failed(endpoint: endpoint, message: msg)
        }
    }

    // MARK: - Lightweight Unified Target Resolver (App Launcher / Multi-Window / Encoder / Identity / Ecosystem)

    /// Resolves the best active ADB serial for any auxiliary subsystem, sharing the exact same
    /// candidate aggregation, concurrent lock-free LAN probe, and optional Tailscale fallback.
    func resolveBestADBTarget(
        for session: ScrcpySessionModel,
        reuseActiveStream: Bool = true,
        persistSuccess: Bool = true
    ) async -> ResolvedADBTarget? {
        if reuseActiveStream {
            let liveMatch: ResolvedADBTarget? = await MainActor.run {
                let manager = SessionConnectionManager.shared
                guard manager.currentSession?.id == session.id,
                      manager.currentSession?.deviceType == .adb,
                      manager.connectionStatus != ScrcpyStatusDisconnected,
                      manager.connectionStatus != ScrcpyStatusConnectingFailed,
                      let liveHost = manager.actualHost?.trimmingCharacters(in: .whitespacesAndNewlines), !liveHost.isEmpty,
                      let livePortStr = manager.actualPort?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let livePort = DeviceEndpointAddress.parseValidPort(livePortStr) else {
                    return nil
                }
                let ep = manager.activeResolvedEndpoint ?? DeviceEndpoint(
                    host: liveHost,
                    port: livePort,
                    transport: manager.isUsingTailscale ? .tailscale : .lan,
                    source: manager.isUsingTailscale ? .tailscale : .manual
                )
                return ResolvedADBTarget(
                    endpoint: ep,
                    serial: DeviceEndpointAddress.formatSerial(host: liveHost, port: livePort),
                    host: liveHost,
                    port: livePort,
                    isUsingTailscale: manager.isUsingTailscale,
                    usedLiveSession: true
                )
            }
            if let liveMatch {
                return liveMatch
            }
        }

        let outcome = await resolveForConnection(
            session: session,
            forcedEndpoint: nil,
            lanProbeTimeout: 1.0,
            adbConnectTimeout: 4.5,
            progressCallback: nil
        )
        switch outcome {
        case .resolved(let endpoint, let info, _, _):
            guard let infoPort = DeviceEndpointAddress.parseValidPort(info.port) else { return nil }
            if persistSuccess {
                SessionManager.shared.recordSuccessfulEndpoint(for: session.id, endpoint: endpoint)
            }
            return ResolvedADBTarget(
                endpoint: endpoint,
                serial: DeviceEndpointAddress.formatSerial(host: info.host, port: infoPort),
                host: info.host,
                port: infoPort,
                isUsingTailscale: info.isUsingTailscale,
                usedLiveSession: false
            )
        default:
            return nil
        }
    }

    /// Probes all LAN/mDNS endpoints of a session concurrently for home-card latency / online display.
    /// Returns per-endpoint RTT map keyed by `endpoint.id` plus the fastest reachable endpoint.
    func probeHomeCardLANStatus(
        for session: ScrcpySessionModel,
        timeout: TimeInterval = 1.0
    ) async -> (rttByEndpointID: [String: Double], bestEndpoint: DeviceEndpoint?, bestRTTMs: Double?) {
        let discovered = deps.discoveredEndpointsProvider(session)
        let candidates = Self.collectCandidates(for: session, discoveredEndpoints: discovered)
            .filter { $0.endpoint.transport == .lan }
        guard !candidates.isEmpty else {
            return ([:], nil, nil)
        }
        let results = await probeLANEndpointsConcurrently(candidates, timeout: timeout)
        var map: [String: Double] = [:]
        var bestEntry: (endpoint: DeviceEndpoint, rtt: Double, isLive: Bool)? = nil
        for (entry, rtt) in results {
            guard let rtt else { continue }
            if let prev = map[entry.endpoint.id] {
                map[entry.endpoint.id] = min(prev, rtt)
            } else {
                map[entry.endpoint.id] = rtt
            }
            if let currentBest = bestEntry {
                if entry.isLiveDiscovered && !currentBest.isLive {
                    bestEntry = (entry.endpoint, rtt, entry.isLiveDiscovered)
                } else if entry.isLiveDiscovered == currentBest.isLive && rtt < currentBest.rtt {
                    bestEntry = (entry.endpoint, rtt, entry.isLiveDiscovered)
                }
            } else {
                bestEntry = (entry.endpoint, rtt, entry.isLiveDiscovered)
            }
        }
        return (map, bestEntry?.endpoint, bestEntry?.rtt)
    }

    // MARK: - Concurrent Probe Helper

    private func probeLANEndpointsConcurrently(
        _ candidates: [DeviceCandidateEntry],
        timeout: TimeInterval
    ) async -> [(DeviceCandidateEntry, Double?)] {
        guard !candidates.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, Double?).self) { group in
            for (index, entry) in candidates.enumerated() {
                let host = entry.endpoint.host
                let port = entry.endpoint.port
                let probeFn = deps.tcpProbe
                group.addTask {
                    let rtt = await probeFn(host, port, timeout)
                    return (index, rtt)
                }
            }
            var rttByIndex = [Int: Double?]()
            for await (idx, rtt) in group {
                rttByIndex[idx] = rtt
            }
            return candidates.enumerated().map { (idx, entry) in
                (entry, rttByIndex[idx] ?? nil)
            }
        }
    }

    // MARK: - Low-Level Lock-Free Probes & ADB Verification

    /// Lock-free non-blocking POSIX TCP reachability probe supporting IPv4, IPv6, and hostnames.
    /// Returns TCP connect round-trip time in milliseconds, or `nil` if unreachable / timed out.
    public static func probeTCPReachabilityAsync(
        host: String,
        port: Int,
        timeoutSeconds: TimeInterval = 1.0
    ) async -> Double? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let rtt = probeTCPReachabilitySync(host: host, port: port, timeoutSeconds: timeoutSeconds)
                continuation.resume(returning: rtt)
            }
        }
    }

    public static func probeTCPReachabilitySync(
        host: String,
        port: Int,
        timeoutSeconds: TimeInterval = 1.0
    ) -> Double? {
        let cleanHost = DeviceEndpointAddress.normalizeHost(host)
        guard !cleanHost.isEmpty, port >= 1, port <= 65535 else { return nil }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(cleanHost, String(port), &hints, &res) == 0, let firstAddr = res else {
            return nil
        }
        defer { freeaddrinfo(res) }

        let timeoutMs = Int32(max(100, min(10_000, Int(timeoutSeconds * 1000.0))))
        var ptr: UnsafeMutablePointer<addrinfo>? = firstAddr
        while let addrInfo = ptr {
            defer { ptr = addrInfo.pointee.ai_next }

            let fd = Darwin.socket(addrInfo.pointee.ai_family, addrInfo.pointee.ai_socktype, addrInfo.pointee.ai_protocol)
            guard fd >= 0 else { continue }
            defer { Darwin.close(fd) }

            var noSigPipe: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            let flags = Darwin.fcntl(fd, F_GETFL, 0)
            guard flags >= 0, Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                continue
            }

            let start = CFAbsoluteTimeGetCurrent()
            let rc = Darwin.connect(fd, addrInfo.pointee.ai_addr, addrInfo.pointee.ai_addrlen)
            if rc == 0 {
                return max(0.5, (CFAbsoluteTimeGetCurrent() - start) * 1000.0)
            }
            guard errno == EINPROGRESS else { continue }

            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var pollRC: Int32 = 0
            repeat {
                pollRC = Darwin.poll(&pfd, 1, timeoutMs)
            } while pollRC < 0 && errno == EINTR

            guard pollRC > 0, (pfd.revents & Int16(POLLOUT)) != 0 else { continue }

            var soErr: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0 && soErr == 0 {
                return max(0.5, (CFAbsoluteTimeGetCurrent() - start) * 1000.0)
            }
        }
        return nil
    }

    public static func isLocalADBTransportOnline(serial: String) -> Bool {
        let adb = ADBClient.shared()
        guard adb.isADBLaunched else { return false }
        let listenPort = Int(adb.listenPort)
        guard listenPort > 0,
              let sock = try? ADBPOSIXSocket.connectLocalADB(port: listenPort, timeoutSeconds: 0.8) else {
            return false
        }
        defer { sock.close() }
        return (try? sock.switchTransport(serial: serial)) != nil
    }

    public static func connectAndVerifyADB(serial: String, timeout: TimeInterval) async -> ADBEndpointConnectAttempt {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard ADBClient.shared().ensureADBLaunched() else {
                    continuation.resume(returning: .failed(
                        NSLocalizedString("ADB service is not ready yet. Please try again.", comment: "ADB not ready")
                    ))
                    return
                }

                if isLocalADBTransportOnline(serial: serial) {
                    continuation.resume(returning: .connected)
                    return
                }

                let connectRes = executeADBWithTimeout(["connect", serial], timeout: timeout)
                switch connectRes {
                case .timedOut:
                    continuation.resume(returning: .failed(
                        NSLocalizedString("Connection timed out.", comment: "Timed out")
                    ))
                    return
                case .completed(let out, let rc):
                    let lower = out.lowercased()
                    if lower.contains("unauthorized") || lower.contains("failed to authenticate") {
                        continuation.resume(returning: .unauthorized(out))
                        return
                    }
                    if lower.contains("offline") {
                        continuation.resume(returning: .offline(out))
                        return
                    }
                    if rc != 0 || ADBMediaEncoderProbeService.connectOutputIndicatesFailure(out) {
                        let msg = out.trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(returning: .failed(msg.isEmpty ? "ADB connect failed" : msg))
                        return
                    }
                }

                if isLocalADBTransportOnline(serial: serial) {
                    continuation.resume(returning: .connected)
                    return
                }

                // Confirm exact state via `adb devices -l` (distinguishes unauthorized vs offline vs ready)
                if case .completed(let devicesOut, let code) = executeADBWithTimeout(["devices", "-l"], timeout: 3.5),
                   code == 0 {
                    switch DeviceIdentityResolver.parseADBDeviceState(devicesOut, matchingSerial: serial) {
                    case .device:
                        continuation.resume(returning: .connected)
                    case .unauthorized:
                        continuation.resume(returning: .unauthorized(
                            String(
                                format: NSLocalizedString("Device connect status:\n%@ -> %@\n\nPlease check and accept the ADB authorization request on your device.", comment: "ADB unauthorized message"),
                                serial,
                                NSLocalizedString("unauthorized", comment: "unauthorized status")
                            )
                        ))
                    case .offline:
                        continuation.resume(returning: .offline(
                            NSLocalizedString("Device is offline.", comment: "ADB offline message")
                        ))
                    default:
                        continuation.resume(returning: .failed(
                            NSLocalizedString("ADB device not ready.", comment: "ADB not ready")
                        ))
                    }
                } else {
                    continuation.resume(returning: .failed(
                        NSLocalizedString("Unable to verify ADB device state.", comment: "ADB state verify failed")
                    ))
                }
            }
        }
    }

    private enum ADBExecResult {
        case completed(String, Int32)
        case timedOut
    }

    private static func executeADBWithTimeout(_ args: [String], timeout: TimeInterval) -> ADBExecResult {
        let sem = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var capturedOut = ""
        var capturedRC: Int32 = -1
        var done = false

        ADBClient.shared().executeADBCommandAsync(args) { out, rc in
            lock.lock()
            if !done {
                done = true
                capturedOut = out ?? ""
                capturedRC = rc
            }
            lock.unlock()
            sem.signal()
        }

        if sem.wait(timeout: .now() + timeout) == .timedOut {
            return .timedOut
        }
        lock.lock()
        let result = ADBExecResult.completed(capturedOut, capturedRC)
        lock.unlock()
        return result
    }
}
