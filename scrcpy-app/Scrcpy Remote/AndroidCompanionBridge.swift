//
//  AndroidCompanionBridge.swift
//  Scrcpy Remote
//
//  Manages unified Android companion & remote-camera ecosystem inspection, launch,
//  permission auto-grant (`NotificationListener`, `POST_NOTIFICATIONS`, battery whitelist),
//  controlled Remote Camera start/stop (`CMD {"op":"start_remote_cam"|"stop_remote_cam"|"remote_cam_status"}`),
//  and lock-free `localabstract:scrcpy_companion` communication.
//
//  Single active Android contract (`Scrcpy Link Companion`, `com.fengkaobanli.scrcpylink`):
//  - CompanionService:              com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService
//  - CompanionNotificationListener: com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener
//  - CompanionLaunchActivity:       com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionLaunchActivity
//  - Companion socket:              localabstract:scrcpy_companion (PROTOCOL_VERSION = 3)
//  - Remote camera & haptics:       TCP 19527 (SCAM / SCMC), controlled in-process via `CMD` (v1.2.1+ / versionCode >= 4)
//
//  Legacy packages (`com.fengkaobanli.scrcpycam`, `com.scrcpy.remote.companion`) are no longer
//  used as runtime fallback targets; iOS only detects them as residue and offers confirmed one-tap uninstall.
//

import Foundation
import UIKit

public enum AndroidCompanionProtocol {
    // MARK: - Active Unified Package (`com.fengkaobanli.scrcpylink`)
    public static let unifiedPackageName = "com.fengkaobanli.scrcpylink"
    public static let camPackageName = unifiedPackageName
    public static let packageName = unifiedPackageName

    /// Minimum versionCode for Companion v3 basic features (`v1.2.0`).
    public static let unifiedMinimumCompanionVersionCode = 3
    /// Recommended versionCode with full remote camera CMD control & expanded permissions telemetry (`v1.2.1`).
    public static let unifiedExpectedVersionCode = 4
    public static let unifiedExpectedVersionName = "1.2.1"
    public static let remoteCamControlMinVersionCode = 4
    public static let remoteCamControlMinVersionName = "1.2.1"
    public static let expectedVersionCode = unifiedExpectedVersionCode
    public static let expectedVersionName = unifiedExpectedVersionName

    public static let unifiedServiceComponent = "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService"
    public static let unifiedStartAction = "com.fengkaobanli.scrcpylink.action.COMPANION_START"
    public static let unifiedStopAction = "com.fengkaobanli.scrcpylink.action.COMPANION_STOP"
    public static let unifiedNotificationListenerComponent = "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener"
    public static let unifiedLaunchActivityComponent = "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionLaunchActivity"

    public static let serviceComponent = unifiedServiceComponent
    public static let notificationListenerComponent = unifiedNotificationListenerComponent
    public static let trampolineActivity = unifiedLaunchActivityComponent

    // MARK: - Legacy Residue Cleanup Identifiers Only (No Runtime Fallback)
    public static let legacyCamPackageName = "com.fengkaobanli.scrcpycam"
    public static let legacyPackageName = "com.scrcpy.remote.companion"
    public static let legacyResiduePackageNames: [String] = [
        legacyCamPackageName,
        legacyPackageName
    ]

    // MARK: - Shared Wire Protocol
    public static let socketName = "scrcpy_companion"
    public static let expectedProtocolVersion = 3
    public static let camDefaultPort: Int = 19527

    // MARK: - Remote Camera CMD Ops (`v1.2.1`+)
    public static let remoteCamStartOp = "start_remote_cam"
    public static let remoteCamStopOp = "stop_remote_cam"
    public static let remoteCamStatusOp = "remote_cam_status"

    // MARK: - ADB Shell Command Builders

    public static func buildStartForegroundServiceShellCommand() -> String {
        "am start-foreground-service --user 0 -a \(unifiedStartAction) -n \(unifiedServiceComponent) 2>&1"
    }

    public static func buildStartBackgroundServiceShellCommand() -> String {
        "am startservice --user 0 -a \(unifiedStartAction) -n \(unifiedServiceComponent) 2>&1"
    }

    public static func buildStartServiceShellCommand() -> String {
        "am start-foreground-service -n \(unifiedServiceComponent) 2>&1 || am startservice -n \(unifiedServiceComponent) 2>&1"
    }

    public static func buildLaunchTrampolineShellCommand() -> String {
        "am start --user 0 -f 0x10000000 -n \(unifiedLaunchActivityComponent) 2>&1"
    }

    public static func buildAllowNotificationListenerShellCommand() -> String {
        "cmd notification allow_listener \(unifiedNotificationListenerComponent) 2>&1"
    }

    public static func buildGrantPostNotificationsShellCommand() -> String {
        "pm grant \(unifiedPackageName) android.permission.POST_NOTIFICATIONS 2>&1"
    }

    public static func buildAddBatteryWhitelistShellCommand() -> String {
        "dumpsys deviceidle whitelist +\(unifiedPackageName) 2>&1"
    }

    public static func buildAllowRunAnyInBackgroundShellCommand() -> String {
        "cmd appops set \(unifiedPackageName) RUN_ANY_IN_BACKGROUND allow 2>&1"
    }

    public static func buildUninstallPackageCommand(_ packageName: String) -> String {
        "pm uninstall \(packageName) 2>&1"
    }

    public static func buildStopPackageCommand(_ packageName: String) -> String {
        "am force-stop \(packageName) 2>&1"
    }

    // MARK: - Shell Error Detection & Parsers

    /// Detects shell/AMS failure outputs even when `am` exits with status code 0.
    public static func shellOutputIndicatesLaunchError(_ output: String) -> Bool {
        let lower = output.lowercased()
        if lower.isEmpty { return false }
        return lower.contains("error:")
            || lower.contains("exception")
            || lower.contains("not allowed")
            || lower.contains("permission denial")
            || lower.contains("does not exist")
            || lower.contains("unable to start")
            || lower.contains("failed to start")
            || lower.contains("securityexception")
    }

    /// Detects `pm grant` / `dumpsys` / `cmd appops` failures even if exit code is 0.
    public static func shellOutputIndicatesPermissionGrantError(_ output: String) -> Bool {
        let lower = output.lowercased()
        if lower.isEmpty { return false }
        return lower.contains("error")
            || lower.contains("exception")
            || lower.contains("denied")
            || lower.contains("not allowed")
            || lower.contains("neither user")
            || lower.contains("unknown permission")
            || lower.contains("unknown package")
            || lower.contains("operation not allowed")
    }

    /// Converts raw `am` / `dumpsys` outputs into an actionable, user-readable message plus a compact technical detail string.
    public static func summarizeLaunchFailure(
        shellOutputs: [String],
        hasLegacyResidue: Bool
    ) -> (userMessage: String, technicalDetail: String) {
        let cleanedOutputs = shellOutputs
            .map { raw in
                raw.replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
        let combined = cleanedOutputs.joined(separator: " | ")
        let lower = combined.lowercased()
        let compactDetail = String(combined.prefix(220))

        if lower.contains("foregroundservicestartnotallowedexception")
            || lower.contains("not allowed to start service")
            || lower.contains("app is in background")
            || lower.contains("time limit already exhausted") {
            return (
                NSLocalizedString(
                    "Android background restriction blocked auto-start. Open Scrcpy Link Companion once on your phone and tap Start Companion (or allow background activity).",
                    comment: "Companion start blocked by Android background FGS restriction"
                ),
                compactDetail
            )
        }

        if lower.contains("does not exist")
            || lower.contains("unable to find explicit activity")
            || lower.contains("service not found") {
            return (
                NSLocalizedString(
                    "Companion service component was not found in Scrcpy Link Companion. Please reinstall Scrcpy Link Companion v1.2.1+ on Android.",
                    comment: "Companion component missing in APK"
                ),
                compactDetail
            )
        }

        if lower.contains("securityexception") || lower.contains("permission denial") {
            return (
                NSLocalizedString(
                    "Android denied ADB permission to launch the companion service. Please open Scrcpy Link Companion on your phone to start it manually.",
                    comment: "Companion launch permission denial"
                ),
                compactDetail
            )
        }

        if lower.contains("address already in use") || hasLegacyResidue {
            return (
                NSLocalizedString(
                    "Scrcpy Link Companion did not respond on scrcpy_companion. Uninstall the legacy companion package(s) below or open Scrcpy Link Companion on your phone and tap Start.",
                    comment: "Companion did not respond with legacy residue present"
                ),
                compactDetail
            )
        }

        return (
            NSLocalizedString(
                "Scrcpy Link Companion did not respond after launch attempts. Open Scrcpy Link Companion on Android and tap Start Companion, or check Battery / Auto-Launch permissions.",
                comment: "Unified companion start timeout"
            ),
            compactDetail
        )
    }

    /// Parses `settings get secure enabled_notification_listeners` strictly for `com.fengkaobanli.scrcpylink`.
    public static func parseNotificationListenerAccess(fromEnabledListenersOutput output: String) -> Bool {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "null" else {
            return false
        }

        for rawEntry in trimmed.components(separatedBy: ":") {
            let entry = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entry.isEmpty else { continue }
            let parts = entry.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let pkg = String(parts[0])
            let cls = String(parts[1])
            let normalizedClass = cls.hasPrefix(".") ? (pkg + cls) : cls
            if pkg == unifiedPackageName && normalizedClass == "com.scrcpy.remote.companion.CompanionNotificationListener" {
                return true
            }
        }
        return false
    }

    /// Builds a colon-separated `enabled_notification_listeners` value appending `component`
    /// if it is not already present (used as a fallback when `cmd notification allow_listener` fails).
    public static func buildMergedEnabledListenersValue(existingOutput: String, adding component: String) -> String {
        let trimmed = existingOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingEntries: [String]
        if trimmed.isEmpty || trimmed.lowercased() == "null" {
            existingEntries = []
        } else {
            existingEntries = trimmed
                .components(separatedBy: ":")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        if existingEntries.contains(component) {
            return existingEntries.joined(separator: ":")
        }
        return (existingEntries + [component]).joined(separator: ":")
    }

    /// Parses Android 13+ `POST_NOTIFICATIONS` state from `dumpsys package com.fengkaobanli.scrcpylink`.
    /// On Android 12 and below (`sdkInt > 0 && sdkInt < 33`), returns `true`.
    public static func parsePostNotificationsGranted(
        fromDumpsysPackageOutput output: String,
        sdkInt: Int = 0
    ) -> Bool {
        if sdkInt > 0 && sdkInt < 33 {
            return true
        }
        guard !output.isEmpty else { return false }
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.contains("android.permission.POST_NOTIFICATIONS") else { continue }
            if line.contains("granted=true") {
                return true
            }
            if line.contains("granted=false") {
                return false
            }
        }
        return false
    }

    /// Parses `dumpsys deviceidle whitelist` output strictly for `com.fengkaobanli.scrcpylink`.
    /// Typical line format: `user,com.fengkaobanli.scrcpylink,10321` or `system-exemption,com.fengkaobanli.scrcpylink,10321`.
    public static func parseBatteryWhitelistGranted(fromDeviceIdleWhitelistOutput output: String) -> Bool {
        guard !output.isEmpty else { return false }
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let fields = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if fields.contains(unifiedPackageName) {
                return true
            }
        }
        return false
    }

    // MARK: - Companion Socket Protocol Framing

    public static func buildListRequest(extraClones: [String] = []) -> String {
        if extraClones.isEmpty {
            return "LIST\n"
        }
        let cleaned = extraClones.filter { RemoteAppListParser.isValidAndroidPackageName($0) }
        guard !cleaned.isEmpty else { return "LIST\n" }
        return "LIST extra_clones=\(cleaned.joined(separator: ","))\n"
    }

    public static func buildIconsRequest(
        mode: String,
        iconSize: Int = 112,
        includeSystemApps: Bool = false,
        extraClones: [String] = []
    ) -> String {
        let safeMode = mode.replacingOccurrences(of: " ", with: "")
        let clampedSize = max(48, min(192, iconSize))
        let sysFlag = includeSystemApps ? "1" : "0"
        var parts = ["ICONS", "mode=\(safeMode)", "size=\(clampedSize)", "system=\(sysFlag)"]
        let cleaned = extraClones.filter { RemoteAppListParser.isValidAndroidPackageName($0) }
        if !cleaned.isEmpty {
            parts.append("extra_clones=\(cleaned.joined(separator: ","))")
        }
        return parts.joined(separator: " ") + "\n"
    }

    /// Builds a `v1.2.1+` controlled Remote Camera command line (`CMD {"op":"..."}\n`).
    public static func buildRemoteCamCommandLine(op: String) -> String {
        "CMD {\"op\":\"\(op)\"}\n"
    }

    public struct PongInfo: Equatable, Sendable {
        public let protocolVersion: Int
        public let brand: String
        public let sdkInt: Int

        public init(protocolVersion: Int, brand: String, sdkInt: Int) {
            self.protocolVersion = protocolVersion
            self.brand = brand
            self.sdkInt = sdkInt
        }
    }

    public static func parsePongLine(_ line: String) -> PongInfo? {
        let fields = line.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\t")
        guard fields.count >= 4, fields[0] == "PONG",
              let proto = Int(fields[1]),
              let sdk = Int(fields[3]) else {
            return nil
        }
        return PongInfo(protocolVersion: proto, brand: fields[2], sdkInt: sdk)
    }

    /// Structured response from `CMD {"op":"start_remote_cam"|"stop_remote_cam"|"remote_cam_status"}`.
    public struct RemoteCameraCommandResponse: Equatable, Sendable {
        public let ok: Bool
        public let op: String
        public let action: String
        public let running: Bool
        public let starting: Bool
        public let port: Int
        public let engine: String
        public let streaming: Bool
        public let clientConnected: Bool
        public let hapticEnabled: Bool
        public let lsposedActive: Bool
        public let launchedVia: String
        public let errorCode: String
        public let error: String

        public init(
            ok: Bool,
            op: String = "",
            action: String = "",
            running: Bool = false,
            starting: Bool = false,
            port: Int = AndroidCompanionProtocol.camDefaultPort,
            engine: String = "",
            streaming: Bool = false,
            clientConnected: Bool = false,
            hapticEnabled: Bool = false,
            lsposedActive: Bool = false,
            launchedVia: String = "",
            errorCode: String = "",
            error: String = ""
        ) {
            self.ok = ok
            self.op = op
            self.action = action
            self.running = running
            self.starting = starting
            self.port = port
            self.engine = engine
            self.streaming = streaming
            self.clientConnected = clientConnected
            self.hapticEnabled = hapticEnabled
            self.lsposedActive = lsposedActive
            self.launchedVia = launchedVia
            self.errorCode = errorCode
            self.error = error
        }
    }

    public static func parseRemoteCamCommandResponse(_ line: String) -> RemoteCameraCommandResponse? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        func boolVal(_ any: Any?) -> Bool {
            if let b = any as? Bool { return b }
            if let n = any as? NSNumber { return n.boolValue }
            if let s = any as? String { return s == "true" || s == "1" }
            return false
        }

        func intVal(_ any: Any?, defaultValue: Int) -> Int {
            if let n = any as? NSNumber { return n.intValue }
            if let s = any as? String, let v = Int(s) { return v }
            return defaultValue
        }

        let portValue = intVal(obj["port"], defaultValue: camDefaultPort)
        return RemoteCameraCommandResponse(
            ok: boolVal(obj["ok"]),
            op: (obj["op"] as? String) ?? "",
            action: (obj["action"] as? String) ?? "",
            running: boolVal(obj["running"]),
            starting: boolVal(obj["starting"]),
            port: portValue > 0 ? portValue : camDefaultPort,
            engine: (obj["engine"] as? String) ?? "",
            streaming: boolVal(obj["streaming"]),
            clientConnected: boolVal(obj["client_connected"]),
            hapticEnabled: boolVal(obj["haptic_enabled"]),
            lsposedActive: boolVal(obj["lsposed_active"]),
            launchedVia: (obj["launched_via"] as? String) ?? "",
            errorCode: (obj["error_code"] as? String) ?? "",
            error: (obj["error"] as? String) ?? ""
        )
    }

    /// Maps Android `v1.2.1` Remote Camera `error_code` values into clear localized explanations.
    public static func localizedRemoteCamErrorMessage(errorCode: String, fallbackError: String) -> String {
        switch errorCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "fgs_start_blocked":
            return NSLocalizedString(
                "Android blocked background startup of the Remote Camera foreground service. Open Scrcpy Link Companion once on your phone or exempt it from battery optimization, then retry.",
                comment: "Remote camera FGS blocked error"
            )
        case "root_unavailable":
            return NSLocalizedString(
                "Root permission is not granted for System ReCam. Grant Root to Scrcpy Link Companion in Magisk/KernelSU on Android, or switch to LSPosed mode.",
                comment: "Remote camera root unavailable error"
            )
        case "lsposed_inactive":
            return NSLocalizedString(
                "LSPosed module is not active. Enable Scrcpy Link Companion in LSPosed Manager on Android (with target camera apps scoped) or switch to System ReCam.",
                comment: "Remote camera LSPosed inactive error"
            )
        case "start_failed":
            return NSLocalizedString(
                "Failed to start the Remote Camera & Haptics service on Android. Open Scrcpy Link Companion on your phone to inspect Root/LSPosed logs.",
                comment: "Remote camera start failed error"
            )
        case "stop_failed":
            return NSLocalizedString(
                "Failed to stop the Remote Camera & Haptics service on Android.",
                comment: "Remote camera stop failed error"
            )
        case "invalid_context":
            return NSLocalizedString(
                "Companion service context is unavailable on Android. Restart Scrcpy Link Companion and try again.",
                comment: "Remote camera invalid context error"
            )
        default:
            let trimmedFallback = fallbackError.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedFallback.isEmpty {
                let lower = trimmedFallback.lowercased()
                if lower.contains("unknown action") || lower.contains("unknown op") {
                    return NSLocalizedString(
                        "Remote Camera start/stop requires Scrcpy Link Companion v1.2.1+ on Android. Please upgrade the Android companion APK.",
                        comment: "Remote camera requires v1.2.1 upgrade"
                    )
                }
                return trimmedFallback
            }
            return NSLocalizedString(
                "Remote Camera control request failed. Check that Scrcpy Link Companion v1.2.1+ is installed and running on Android.",
                comment: "Remote camera generic error"
            )
        }
    }

    public static func parsePackageVersionInfo(fromDumpsysOutput output: String) -> (versionCode: Int, versionName: String)? {
        guard !output.isEmpty else { return nil }
        var versionCode = 0
        var versionName = ""
        if let range = output.range(of: "versionCode=") {
            let digits = output[range.upperBound...].prefix { $0.isNumber }
            versionCode = Int(digits) ?? 0
        }
        if let range = output.range(of: "versionName=") {
            let rest = output[range.upperBound...]
            versionName = String(rest.prefix { !$0.isWhitespace && $0 != "\n" && $0 != "\r" })
        }
        guard versionCode > 0 || !versionName.isEmpty else { return nil }
        return (versionCode, versionName)
    }
}

// MARK: - Unified Ecosystem Status Models

public enum AndroidUnifiedInstallState: Equatable, Sendable {
    /// `com.fengkaobanli.scrcpylink` v1.2.1+ (`versionCode >= 4`) is installed with full remote control.
    case unifiedReady
    /// `com.fengkaobanli.scrcpylink` is installed with an older version (`versionCode < 4`), e.g. v1.2.0.
    case unifiedNeedsUpgrade
    /// `com.fengkaobanli.scrcpylink` is not installed.
    case notInstalled
}

public struct AndroidUnifiedAppStatus: Equatable, Sendable {
    public let packageName: String
    public let isInstalled: Bool
    public let versionCode: Int
    public let versionName: String
    public let expectedVersionCode: Int
    public let expectedVersionName: String

    /// True when Companion v3 basic service is supported (`versionCode >= 3`, v1.2.0+).
    public var supportsCompanion: Bool {
        isInstalled && versionCode >= AndroidCompanionProtocol.unifiedMinimumCompanionVersionCode
    }

    /// True when Remote Camera CMD control (`start_remote_cam`/`stop_remote_cam`/`remote_cam_status`) is supported (`versionCode >= 4`, v1.2.1+).
    public var supportsRemoteCamControl: Bool {
        isInstalled && versionCode >= AndroidCompanionProtocol.remoteCamControlMinVersionCode
    }

    /// True when the latest full-feature version (`versionCode >= expectedVersionCode`) is installed.
    public var isUnifiedVersion: Bool {
        isInstalled && versionCode >= expectedVersionCode
    }

    public var needsUpgrade: Bool {
        isInstalled && versionCode < expectedVersionCode
    }
}

public struct AndroidCompanionServiceStatus: Equatable, Sendable {
    public let isRunning: Bool
    public let protocolVersion: Int
    public let deviceBrand: String
    public let deviceSdkInt: Int
    public let notificationAccessGranted: Bool
    public let postNotificationsGranted: Bool
    public let batteryOptimizationIgnored: Bool

    public init(
        isRunning: Bool,
        protocolVersion: Int,
        deviceBrand: String,
        deviceSdkInt: Int,
        notificationAccessGranted: Bool,
        postNotificationsGranted: Bool = false,
        batteryOptimizationIgnored: Bool = false
    ) {
        self.isRunning = isRunning
        self.protocolVersion = protocolVersion
        self.deviceBrand = deviceBrand
        self.deviceSdkInt = deviceSdkInt
        self.notificationAccessGranted = notificationAccessGranted
        self.postNotificationsGranted = postNotificationsGranted
        self.batteryOptimizationIgnored = batteryOptimizationIgnored
    }
}

public struct AndroidRemoteCamServiceStatus: Equatable, Sendable {
    public let port: Int
    public let isPortReachable: Bool
    public let isServiceRunning: Bool
    public let isStarting: Bool
    public let engine: String
    public let isStreaming: Bool
    public let clientConnected: Bool
    public let hapticEnabled: Bool
    public let lsposedActive: Bool

    public var isActive: Bool {
        isServiceRunning || isPortReachable
    }

    public init(
        port: Int = AndroidCompanionProtocol.camDefaultPort,
        isPortReachable: Bool = false,
        isServiceRunning: Bool = false,
        isStarting: Bool = false,
        engine: String = "",
        isStreaming: Bool = false,
        clientConnected: Bool = false,
        hapticEnabled: Bool = false,
        lsposedActive: Bool = false
    ) {
        self.port = port
        self.isPortReachable = isPortReachable
        self.isServiceRunning = isServiceRunning
        self.isStarting = isStarting
        self.engine = engine
        self.isStreaming = isStreaming
        self.clientConnected = clientConnected
        self.hapticEnabled = hapticEnabled
        self.lsposedActive = lsposedActive
    }
}

public struct AndroidLegacyCompanionStatus: Equatable, Sendable {
    public let packageName: String
    public let isInstalled: Bool
    public let versionCode: Int
    public let versionName: String

    public init(packageName: String, isInstalled: Bool, versionCode: Int, versionName: String) {
        self.packageName = packageName
        self.isInstalled = isInstalled
        self.versionCode = versionCode
        self.versionName = versionName
    }
}

public struct AndroidEcosystemStatusReport: Equatable, Sendable {
    public let checkedAt: Date
    public let serial: String
    public let app: AndroidUnifiedAppStatus
    public let companionService: AndroidCompanionServiceStatus
    public let remoteCamService: AndroidRemoteCamServiceStatus
    public let legacyCamApp: AndroidLegacyCompanionStatus
    public let legacyCompanion: AndroidLegacyCompanionStatus

    /// True when `com.fengkaobanli.scrcpylink` v1.2.1+ (`versionCode >= 4`) is installed.
    public var isUnifiedApp: Bool {
        app.isUnifiedVersion
    }

    /// True when `com.fengkaobanli.scrcpylink` is installed and supports Companion v3 (`versionCode >= 3`).
    public var canLaunchCompanion: Bool {
        app.supportsCompanion
    }

    /// True when `com.fengkaobanli.scrcpylink` is installed and supports remote camera CMD control (`versionCode >= 4`).
    public var canControlRemoteCam: Bool {
        app.supportsRemoteCamControl
    }

    /// True when `com.fengkaobanli.scrcpylink` is installed but older than `v1.2.1` (`versionCode < 4`).
    public var needsUnifiedUpgrade: Bool {
        app.needsUpgrade
    }

    /// True when legacy `com.fengkaobanli.scrcpycam` is still installed on the Android device.
    public var hasLegacyCamResidue: Bool {
        legacyCamApp.isInstalled
    }

    /// True when deprecated standalone `com.scrcpy.remote.companion` is still installed on the Android device.
    public var hasLegacyStandaloneResidue: Bool {
        legacyCompanion.isInstalled
    }

    /// All legacy packages still installed on the Android device (shown for one-tap cleanup regardless of primary install state).
    public var legacyResiduePackages: [AndroidLegacyCompanionStatus] {
        var items: [AndroidLegacyCompanionStatus] = []
        if legacyCamApp.isInstalled { items.append(legacyCamApp) }
        if legacyCompanion.isInstalled { items.append(legacyCompanion) }
        return items
    }

    public var hasLegacyResidue: Bool {
        !legacyResiduePackages.isEmpty
    }

    public var activePackageName: String {
        AndroidCompanionProtocol.unifiedPackageName
    }

    public var installState: AndroidUnifiedInstallState {
        if app.isUnifiedVersion {
            return .unifiedReady
        }
        if app.needsUpgrade {
            return .unifiedNeedsUpgrade
        }
        return .notInstalled
    }

    public var notificationAccessGranted: Bool {
        app.isInstalled && companionService.notificationAccessGranted
    }

    public var postNotificationsGranted: Bool {
        app.isInstalled && companionService.postNotificationsGranted
    }

    public var batteryOptimizationIgnored: Bool {
        app.isInstalled && companionService.batteryOptimizationIgnored
    }

    /// Pure factory for deterministic status classification and unit testing.
    public static func build(
        serial: String,
        unifiedDumpsysOutput: String,
        legacyCamDumpsysOutput: String = "",
        legacyDumpsysOutput: String = "",
        enabledListenersOutput: String,
        deviceIdleWhitelistOutput: String = "",
        deviceSdkInt: Int = 0,
        pong: AndroidCompanionProtocol.PongInfo?,
        telemetryPermissions: CompanionPermissionsState? = nil,
        remoteCamCommandStatus: AndroidCompanionProtocol.RemoteCameraCommandResponse? = nil,
        camPort: Int = AndroidCompanionProtocol.camDefaultPort,
        camPortReachable: Bool,
        checkedAt: Date = Date()
    ) -> AndroidEcosystemStatusReport {
        let unifiedInfo = AndroidCompanionProtocol.parsePackageVersionInfo(fromDumpsysOutput: unifiedDumpsysOutput)
        let legacyCamInfo = AndroidCompanionProtocol.parsePackageVersionInfo(fromDumpsysOutput: legacyCamDumpsysOutput)
        let legacyInfo = AndroidCompanionProtocol.parsePackageVersionInfo(fromDumpsysOutput: legacyDumpsysOutput)

        let effectiveSdkInt = (pong?.sdkInt ?? 0) > 0 ? (pong?.sdkInt ?? 0) : deviceSdkInt
        let notifListenerFromSettings = AndroidCompanionProtocol.parseNotificationListenerAccess(
            fromEnabledListenersOutput: enabledListenersOutput
        )
        let notifListenerGranted = notifListenerFromSettings || (telemetryPermissions?.notificationListenerEnabled ?? false)

        let postNotifFromDump = AndroidCompanionProtocol.parsePostNotificationsGranted(
            fromDumpsysPackageOutput: unifiedDumpsysOutput,
            sdkInt: effectiveSdkInt
        )
        let postNotifGranted = postNotifFromDump || (telemetryPermissions?.postNotificationsEnabled ?? false)

        let batteryFromWhitelist = AndroidCompanionProtocol.parseBatteryWhitelistGranted(
            fromDeviceIdleWhitelistOutput: deviceIdleWhitelistOutput
        )
        let batteryIgnored = batteryFromWhitelist || (telemetryPermissions?.ignoringBatteryOptimizations ?? false)

        let appStatus = AndroidUnifiedAppStatus(
            packageName: AndroidCompanionProtocol.unifiedPackageName,
            isInstalled: unifiedInfo != nil,
            versionCode: unifiedInfo?.versionCode ?? 0,
            versionName: unifiedInfo?.versionName ?? "",
            expectedVersionCode: AndroidCompanionProtocol.unifiedExpectedVersionCode,
            expectedVersionName: AndroidCompanionProtocol.unifiedExpectedVersionName
        )

        let companionSvc = AndroidCompanionServiceStatus(
            isRunning: pong != nil,
            protocolVersion: pong?.protocolVersion ?? 0,
            deviceBrand: pong?.brand ?? "",
            deviceSdkInt: effectiveSdkInt,
            notificationAccessGranted: notifListenerGranted,
            postNotificationsGranted: postNotifGranted,
            batteryOptimizationIgnored: batteryIgnored
        )

        let resolvedPort: Int = {
            if let p = remoteCamCommandStatus?.port, p > 0 { return p }
            if let p = telemetryPermissions?.remoteCamPort, p > 0 { return p }
            return camPort > 0 ? camPort : AndroidCompanionProtocol.camDefaultPort
        }()

        let camSvc = AndroidRemoteCamServiceStatus(
            port: resolvedPort,
            isPortReachable: camPortReachable,
            isServiceRunning: (remoteCamCommandStatus?.running ?? false) || (telemetryPermissions?.remoteCamRunning ?? false),
            isStarting: remoteCamCommandStatus?.starting ?? false,
            engine: remoteCamCommandStatus?.engine ?? "",
            isStreaming: remoteCamCommandStatus?.streaming ?? false,
            clientConnected: remoteCamCommandStatus?.clientConnected ?? false,
            hapticEnabled: remoteCamCommandStatus?.hapticEnabled ?? false,
            lsposedActive: remoteCamCommandStatus?.lsposedActive ?? false
        )

        let legacyCamStatus = AndroidLegacyCompanionStatus(
            packageName: AndroidCompanionProtocol.legacyCamPackageName,
            isInstalled: legacyCamInfo != nil,
            versionCode: legacyCamInfo?.versionCode ?? 0,
            versionName: legacyCamInfo?.versionName ?? ""
        )
        let legacyStatus = AndroidLegacyCompanionStatus(
            packageName: AndroidCompanionProtocol.legacyPackageName,
            isInstalled: legacyInfo != nil,
            versionCode: legacyInfo?.versionCode ?? 0,
            versionName: legacyInfo?.versionName ?? ""
        )
        return AndroidEcosystemStatusReport(
            checkedAt: checkedAt,
            serial: serial,
            app: appStatus,
            companionService: companionSvc,
            remoteCamService: camSvc,
            legacyCamApp: legacyCamStatus,
            legacyCompanion: legacyStatus
        )
    }
}

public final class AndroidCompanionBridge {
    public static let shared = AndroidCompanionBridge()

    private let lifecycleQueue = DispatchQueue(label: "com.fengkaobanli.scrcpylink.companion.lifecycle")
    private let diagLock = NSLock()
    private var _lastStatusNote: String = ""

    // Per-serial circuit breaker so unreachable/offline/unauthorized devices never spin.
    private struct FailureBackoffState {
        var failureCount: Int
        var nextRetryAt: Date
        var lastError: String
    }
    private let backoffLock = NSLock()
    private var failureBackoffs: [String: FailureBackoffState] = [:]

    public var lastStatusNote: String {
        diagLock.lock()
        defer { diagLock.unlock() }
        return _lastStatusNote
    }

    private func setStatusNote(_ note: String) {
        diagLock.lock()
        _lastStatusNote = note
        diagLock.unlock()
    }

    /// Clears failure backoff for a serial (e.g. when the user manually refreshes or reconnects).
    public func resetFailureBackoff(for serial: String) {
        backoffLock.lock()
        failureBackoffs.removeValue(forKey: serial)
        backoffLock.unlock()
    }

    /// Exposed for unit testing of circuit-breaker cooldown calculation.
    public static func cooldownSeconds(forFailureCount count: Int) -> TimeInterval {
        switch count {
        case ...0: return 0
        case 1: return 15
        case 2: return 45
        case 3: return 120
        default: return 300
        }
    }

    private func remainingBackoff(for serial: String) -> (seconds: TimeInterval, lastError: String)? {
        backoffLock.lock()
        defer { backoffLock.unlock() }
        guard let state = failureBackoffs[serial] else { return nil }
        let remaining = state.nextRetryAt.timeIntervalSinceNow
        return remaining > 0 ? (remaining, state.lastError) : nil
    }

    private func recordFailure(for serial: String, error: String) {
        backoffLock.lock()
        let prev = failureBackoffs[serial]?.failureCount ?? 0
        let count = prev + 1
        let cooldown = Self.cooldownSeconds(forFailureCount: count)
        failureBackoffs[serial] = FailureBackoffState(
            failureCount: count,
            nextRetryAt: Date().addingTimeInterval(cooldown),
            lastError: error
        )
        backoffLock.unlock()
        setStatusNote(error)
    }

    private func recordSuccess(for serial: String) {
        backoffLock.lock()
        failureBackoffs.removeValue(forKey: serial)
        backoffLock.unlock()
    }

    private func isTransportOnline(serial: String, listenPort: Int) -> Bool {
        guard listenPort > 0,
              let probe = try? ADBPOSIXSocket.connectLocalADB(port: listenPort, timeoutSeconds: 1.5) else {
            return false
        }
        defer { probe.close() }
        return (try? probe.switchTransport(serial: serial)) != nil
    }

    public struct StartResult: Equatable, Sendable {
        public let pong: AndroidCompanionProtocol.PongInfo?
        public let userMessage: String
        public let technicalDetail: String

        public var succeeded: Bool { pong != nil }
    }

    public struct RemoteActionResult: Equatable, Sendable {
        public let succeeded: Bool
        public let userMessage: String
        public let technicalDetail: String
    }

    public struct RemoteCameraActionResult: Equatable, Sendable {
        public let succeeded: Bool
        public let response: AndroidCompanionProtocol.RemoteCameraCommandResponse?
        public let userMessage: String
        public let technicalDetail: String
    }

    public struct LegacyCleanupResult: Equatable, Sendable {
        public let removedPackages: [String]
        public let failedPackages: [String]
        public let output: String

        public var succeeded: Bool {
            !removedPackages.isEmpty && failedPackages.isEmpty
        }
    }

    private init() {}

    /// Ensures `Scrcpy Link Companion` (`com.fengkaobanli.scrcpylink`) is actively listening on
    /// `localabstract:scrcpy_companion`. Legacy packages are never launched as fallback targets.
    public func ensureCompanionReady(
        serial: String,
        listenPort: Int,
        forceReinstall: Bool = false
    ) -> AndroidCompanionProtocol.PongInfo? {
        startCompanionWithDiagnostics(
            serial: serial,
            listenPort: listenPort,
            bypassCooldown: forceReinstall,
            collectExtendedDiagnostics: false
        ).pong
    }

    /// Runs the companion launch pipeline strictly for `com.fengkaobanli.scrcpylink` and returns
    /// structured diagnostics so UI callers can always show an actionable message.
    public func startCompanionWithDiagnostics(
        serial: String,
        listenPort: Int,
        bypassCooldown: Bool = true,
        collectExtendedDiagnostics: Bool = true
    ) -> StartResult {
        if bypassCooldown {
            resetFailureBackoff(for: serial)
        }
        return lifecycleQueue.sync {
            // 0. Circuit breaker: skip repeated automatic background loops until cooldown expires.
            if !bypassCooldown, let backoff = remainingBackoff(for: serial) {
                setStatusNote(backoff.lastError)
                return StartResult(pong: nil, userMessage: backoff.lastError, technicalDetail: "")
            }

            // 1. Fast path (~15ms): already running with matching or newer protocol version.
            if let pong = ping(serial: serial, listenPort: listenPort, timeoutSeconds: 0.8),
               pong.protocolVersion >= AndroidCompanionProtocol.expectedProtocolVersion {
                recordSuccess(for: serial)
                let okMsg = String(
                    format: NSLocalizedString("Companion v%d is running (%@ API %d).", comment: "Companion active status"),
                    pong.protocolVersion,
                    pong.brand,
                    pong.sdkInt
                )
                setStatusNote(okMsg)
                return StartResult(pong: pong, userMessage: okMsg, technicalDetail: "")
            }

            // 1.5. Fast lock-free transport probe BEFORE issuing ADB shell commands.
            guard isTransportOnline(serial: serial, listenPort: listenPort) else {
                let offlineMsg = NSLocalizedString("ADB device is offline or unreachable. Reconnect ADB and try again.", comment: "Companion ADB offline error")
                recordFailure(for: serial, error: offlineMsg)
                return StartResult(pong: nil, userMessage: offlineMsg, technicalDetail: "transport offline: \(serial)")
            }

            // 2. Verify sole supported package `com.fengkaobanli.scrcpylink`.
            let unifiedVersion = queryInstalledVersionCode(
                packageName: AndroidCompanionProtocol.unifiedPackageName,
                serial: serial,
                listenPort: listenPort
            )
            guard unifiedVersion >= AndroidCompanionProtocol.unifiedMinimumCompanionVersionCode else {
                let message = unifiedVersion > 0
                    ? NSLocalizedString(
                        "Current Scrcpy Link Companion is outdated. Upgrade to v1.2.1+ (scrcpy-link-companion-release.apk) on Android.",
                        comment: "Unified upgrade required guidance"
                    )
                    : NSLocalizedString(
                        "Install Scrcpy Link Companion v1.2.1+ (scrcpy-link-companion-release.apk) on your Android device to enable Companion & Remote Camera.",
                        comment: "Install unified companion guidance"
                    )
                recordFailure(for: serial, error: message)
                return StartResult(
                    pong: nil,
                    userMessage: message,
                    technicalDetail: "com.fengkaobanli.scrcpylink versionCode=\(unifiedVersion)"
                )
            }

            var shellOutputs: [String] = []

            // 3A. Foreground service start with explicit `--user 0` and action
            let fgsOut = runShell(
                serial: serial,
                listenPort: listenPort,
                command: AndroidCompanionProtocol.buildStartForegroundServiceShellCommand(),
                timeoutSeconds: 3.5
            )
            if !fgsOut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                shellOutputs.append("fgs: \(fgsOut.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            if !AndroidCompanionProtocol.shellOutputIndicatesLaunchError(fgsOut) {
                if let pong = waitForPing(serial: serial, listenPort: listenPort, attempts: 6, delayMs: 120, pingTimeoutSeconds: 0.6) {
                    recordSuccess(for: serial)
                    let okMsg = "Scrcpy Link Companion v\(pong.protocolVersion) active (\(pong.brand) API \(pong.sdkInt))"
                    setStatusNote(okMsg)
                    return StartResult(pong: pong, userMessage: okMsg, technicalDetail: "")
                }
            }

            // 3B. Plain `am startservice` fallback (works around Android 15 dataSync background FGS limits)
            let bgOut = runShell(
                serial: serial,
                listenPort: listenPort,
                command: AndroidCompanionProtocol.buildStartBackgroundServiceShellCommand(),
                timeoutSeconds: 3.5
            )
            if !bgOut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                shellOutputs.append("svc: \(bgOut.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            if !AndroidCompanionProtocol.shellOutputIndicatesLaunchError(bgOut) {
                if let pong = waitForPing(serial: serial, listenPort: listenPort, attempts: 5, delayMs: 120, pingTimeoutSeconds: 0.6) {
                    recordSuccess(for: serial)
                    let okMsg = "Scrcpy Link Companion v\(pong.protocolVersion) active (\(pong.brand) API \(pong.sdkInt))"
                    setStatusNote(okMsg)
                    return StartResult(pong: pong, userMessage: okMsg, technicalDetail: "")
                }
            }

            // 3C. Translucent trampoline Activity fallback for strict OEM background-service restrictions (Android 14-16 / ColorOS)
            let actOut = runShell(
                serial: serial,
                listenPort: listenPort,
                command: AndroidCompanionProtocol.buildLaunchTrampolineShellCommand(),
                timeoutSeconds: 3.5
            )
            if !actOut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                shellOutputs.append("act: \(actOut.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            if let pong = waitForPing(serial: serial, listenPort: listenPort, attempts: 8, delayMs: 140, pingTimeoutSeconds: 0.6) {
                recordSuccess(for: serial)
                let okMsg = "Scrcpy Link Companion v\(pong.protocolVersion) active (\(pong.brand) API \(pong.sdkInt))"
                setStatusNote(okMsg)
                return StartResult(pong: pong, userMessage: okMsg, technicalDetail: "")
            }

            // 3D. Optional read-only diagnostics when triggered explicitly by user tapping Start
            var hasResidue = false
            if collectExtendedDiagnostics {
                let svcDump = runShell(
                    serial: serial,
                    listenPort: listenPort,
                    command: "dumpsys activity services \(AndroidCompanionProtocol.unifiedPackageName) 2>/dev/null | grep -iE 'CompanionService|isForeground|app=ProcessRecord' | head -n 3",
                    timeoutSeconds: 2.5
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                if !svcDump.isEmpty {
                    shellOutputs.append("svcDump: \(svcDump)")
                }
                let unixSock = runShell(
                    serial: serial,
                    listenPort: listenPort,
                    command: "grep -m1 scrcpy_companion /proc/net/unix 2>/dev/null",
                    timeoutSeconds: 2.0
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                if !unixSock.isEmpty {
                    shellOutputs.append("unix: listening")
                }
                for residuePkg in AndroidCompanionProtocol.legacyResiduePackageNames {
                    if queryInstalledVersionCode(packageName: residuePkg, serial: serial, listenPort: listenPort) > 0 {
                        hasResidue = true
                        break
                    }
                }
            }

            let summary = AndroidCompanionProtocol.summarizeLaunchFailure(
                shellOutputs: shellOutputs,
                hasLegacyResidue: hasResidue
            )
            recordFailure(for: serial, error: summary.userMessage)
            return StartResult(
                pong: nil,
                userMessage: summary.userMessage,
                technicalDetail: summary.technicalDetail
            )
        }
    }

    public func ping(serial: String, listenPort: Int, timeoutSeconds: Double = 0.8) -> AndroidCompanionProtocol.PongInfo? {
        guard let sock = openCompanionSocket(serial: serial, listenPort: listenPort, timeoutSeconds: timeoutSeconds) else {
            return nil
        }
        defer { sock.close() }
        do {
            try sock.writeAll(Data("PING\n".utf8))
            var collected = Data()
            while let chunk = sock.readChunk(maxBytes: 512) {
                collected.append(chunk)
                if collected.contains(0x0A) || collected.count > 256 { break }
            }
            let text = String(decoding: collected, as: UTF8.self)
            return AndroidCompanionProtocol.parsePongLine(text)
        } catch {
            return nil
        }
    }

    /// Fetches all users, cloned apps, real custom clone labels, and icon packs from the
    /// active Android Companion service over `localabstract:scrcpy_companion`.
    public func fetchAppsAndProfiles(
        serial: String,
        listenPort: Int,
        extraClones: [String] = []
    ) -> AndroidAppHelperListResult? {
        guard ensureCompanionReady(serial: serial, listenPort: listenPort) != nil else {
            return nil
        }
        guard let sock = openCompanionSocket(serial: serial, listenPort: listenPort, timeoutSeconds: 12.0) else {
            setStatusNote("Companion socket unavailable")
            return nil
        }
        defer { sock.close() }

        do {
            let req = AndroidCompanionProtocol.buildListRequest(extraClones: extraClones)
            try sock.writeAll(Data(req.utf8))

            var collected = Data()
            while let chunk = sock.readChunk(maxBytes: 16_384) {
                collected.append(chunk)
                if collected.count > 4 * 1024 * 1024 { break }
            }
            let output = String(decoding: collected, as: UTF8.self)
            if let parsed = AndroidAppHelperProtocolParser.parseListOutput(output) {
                return parsed
            }
            setStatusNote("Companion LIST parse failed")
            return nil
        } catch {
            setStatusNote("Companion LIST error: \(error.localizedDescription)")
            return nil
        }
    }

    /// Streams authentic home-screen / icon-pack / badged icons rendered inside the
    /// Android Companion Application context over `localabstract:scrcpy_companion`.
    @discardableResult
    public func streamRenderedIcons(
        serial: String,
        listenPort: Int,
        mode: String,
        iconSize: Int = 112,
        includeSystemApps: Bool = false,
        extraClones: [String] = [],
        onBegin: ((String, String) -> Void)? = nil,
        onIcon: (AndroidAppHelperIconEvent) -> Void
    ) -> Int {
        guard ensureCompanionReady(serial: serial, listenPort: listenPort) != nil else {
            return 0
        }
        guard let sock = openCompanionSocket(serial: serial, listenPort: listenPort, timeoutSeconds: 60.0) else {
            return 0
        }
        defer { sock.close() }

        var count = 0
        do {
            let req = AndroidCompanionProtocol.buildIconsRequest(
                mode: mode,
                iconSize: iconSize,
                includeSystemApps: includeSystemApps,
                extraClones: extraClones
            )
            try sock.writeAll(Data(req.utf8))

            var remainder = ""
            while let chunk = sock.readChunk(maxBytes: 32_768) {
                let text = String(decoding: chunk, as: UTF8.self)
                let combined = remainder + text
                let lines = combined.components(separatedBy: "\n")
                remainder = lines.last ?? ""

                for line in lines.dropLast() {
                    let clean = line.trimmingCharacters(in: .newlines)
                    if clean.hasPrefix("HELPER_ICONS_BEGIN\t") {
                        if let begin = AndroidAppHelperProtocolParser.parseIconsBeginLine(clean) {
                            onBegin?(begin.packPackage, begin.packLabel)
                        }
                    } else if clean.hasPrefix("ICON\t") {
                        if let event = AndroidAppHelperProtocolParser.parseIconLine(clean) {
                            count += 1
                            onIcon(event)
                        }
                    } else if clean == "HELPER_ICONS_END" {
                        return count
                    }
                }
            }
            if !remainder.isEmpty && remainder.hasPrefix("ICON\t"),
               let event = AndroidAppHelperProtocolParser.parseIconLine(remainder) {
                count += 1
                onIcon(event)
            }
        } catch {
            return count
        }
        return count
    }

    // MARK: - Controlled Remote Camera CMD Operations (`v1.2.1`+)

    /// Sends a single JSON `CMD` line over `localabstract:scrcpy_companion` and reads the single-line JSON reply.
    private func sendRemoteCameraCommand(
        op: String,
        serial: String,
        listenPort: Int,
        timeoutSeconds: Double
    ) -> AndroidCompanionProtocol.RemoteCameraCommandResponse? {
        guard let sock = openCompanionSocket(serial: serial, listenPort: listenPort, timeoutSeconds: timeoutSeconds) else {
            return nil
        }
        defer { sock.close() }
        do {
            let cmdLine = AndroidCompanionProtocol.buildRemoteCamCommandLine(op: op)
            try sock.writeAll(Data(cmdLine.utf8))
            var collected = Data()
            while let chunk = sock.readChunk(maxBytes: 2048) {
                collected.append(chunk)
                if collected.contains(0x0A) || collected.count > 8192 { break }
            }
            let text = String(decoding: collected, as: UTF8.self)
            let firstLine = text.components(separatedBy: .newlines).first ?? text
            return AndroidCompanionProtocol.parseRemoteCamCommandResponse(firstLine)
        } catch {
            return nil
        }
    }

    /// Pure in-memory read-only status query (`CMD {"op":"remote_cam_status"}\n`). Never invokes `su` on Android.
    public func queryRemoteCameraStatus(
        serial: String,
        listenPort: Int,
        timeoutSeconds: Double = 2.0
    ) -> AndroidCompanionProtocol.RemoteCameraCommandResponse? {
        sendRemoteCameraCommand(
            op: AndroidCompanionProtocol.remoteCamStatusOp,
            serial: serial,
            listenPort: listenPort,
            timeoutSeconds: timeoutSeconds
        )
    }

    /// Starts TCP 19527 Remote Camera & Haptics service via `CompanionService` (`CMD {"op":"start_remote_cam"}\n`).
    /// If CompanionService is not yet running, automatically starts it first.
    public func startRemoteCamera(serial: String, listenPort: Int) -> RemoteCameraActionResult {
        guard isTransportOnline(serial: serial, listenPort: listenPort) else {
            return RemoteCameraActionResult(
                succeeded: false,
                response: nil,
                userMessage: NSLocalizedString("ADB device is offline or unreachable. Reconnect ADB and try again.", comment: "Companion ADB offline error"),
                technicalDetail: "transport offline: \(serial)"
            )
        }

        let installedVersion = queryInstalledVersionCode(
            packageName: AndroidCompanionProtocol.unifiedPackageName,
            serial: serial,
            listenPort: listenPort
        )
        guard installedVersion >= AndroidCompanionProtocol.remoteCamControlMinVersionCode else {
            let msg = installedVersion > 0
                ? NSLocalizedString(
                    "Remote Camera start/stop requires Scrcpy Link Companion v1.2.1+ on Android. Please upgrade the Android companion APK.",
                    comment: "Remote camera requires v1.2.1 upgrade"
                )
                : NSLocalizedString(
                    "Install Scrcpy Link Companion v1.2.1+ (scrcpy-link-companion-release.apk) on your Android device to enable Companion & Remote Camera.",
                    comment: "Install unified companion guidance"
                )
            return RemoteCameraActionResult(
                succeeded: false,
                response: nil,
                userMessage: msg,
                technicalDetail: "com.fengkaobanli.scrcpylink versionCode=\(installedVersion)"
            )
        }

        if ping(serial: serial, listenPort: listenPort, timeoutSeconds: 0.8) == nil {
            let startComp = startCompanionWithDiagnostics(
                serial: serial,
                listenPort: listenPort,
                bypassCooldown: true,
                collectExtendedDiagnostics: true
            )
            guard startComp.succeeded else {
                return RemoteCameraActionResult(
                    succeeded: false,
                    response: nil,
                    userMessage: startComp.userMessage,
                    technicalDetail: startComp.technicalDetail
                )
            }
        }

        guard let initialResp = sendRemoteCameraCommand(
            op: AndroidCompanionProtocol.remoteCamStartOp,
            serial: serial,
            listenPort: listenPort,
            timeoutSeconds: 10.0
        ) else {
            return RemoteCameraActionResult(
                succeeded: false,
                response: nil,
                userMessage: NSLocalizedString(
                    "No response from Companion service when starting Remote Camera. Check the ADB connection and try again.",
                    comment: "Remote camera start no response"
                ),
                technicalDetail: "start_remote_cam returned nil"
            )
        }

        var finalResp = initialResp
        if initialResp.ok && initialResp.starting && !initialResp.running {
            for _ in 0..<6 {
                usleep(300_000)
                if let polled = queryRemoteCameraStatus(serial: serial, listenPort: listenPort, timeoutSeconds: 1.5) {
                    finalResp = polled
                    if polled.running || !polled.errorCode.isEmpty {
                        break
                    }
                }
            }
        }

        if finalResp.ok && (finalResp.running || finalResp.starting) {
            let engineLabel = Self.localizedEngineLabel(finalResp.engine)
            let msg = finalResp.running
                ? String(
                    format: NSLocalizedString("Remote Camera & Haptics started on TCP %d (%@).", comment: "Remote camera start success"),
                    finalResp.port,
                    engineLabel
                )
                : String(
                    format: NSLocalizedString("Remote Camera & Haptics is starting on TCP %d (%@)...", comment: "Remote camera starting state"),
                    finalResp.port,
                    engineLabel
                )
            let detail = finalResp.launchedVia.isEmpty ? "" : "via=\(finalResp.launchedVia), engine=\(finalResp.engine)"
            return RemoteCameraActionResult(
                succeeded: true,
                response: finalResp,
                userMessage: msg,
                technicalDetail: detail
            )
        }

        let errMsg = AndroidCompanionProtocol.localizedRemoteCamErrorMessage(
            errorCode: finalResp.errorCode,
            fallbackError: finalResp.error
        )
        let detailParts = [
            finalResp.errorCode.isEmpty ? nil : "code=\(finalResp.errorCode)",
            finalResp.launchedVia.isEmpty ? nil : "via=\(finalResp.launchedVia)",
            finalResp.error.isEmpty ? nil : finalResp.error
        ].compactMap { $0 }
        return RemoteCameraActionResult(
            succeeded: false,
            response: finalResp,
            userMessage: errMsg,
            technicalDetail: detailParts.joined(separator: " | ")
        )
    }

    /// Stops TCP 19527 Remote Camera & Haptics service via `CompanionService` (`CMD {"op":"stop_remote_cam"}\n`).
    public func stopRemoteCamera(serial: String, listenPort: Int) -> RemoteCameraActionResult {
        guard isTransportOnline(serial: serial, listenPort: listenPort) else {
            return RemoteCameraActionResult(
                succeeded: false,
                response: nil,
                userMessage: NSLocalizedString("ADB device is offline or unreachable. Reconnect ADB and try again.", comment: "Companion ADB offline error"),
                technicalDetail: "transport offline: \(serial)"
            )
        }

        if ping(serial: serial, listenPort: listenPort, timeoutSeconds: 0.8) == nil {
            let startComp = startCompanionWithDiagnostics(
                serial: serial,
                listenPort: listenPort,
                bypassCooldown: true,
                collectExtendedDiagnostics: false
            )
            guard startComp.succeeded else {
                return RemoteCameraActionResult(
                    succeeded: false,
                    response: nil,
                    userMessage: startComp.userMessage,
                    technicalDetail: startComp.technicalDetail
                )
            }
        }

        guard let resp = sendRemoteCameraCommand(
            op: AndroidCompanionProtocol.remoteCamStopOp,
            serial: serial,
            listenPort: listenPort,
            timeoutSeconds: 8.0
        ) else {
            return RemoteCameraActionResult(
                succeeded: false,
                response: nil,
                userMessage: NSLocalizedString(
                    "No response from Companion service when stopping Remote Camera. Check the ADB connection and try again.",
                    comment: "Remote camera stop no response"
                ),
                technicalDetail: "stop_remote_cam returned nil"
            )
        }

        if resp.ok {
            return RemoteCameraActionResult(
                succeeded: true,
                response: resp,
                userMessage: NSLocalizedString("Remote Camera & Haptics service stopped.", comment: "Remote camera stop success"),
                technicalDetail: ""
            )
        }

        let errMsg = AndroidCompanionProtocol.localizedRemoteCamErrorMessage(
            errorCode: resp.errorCode,
            fallbackError: resp.error
        )
        let detail = [resp.errorCode, resp.error].filter { !$0.isEmpty }.joined(separator: " | ")
        return RemoteCameraActionResult(
            succeeded: false,
            response: resp,
            userMessage: errMsg,
            technicalDetail: detail
        )
    }

    public static func localizedEngineLabel(_ engine: String) -> String {
        switch engine.lowercased() {
        case "system_recam":
            return "System ReCam"
        case "lsposed":
            return "LSPosed"
        default:
            return "SCAM / SCMC"
        }
    }

    // MARK: - Unified Ecosystem Status Inspection & Permissions

    public func queryInstalledVersionCode(
        packageName: String = AndroidCompanionProtocol.unifiedPackageName,
        serial: String,
        listenPort: Int
    ) -> Int {
        let out = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "dumpsys package \(packageName) 2>/dev/null | grep -m1 'versionCode='",
            timeoutSeconds: 4.0
        )
        return AndroidCompanionProtocol.parsePackageVersionInfo(fromDumpsysOutput: out)?.versionCode ?? 0
    }

    /// Resolves the best reachable ADB endpoint for a (possibly multi-IP) session via
    /// `DeviceEndpointResolver`, ensures ADB is connected, and returns the unified status report.
    func inspectEcosystemStatus(for session: ScrcpySessionModel) async -> (report: AndroidEcosystemStatusReport?, errorNote: String?) {
        let resolved = await DeviceEndpointResolver.shared.resolveBestADBTarget(for: session)
        let serial = resolved?.serial ?? DeviceEndpointAddress.formatSerial(host: session.hostReal, port: session.port)
        let host = resolved?.endpoint.host ?? DeviceEndpointAddress.normalizeHost(session.hostReal)

        let liveTelemetryPerms: CompanionPermissionsState? = await MainActor.run {
            let client = AndroidCompanionHubRegistry.shared.client(forSerial: serial)
            return client.isConnected ? client.permissions : nil
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let adb = ADBClient.shared()
                guard adb.ensureADBLaunched(), adb.listenPort > 0 else {
                    continuation.resume(returning: (nil, NSLocalizedString("Local ADB service failed to start.", comment: "ADB start error")))
                    return
                }
                let listenPort = Int(adb.listenPort)
                if resolved == nil {
                    var rc: Int32 = -1
                    _ = adb.executeADBCommand(["connect", serial], returnCode: &rc)
                }
                let report = self.inspectEcosystemStatus(
                    serial: serial,
                    host: host,
                    listenPort: listenPort,
                    telemetryPermissions: liveTelemetryPerms
                )
                continuation.resume(returning: (report, nil))
            }
        }
    }

    /// Lightweight read-only inspection strictly for `com.fengkaobanli.scrcpylink` plus optional
    /// legacy residue detection (`com.fengkaobanli.scrcpycam`, `com.scrcpy.remote.companion`),
    /// Companion v3 liveness, NotificationListener, `POST_NOTIFICATIONS`, battery optimization whitelist,
    /// in-memory `remote_cam_status` (zero `su`), and TCP 19527 reachability.
    public func inspectEcosystemStatus(
        serial: String,
        host: String,
        listenPort: Int,
        telemetryPermissions: CompanionPermissionsState? = nil
    ) -> AndroidEcosystemStatusReport {
        let unifiedDump = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "dumpsys package \(AndroidCompanionProtocol.unifiedPackageName) 2>/dev/null | grep -E 'versionCode=|versionName=|POST_NOTIFICATIONS' | head -n 12",
            timeoutSeconds: 4.0
        )
        let legacyCamDump = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "dumpsys package \(AndroidCompanionProtocol.legacyCamPackageName) 2>/dev/null | grep -E 'versionCode=|versionName=' | head -n 4",
            timeoutSeconds: 3.0
        )
        let legacyDump = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "dumpsys package \(AndroidCompanionProtocol.legacyPackageName) 2>/dev/null | grep -E 'versionCode=|versionName=' | head -n 4",
            timeoutSeconds: 3.0
        )
        let listenersOut = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "settings get secure enabled_notification_listeners 2>/dev/null",
            timeoutSeconds: 3.0
        )
        let whitelistOut = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "dumpsys deviceidle whitelist 2>/dev/null | grep '\(AndroidCompanionProtocol.unifiedPackageName)'",
            timeoutSeconds: 3.0
        )

        let pong = ping(serial: serial, listenPort: listenPort)
        var deviceSdkInt = pong?.sdkInt ?? 0
        if deviceSdkInt <= 0 {
            let sdkRaw = runShell(
                serial: serial,
                listenPort: listenPort,
                command: "getprop ro.build.version.sdk 2>/dev/null",
                timeoutSeconds: 2.0
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            deviceSdkInt = Int(sdkRaw) ?? 0
        }

        // Pure in-memory read-only remote camera status (never invokes `su`) when Companion is running.
        let remoteCamStatus: AndroidCompanionProtocol.RemoteCameraCommandResponse? = {
            guard pong != nil else { return nil }
            let resp = queryRemoteCameraStatus(serial: serial, listenPort: listenPort, timeoutSeconds: 1.5)
            // Older v1.2.0 responds with ok=false / Unknown action; ignore invalid responses cleanly.
            if let resp, resp.ok {
                return resp
            }
            return nil
        }()

        let effectivePort = remoteCamStatus?.port ?? telemetryPermissions?.remoteCamPort ?? AndroidCompanionProtocol.camDefaultPort
        let camPortOpen = Self.probeTCPPortOpen(host: host, port: effectivePort, timeoutSeconds: 1.0)

        return AndroidEcosystemStatusReport.build(
            serial: serial,
            unifiedDumpsysOutput: unifiedDump,
            legacyCamDumpsysOutput: legacyCamDump,
            legacyDumpsysOutput: legacyDump,
            enabledListenersOutput: listenersOut,
            deviceIdleWhitelistOutput: whitelistOut,
            deviceSdkInt: deviceSdkInt,
            pong: pong,
            telemetryPermissions: telemetryPermissions,
            remoteCamCommandStatus: remoteCamStatus,
            camPort: effectivePort,
            camPortReachable: camPortOpen
        )
    }

    /// Grants notification-listener access via ADB strictly for `com.fengkaobanli.scrcpylink`.
    public func grantNotificationListenerPermission(
        serial: String,
        listenPort: Int
    ) -> Bool {
        let cmd = AndroidCompanionProtocol.buildAllowNotificationListenerShellCommand()
        let out = runShell(
            serial: serial,
            listenPort: listenPort,
            command: cmd,
            timeoutSeconds: 4.0
        )
        let lower = out.lowercased()
        let cmdFailed = lower.contains("error")
            || lower.contains("exception")
            || lower.contains("denied")
            || lower.contains("not allowed")
            || lower.contains("unknown command")

        if !cmdFailed {
            return true
        }

        // Fallback: append component to `settings secure enabled_notification_listeners` without clobbering existing entries.
        let component = AndroidCompanionProtocol.unifiedNotificationListenerComponent
        let existing = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "settings get secure enabled_notification_listeners 2>/dev/null",
            timeoutSeconds: 3.0
        )
        let merged = AndroidCompanionProtocol.buildMergedEnabledListenersValue(existingOutput: existing, adding: component)
        let putOut = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "settings put secure enabled_notification_listeners '\(merged)' 2>&1",
            timeoutSeconds: 3.0
        )
        let putLower = putOut.lowercased()
        return !putLower.contains("error") && !putLower.contains("exception") && !putLower.contains("denied")
    }

    /// Grants Android 13+ `POST_NOTIFICATIONS` permission via `pm grant` strictly for `com.fengkaobanli.scrcpylink`.
    public func grantPostNotificationsPermission(
        serial: String,
        listenPort: Int
    ) -> RemoteActionResult {
        guard isTransportOnline(serial: serial, listenPort: listenPort) else {
            return RemoteActionResult(
                succeeded: false,
                userMessage: NSLocalizedString("ADB device is offline or unreachable. Reconnect ADB and try again.", comment: "Companion ADB offline error"),
                technicalDetail: "transport offline: \(serial)"
            )
        }

        let grantOut = runShell(
            serial: serial,
            listenPort: listenPort,
            command: AndroidCompanionProtocol.buildGrantPostNotificationsShellCommand(),
            timeoutSeconds: 4.0
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        let verifyDump = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "dumpsys package \(AndroidCompanionProtocol.unifiedPackageName) 2>/dev/null | grep -E 'POST_NOTIFICATIONS' | head -n 4",
            timeoutSeconds: 3.0
        )
        let sdkRaw = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "getprop ro.build.version.sdk 2>/dev/null",
            timeoutSeconds: 2.0
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let sdkInt = Int(sdkRaw) ?? 0

        let verified = AndroidCompanionProtocol.parsePostNotificationsGranted(
            fromDumpsysPackageOutput: verifyDump,
            sdkInt: sdkInt
        )
        if verified || (!AndroidCompanionProtocol.shellOutputIndicatesPermissionGrantError(grantOut) && grantOut.isEmpty) {
            return RemoteActionResult(
                succeeded: true,
                userMessage: NSLocalizedString("Notification permission granted.", comment: "POST_NOTIFICATIONS grant success"),
                technicalDetail: ""
            )
        }

        let lower = grantOut.lowercased()
        let userMsg: String
        if lower.contains("securityexception") || lower.contains("permission denial") || lower.contains("neither user") || lower.contains("not allowed") {
            userMsg = NSLocalizedString(
                "Android ROM blocked ADB pm grant (for HyperOS/MIUI, enable \"USB debugging (Security settings)\" or grant Notifications directly on your phone).",
                comment: "POST_NOTIFICATIONS grant blocked by OEM ROM"
            )
        } else {
            userMsg = NSLocalizedString(
                "Failed to grant Notification permission via ADB. Please allow notifications for Scrcpy Link Companion in Android Settings.",
                comment: "POST_NOTIFICATIONS grant failed"
            )
        }
        return RemoteActionResult(
            succeeded: false,
            userMessage: userMsg,
            technicalDetail: String(grantOut.prefix(220))
        )
    }

    /// Adds `com.fengkaobanli.scrcpylink` to Doze battery optimization whitelist and grants `RUN_ANY_IN_BACKGROUND`.
    public func grantBatteryOptimizationWhitelist(
        serial: String,
        listenPort: Int
    ) -> RemoteActionResult {
        guard isTransportOnline(serial: serial, listenPort: listenPort) else {
            return RemoteActionResult(
                succeeded: false,
                userMessage: NSLocalizedString("ADB device is offline or unreachable. Reconnect ADB and try again.", comment: "Companion ADB offline error"),
                technicalDetail: "transport offline: \(serial)"
            )
        }

        let whitelistCmdOut = runShell(
            serial: serial,
            listenPort: listenPort,
            command: AndroidCompanionProtocol.buildAddBatteryWhitelistShellCommand(),
            timeoutSeconds: 4.0
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        let appOpsOut = runShell(
            serial: serial,
            listenPort: listenPort,
            command: AndroidCompanionProtocol.buildAllowRunAnyInBackgroundShellCommand(),
            timeoutSeconds: 4.0
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        let verifyOut = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "dumpsys deviceidle whitelist 2>/dev/null | grep '\(AndroidCompanionProtocol.unifiedPackageName)'",
            timeoutSeconds: 3.0
        )
        let verified = AndroidCompanionProtocol.parseBatteryWhitelistGranted(fromDeviceIdleWhitelistOutput: verifyOut)

        let combinedDetail = [
            whitelistCmdOut.isEmpty ? nil : "whitelist: \(whitelistCmdOut)",
            appOpsOut.isEmpty ? nil : "appops: \(appOpsOut)"
        ].compactMap { $0 }.joined(separator: " | ")

        if verified {
            return RemoteActionResult(
                succeeded: true,
                userMessage: NSLocalizedString("Battery optimization whitelist and background keep-alive granted.", comment: "Battery whitelist grant success"),
                technicalDetail: ""
            )
        }

        let failedErr = AndroidCompanionProtocol.shellOutputIndicatesPermissionGrantError(whitelistCmdOut)
            || AndroidCompanionProtocol.shellOutputIndicatesPermissionGrantError(appOpsOut)
        if !failedErr && whitelistCmdOut.lowercased().contains("added") {
            return RemoteActionResult(
                succeeded: true,
                userMessage: NSLocalizedString("Battery optimization whitelist and background keep-alive granted.", comment: "Battery whitelist grant success"),
                technicalDetail: ""
            )
        }

        return RemoteActionResult(
            succeeded: false,
            userMessage: NSLocalizedString(
                "Could not verify battery optimization exemption via ADB. Please set Scrcpy Link Companion to Unrestricted battery on Android.",
                comment: "Battery whitelist grant failed"
            ),
            technicalDetail: String(combinedDetail.prefix(220))
        )
    }

    /// Manually stops and uninstalls one or more legacy companion packages (`com.fengkaobanli.scrcpycam`
    /// and/or `com.scrcpy.remote.companion`) to prevent `scrcpy_companion` socket or TCP 19527 port conflicts.
    /// Must ONLY be called after explicit user confirmation.
    public func uninstallLegacyPackages(
        _ packageNames: [String],
        serial: String,
        listenPort: Int
    ) -> LegacyCleanupResult {
        let allowed = Set(AndroidCompanionProtocol.legacyResiduePackageNames)
        let targets = packageNames.filter { allowed.contains($0) }
        guard !targets.isEmpty else {
            return LegacyCleanupResult(removedPackages: [], failedPackages: [], output: "")
        }

        var removed: [String] = []
        var failed: [String] = []
        var outputs: [String] = []

        for pkg in targets {
            _ = runShell(
                serial: serial,
                listenPort: listenPort,
                command: AndroidCompanionProtocol.buildStopPackageCommand(pkg),
                timeoutSeconds: 4.0
            )
            let out = runShell(
                serial: serial,
                listenPort: listenPort,
                command: AndroidCompanionProtocol.buildUninstallPackageCommand(pkg),
                timeoutSeconds: 10.0
            ).trimmingCharacters(in: .whitespacesAndNewlines)

            if out.contains("Success") {
                removed.append(pkg)
            } else {
                failed.append(pkg)
            }
            if !out.isEmpty {
                outputs.append("\(pkg): \(out)")
            }
        }

        return LegacyCleanupResult(
            removedPackages: removed,
            failedPackages: failed,
            output: outputs.joined(separator: " | ")
        )
    }

    public static func probeTCPPortOpen(host: String, port: Int, timeoutSeconds: Double = 1.0) -> Bool {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty, port > 0, port <= 65535 else { return false }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(cleanHost, String(port), &hints, &res) == 0, let addrInfo = res else {
            return false
        }
        defer { freeaddrinfo(res) }
        let fd = Darwin.socket(addrInfo.pointee.ai_family, addrInfo.pointee.ai_socktype, addrInfo.pointee.ai_protocol)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        let rc = Darwin.connect(fd, addrInfo.pointee.ai_addr, addrInfo.pointee.ai_addrlen)
        if rc == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let timeoutMs = Int32(max(100, min(10_000, Int(timeoutSeconds * 1000.0))))
        let pollRC = Darwin.poll(&pfd, 1, timeoutMs)
        guard pollRC > 0 else { return false }
        var soErr: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0 && soErr == 0
    }

    // MARK: - Private Helpers

    private func openCompanionSocket(serial: String, listenPort: Int, timeoutSeconds: Double) -> ADBPOSIXSocket? {
        guard let sock = try? ADBPOSIXSocket.connectLocalADB(port: listenPort, timeoutSeconds: timeoutSeconds) else {
            return nil
        }
        do {
            try sock.switchTransport(serial: serial)
            try sock.sendADBRequest("localabstract:\(AndroidCompanionProtocol.socketName)")
            return sock
        } catch {
            sock.close()
            return nil
        }
    }

    private func waitForPing(
        serial: String,
        listenPort: Int,
        attempts: Int,
        delayMs: UInt32,
        pingTimeoutSeconds: Double = 0.6
    ) -> AndroidCompanionProtocol.PongInfo? {
        for _ in 0..<attempts {
            if let pong = ping(serial: serial, listenPort: listenPort, timeoutSeconds: pingTimeoutSeconds) {
                return pong
            }
            usleep(delayMs * 1000)
        }
        return nil
    }

    private func runShell(serial: String, listenPort: Int, command: String, timeoutSeconds: Double) -> String {
        guard let sock = try? ADBPOSIXSocket.connectLocalADB(port: listenPort, timeoutSeconds: timeoutSeconds) else {
            return ""
        }
        defer { sock.close() }
        do {
            try sock.switchTransport(serial: serial)
            try sock.sendADBRequest("shell:\(command)")
            var out = Data()
            while let chunk = sock.readChunk(maxBytes: 4096) {
                out.append(chunk)
                if out.count > 65_536 { break }
            }
            return String(decoding: out, as: UTF8.self)
        } catch {
            return ""
        }
    }
}
