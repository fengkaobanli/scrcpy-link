//
//  AndroidCompanionBridge.swift
//  Scrcpy Remote
//
//  Manages unified Android companion & remote-camera ecosystem inspection, launch,
//  notification-listener authorization, and lock-free `localabstract:scrcpy_companion`
//  communication.
//
//  Unified Android contract (`Scrcpy Link Companion`, `com.fengkaobanli.scrcpylink` v1.2.0+ / versionCode >= 3):
//  - CompanionService:              com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService
//  - CompanionNotificationListener: com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener
//  - CompanionLaunchActivity:       com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionLaunchActivity
//  - Companion socket:              localabstract:scrcpy_companion (PROTOCOL_VERSION = 3)
//  - Remote camera & haptics:       TCP 19527 (SCAM / SCMC)
//
//  3-generation backward compatibility:
//  1. Primary:    `com.fengkaobanli.scrcpylink` (v1.2.0+ / versionCode >= 3, Scrcpy Link Companion)
//  2. Legacy Cam: `com.fengkaobanli.scrcpycam` (v1.1.0+ / versionCode >= 2, legacy unified Scrcpy Cam)
//  3. Legacy App: `com.scrcpy.remote.companion` (deprecated standalone Companion APK)
//  When the primary package is installed alongside one or both legacy packages, the UI highlights
//  the potential `scrcpy_companion` / TCP 19527 conflict and offers confirmed one-tap cleanup.
//

import Foundation
import UIKit

public enum AndroidCompanionProtocol {
    // MARK: - Generation 1 (Primary): Scrcpy Link Companion (`com.fengkaobanli.scrcpylink` v1.2.0+)
    public static let unifiedPackageName = "com.fengkaobanli.scrcpylink"
    public static let camPackageName = unifiedPackageName
    public static let unifiedExpectedVersionCode = 3
    public static let unifiedExpectedVersionName = "1.2.0"
    public static let unifiedServiceComponent = "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService"
    public static let unifiedStartAction = "com.fengkaobanli.scrcpylink.action.COMPANION_START"
    public static let unifiedStopAction = "com.fengkaobanli.scrcpylink.action.COMPANION_STOP"
    public static let unifiedNotificationListenerComponent = "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener"
    public static let unifiedLaunchActivityComponent = "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionLaunchActivity"

    // MARK: - Generation 2 (Compat Fallback): Legacy Unified Scrcpy Cam (`com.fengkaobanli.scrcpycam` v1.1.0+)
    public static let legacyCamPackageName = "com.fengkaobanli.scrcpycam"
    public static let legacyCamExpectedVersionCode = 2
    public static let legacyCamExpectedVersionName = "1.1.0"
    public static let legacyCamServiceComponent = "com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionService"
    public static let legacyCamStartAction = "com.fengkaobanli.scrcpycam.action.COMPANION_START"
    public static let legacyCamNotificationListenerComponent = "com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionNotificationListener"
    public static let legacyCamLaunchActivityComponent = "com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionLaunchActivity"

    // MARK: - Generation 3 (Compat Fallback): Deprecated Standalone Companion (`com.scrcpy.remote.companion`)
    public static let legacyPackageName = "com.scrcpy.remote.companion"
    public static let legacyExpectedVersionCode = 3
    public static let legacyExpectedVersionName = "1.2.0"
    public static let legacyServiceComponent = "com.scrcpy.remote.companion/.CompanionService"
    public static let legacyNotificationListenerComponent = "com.scrcpy.remote.companion/.CompanionNotificationListener"
    public static let legacyLaunchActivityComponent = "com.scrcpy.remote.companion/.CompanionLaunchActivity"

    // MARK: - Primary Aliases & Shared Wire Protocol
    public static let packageName = unifiedPackageName
    public static let serviceComponent = unifiedServiceComponent
    public static let notificationListenerComponent = unifiedNotificationListenerComponent
    public static let trampolineActivity = unifiedLaunchActivityComponent
    public static let expectedVersionCode = unifiedExpectedVersionCode
    public static let expectedVersionName = unifiedExpectedVersionName

    public static let socketName = "scrcpy_companion"
    public static let expectedProtocolVersion = 3
    public static let camDefaultPort: Int = 19527
    public static let bundledResourceName = "scrcpy-companion-apk"
    public static let remoteTmpApkPath = "/data/local/tmp/scrcpy-companion.apk"

    public enum CompanionLaunchTarget: Equatable {
        /// Primary `com.fengkaobanli.scrcpylink` (v1.2.0+, versionCode >= 3)
        case unified
        /// Legacy unified `com.fengkaobanli.scrcpycam` (v1.1.0+, versionCode >= 2)
        case legacyCam
        /// Deprecated standalone `com.scrcpy.remote.companion`
        case legacy
        case none
    }

    /// Selects the active companion host package on the Android device in strict 3-generation priority:
    /// 1. `com.fengkaobanli.scrcpylink` (versionCode >= 3)
    /// 2. `com.fengkaobanli.scrcpycam` (versionCode >= 2)
    /// 3. `com.scrcpy.remote.companion` (versionCode > 0)
    public static func resolvePreferredTarget(
        unifiedVersionCode: Int,
        legacyCamVersionCode: Int = 0,
        legacyVersionCode: Int
    ) -> CompanionLaunchTarget {
        if unifiedVersionCode >= unifiedExpectedVersionCode {
            return .unified
        }
        if legacyCamVersionCode >= legacyCamExpectedVersionCode {
            return .legacyCam
        }
        if legacyVersionCode > 0 {
            return .legacy
        }
        return .none
    }

    public static func packageName(for target: CompanionLaunchTarget) -> String {
        switch target {
        case .unified, .none:
            return unifiedPackageName
        case .legacyCam:
            return legacyCamPackageName
        case .legacy:
            return legacyPackageName
        }
    }

    public static func serviceComponent(for target: CompanionLaunchTarget) -> String {
        switch target {
        case .unified, .none:
            return unifiedServiceComponent
        case .legacyCam:
            return legacyCamServiceComponent
        case .legacy:
            return legacyServiceComponent
        }
    }

    public static func launchActivityComponent(for target: CompanionLaunchTarget) -> String {
        switch target {
        case .unified, .none:
            return unifiedLaunchActivityComponent
        case .legacyCam:
            return legacyCamLaunchActivityComponent
        case .legacy:
            return legacyLaunchActivityComponent
        }
    }

    public static func notificationListenerComponent(for target: CompanionLaunchTarget) -> String {
        switch target {
        case .unified, .none:
            return unifiedNotificationListenerComponent
        case .legacyCam:
            return legacyCamNotificationListenerComponent
        case .legacy:
            return legacyNotificationListenerComponent
        }
    }

    public static func buildStartForegroundServiceShellCommand(for target: CompanionLaunchTarget) -> String {
        let component = serviceComponent(for: target)
        switch target {
        case .unified, .none:
            return "am start-foreground-service --user 0 -a \(unifiedStartAction) -n \(component) 2>&1"
        case .legacyCam:
            return "am start-foreground-service --user 0 -a \(legacyCamStartAction) -n \(component) 2>&1"
        case .legacy:
            return "am start-foreground-service --user 0 -n \(component) 2>&1"
        }
    }

    public static func buildStartBackgroundServiceShellCommand(for target: CompanionLaunchTarget) -> String {
        let component = serviceComponent(for: target)
        switch target {
        case .unified, .none:
            return "am startservice --user 0 -a \(unifiedStartAction) -n \(component) 2>&1"
        case .legacyCam:
            return "am startservice --user 0 -a \(legacyCamStartAction) -n \(component) 2>&1"
        case .legacy:
            return "am startservice --user 0 -n \(component) 2>&1"
        }
    }

    public static func buildStartServiceShellCommand(for target: CompanionLaunchTarget) -> String {
        let component = serviceComponent(for: target)
        return "am start-foreground-service -n \(component) 2>&1 || am startservice -n \(component) 2>&1"
    }

    public static func buildLaunchTrampolineShellCommand(for target: CompanionLaunchTarget) -> String {
        let component = launchActivityComponent(for: target)
        return "am start --user 0 -f 0x10000000 -n \(component) 2>&1"
    }

    public static func buildAllowNotificationListenerShellCommand(for target: CompanionLaunchTarget) -> String {
        let component = notificationListenerComponent(for: target)
        return "cmd notification allow_listener \(component) 2>&1"
    }

    public static func buildUninstallPackageCommand(_ packageName: String) -> String {
        "pm uninstall \(packageName) 2>&1"
    }

    public static func buildStopPackageCommand(_ packageName: String) -> String {
        "am force-stop \(packageName) 2>&1"
    }

    public static func buildUninstallLegacyCompanionCommand() -> String {
        buildUninstallPackageCommand(legacyPackageName)
    }

    public static func buildStopLegacyCompanionCommand() -> String {
        buildStopPackageCommand(legacyPackageName)
    }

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

    /// Converts raw `am` / `dumpsys` outputs into an actionable, user-readable message plus a compact technical detail string.
    public static func summarizeLaunchFailure(
        target: CompanionLaunchTarget,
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
                    "Companion service component was not found in Scrcpy Link Companion. Please reinstall Scrcpy Link Companion v1.2.0+ on Android.",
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

        if lower.contains("address already in use") || (target == .unified && hasLegacyResidue) {
            return (
                NSLocalizedString(
                    "Scrcpy Link Companion did not respond on scrcpy_companion. Uninstall the legacy companion package(s) below or open Scrcpy Link Companion on your phone and tap Start.",
                    comment: "Companion did not respond with legacy residue present"
                ),
                compactDetail
            )
        }

        let fallbackMsg: String
        switch target {
        case .unified, .legacyCam:
            fallbackMsg = NSLocalizedString(
                "Scrcpy Link Companion did not respond after launch attempts. Open Scrcpy Link Companion on Android and tap Start Companion, or check Battery / Auto-Launch permissions.",
                comment: "Unified companion start timeout"
            )
        case .legacy, .none:
            fallbackMsg = NSLocalizedString(
                "Companion service did not respond after launch attempts. Please check ADB connection and Android background permissions.",
                comment: "Legacy companion start timeout"
            )
        }
        return (fallbackMsg, compactDetail)
    }

    public struct NotificationListenerAccessStatus: Equatable {
        public let unifiedGranted: Bool
        public let legacyCamGranted: Bool
        public let legacyGranted: Bool

        public init(unifiedGranted: Bool, legacyCamGranted: Bool = false, legacyGranted: Bool) {
            self.unifiedGranted = unifiedGranted
            self.legacyCamGranted = legacyCamGranted
            self.legacyGranted = legacyGranted
        }
    }

    /// Parses `settings get secure enabled_notification_listeners` (colon-separated ComponentName list)
    /// without false positives across `com.fengkaobanli.scrcpylink`, `com.fengkaobanli.scrcpycam`,
    /// and `com.scrcpy.remote.companion`.
    public static func parseNotificationListenerAccess(fromEnabledListenersOutput output: String) -> NotificationListenerAccessStatus {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "null" else {
            return NotificationListenerAccessStatus(unifiedGranted: false, legacyCamGranted: false, legacyGranted: false)
        }

        var unifiedGranted = false
        var legacyCamGranted = false
        var legacyGranted = false

        for rawEntry in trimmed.components(separatedBy: ":") {
            let entry = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entry.isEmpty else { continue }
            let parts = entry.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let pkg = String(parts[0])
            let cls = String(parts[1])
            let normalizedClass = cls.hasPrefix(".") ? (pkg + cls) : cls

            if pkg == unifiedPackageName && normalizedClass == "com.scrcpy.remote.companion.CompanionNotificationListener" {
                unifiedGranted = true
            } else if pkg == legacyCamPackageName && normalizedClass == "com.scrcpy.remote.companion.CompanionNotificationListener" {
                legacyCamGranted = true
            } else if pkg == legacyPackageName && normalizedClass == "com.scrcpy.remote.companion.CompanionNotificationListener" {
                legacyGranted = true
            }
        }
        return NotificationListenerAccessStatus(
            unifiedGranted: unifiedGranted,
            legacyCamGranted: legacyCamGranted,
            legacyGranted: legacyGranted
        )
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

    public struct PongInfo: Equatable {
        public let protocolVersion: Int
        public let brand: String
        public let sdkInt: Int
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

public enum AndroidUnifiedInstallState: Equatable {
    /// Primary `Scrcpy Link Companion` (`com.fengkaobanli.scrcpylink`) v1.2.0+ (`versionCode >= 3`) installed.
    case unifiedReady
    /// Installed `com.fengkaobanli.scrcpylink` (`versionCode < 3`) or pre-unified `com.fengkaobanli.scrcpycam` (`versionCode < 2`) requires upgrade.
    case unifiedNeedsUpgrade
    /// Primary package not installed; legacy unified `com.fengkaobanli.scrcpycam` (v1.1.0+, `versionCode >= 2`) is active in compatibility mode.
    case legacyCamCompatibilityMode
    /// Primary and legacy-cam packages not installed; deprecated standalone `com.scrcpy.remote.companion` is active.
    case legacyCompatibilityMode
    /// None of the three companion packages is installed.
    case notInstalled
}

public struct AndroidUnifiedAppStatus: Equatable {
    public let packageName: String
    public let isInstalled: Bool
    public let versionCode: Int
    public let versionName: String
    public let expectedVersionCode: Int
    public let expectedVersionName: String

    public var isUnifiedVersion: Bool {
        isInstalled && versionCode >= expectedVersionCode
    }

    public var needsUpgrade: Bool {
        isInstalled && versionCode < expectedVersionCode
    }
}

public struct AndroidCompanionServiceStatus: Equatable {
    public let isRunning: Bool
    public let protocolVersion: Int
    public let deviceBrand: String
    public let deviceSdkInt: Int
    public let unifiedNotificationAccessGranted: Bool
    public let legacyCamNotificationAccessGranted: Bool
    public let legacyNotificationAccessGranted: Bool

    public init(
        isRunning: Bool,
        protocolVersion: Int,
        deviceBrand: String,
        deviceSdkInt: Int,
        unifiedNotificationAccessGranted: Bool,
        legacyCamNotificationAccessGranted: Bool = false,
        legacyNotificationAccessGranted: Bool
    ) {
        self.isRunning = isRunning
        self.protocolVersion = protocolVersion
        self.deviceBrand = deviceBrand
        self.deviceSdkInt = deviceSdkInt
        self.unifiedNotificationAccessGranted = unifiedNotificationAccessGranted
        self.legacyCamNotificationAccessGranted = legacyCamNotificationAccessGranted
        self.legacyNotificationAccessGranted = legacyNotificationAccessGranted
    }
}

public struct AndroidRemoteCamServiceStatus: Equatable {
    public let port: Int
    public let isPortReachable: Bool
}

public struct AndroidLegacyCompanionStatus: Equatable {
    public let packageName: String
    public let isInstalled: Bool
    public let versionCode: Int
    public let versionName: String
}

public struct AndroidEcosystemStatusReport: Equatable {
    public let checkedAt: Date
    public let serial: String
    public let app: AndroidUnifiedAppStatus
    public let companionService: AndroidCompanionServiceStatus
    public let remoteCamService: AndroidRemoteCamServiceStatus
    public let legacyCamApp: AndroidLegacyCompanionStatus
    public let legacyCompanion: AndroidLegacyCompanionStatus

    /// True when the primary `Scrcpy Link Companion` (`com.fengkaobanli.scrcpylink`, `versionCode >= 3`) is installed.
    public var isUnifiedApp: Bool {
        app.isUnifiedVersion
    }

    /// True when an installed package lacks companion support and requires an upgrade.
    public var needsUnifiedUpgrade: Bool {
        if app.needsUpgrade { return true }
        return !app.isInstalled
            && legacyCamApp.isInstalled
            && legacyCamApp.versionCode < AndroidCompanionProtocol.legacyCamExpectedVersionCode
            && !legacyCompanion.isInstalled
    }

    /// True when primary v1.2.0+ is installed AND legacy unified `com.fengkaobanli.scrcpycam` still lingers.
    public var hasLegacyCamResidue: Bool {
        app.isUnifiedVersion && legacyCamApp.isInstalled
    }

    /// True when primary v1.2.0+ is installed AND deprecated standalone `com.scrcpy.remote.companion` still lingers.
    public var hasLegacyStandaloneResidue: Bool {
        app.isUnifiedVersion && legacyCompanion.isInstalled
    }

    /// All legacy packages still installed alongside primary `com.fengkaobanli.scrcpylink` (may contain 0, 1, or 2 packages).
    public var legacyResiduePackages: [AndroidLegacyCompanionStatus] {
        guard app.isUnifiedVersion else { return [] }
        var items: [AndroidLegacyCompanionStatus] = []
        if legacyCamApp.isInstalled { items.append(legacyCamApp) }
        if legacyCompanion.isInstalled { items.append(legacyCompanion) }
        return items
    }

    /// True when primary v1.2.0+ is installed AND at least one older generation package still lingers.
    public var hasLegacyResidue: Bool {
        !legacyResiduePackages.isEmpty
    }

    /// True when the device relies on a previous generation package (`scrcpycam` or standalone `companion`) for companion features.
    public var isUsingLegacyCompanionFallback: Bool {
        !app.isUnifiedVersion && (preferredLaunchTarget == .legacyCam || preferredLaunchTarget == .legacy)
    }

    /// True when either the primary app or legacy `com.fengkaobanli.scrcpycam` (which hosts TCP 19527) is installed.
    public var hasRemoteCamCapableApp: Bool {
        app.isInstalled || legacyCamApp.isInstalled
    }

    public var preferredLaunchTarget: AndroidCompanionProtocol.CompanionLaunchTarget {
        AndroidCompanionProtocol.resolvePreferredTarget(
            unifiedVersionCode: app.versionCode,
            legacyCamVersionCode: legacyCamApp.versionCode,
            legacyVersionCode: legacyCompanion.versionCode
        )
    }

    public var activePackageName: String {
        AndroidCompanionProtocol.packageName(for: preferredLaunchTarget)
    }

    public var installState: AndroidUnifiedInstallState {
        if app.isUnifiedVersion {
            return .unifiedReady
        }
        if app.needsUpgrade {
            return .unifiedNeedsUpgrade
        }
        if legacyCamApp.isInstalled && legacyCamApp.versionCode >= AndroidCompanionProtocol.legacyCamExpectedVersionCode {
            return .legacyCamCompatibilityMode
        }
        if legacyCompanion.isInstalled {
            return .legacyCompatibilityMode
        }
        if legacyCamApp.isInstalled {
            return .unifiedNeedsUpgrade
        }
        return .notInstalled
    }

    /// Effective notification-listener grant state for the active companion host package.
    public var notificationAccessGranted: Bool {
        switch preferredLaunchTarget {
        case .unified:
            return companionService.unifiedNotificationAccessGranted
        case .legacyCam:
            return companionService.legacyCamNotificationAccessGranted
        case .legacy:
            return companionService.legacyNotificationAccessGranted
        case .none:
            return false
        }
    }

    /// Pure factory for deterministic 3-generation status classification and unit testing.
    public static func build(
        serial: String,
        unifiedDumpsysOutput: String,
        legacyCamDumpsysOutput: String = "",
        legacyDumpsysOutput: String,
        enabledListenersOutput: String,
        pong: AndroidCompanionProtocol.PongInfo?,
        camPort: Int = AndroidCompanionProtocol.camDefaultPort,
        camPortReachable: Bool,
        checkedAt: Date = Date()
    ) -> AndroidEcosystemStatusReport {
        let unifiedInfo = AndroidCompanionProtocol.parsePackageVersionInfo(fromDumpsysOutput: unifiedDumpsysOutput)
        let legacyCamInfo = AndroidCompanionProtocol.parsePackageVersionInfo(fromDumpsysOutput: legacyCamDumpsysOutput)
        let legacyInfo = AndroidCompanionProtocol.parsePackageVersionInfo(fromDumpsysOutput: legacyDumpsysOutput)
        let notifAccess = AndroidCompanionProtocol.parseNotificationListenerAccess(fromEnabledListenersOutput: enabledListenersOutput)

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
            deviceSdkInt: pong?.sdkInt ?? 0,
            unifiedNotificationAccessGranted: notifAccess.unifiedGranted,
            legacyCamNotificationAccessGranted: notifAccess.legacyCamGranted,
            legacyNotificationAccessGranted: notifAccess.legacyGranted
        )
        let camSvc = AndroidRemoteCamServiceStatus(
            port: camPort,
            isPortReachable: camPortReachable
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

    private let lifecycleQueue = DispatchQueue(label: "com.scrcpy.remote.companion.lifecycle")
    private let diagLock = NSLock()
    private var _lastStatusNote: String = ""

    // Per-serial circuit breaker so unreachable/offline/unauthorized devices never spin
    // blocking `ADBClient.executeADBCommand(["push", ...])` every few seconds.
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

    public struct StartResult: Equatable {
        public let pong: AndroidCompanionProtocol.PongInfo?
        public let target: AndroidCompanionProtocol.CompanionLaunchTarget
        public let userMessage: String
        public let technicalDetail: String

        public var succeeded: Bool { pong != nil }
    }

    public struct LegacyCleanupResult: Equatable {
        public let removedPackages: [String]
        public let failedPackages: [String]
        public let output: String

        public var succeeded: Bool {
            !removedPackages.isEmpty && failedPackages.isEmpty
        }
    }

    private init() {}

    /// Ensures the Android Companion service is actively listening on `localabstract:scrcpy_companion`.
    ///
    /// Priority order:
    /// 1. Already running (`PING` responds with protocol >= 3).
    /// 2. Primary `Scrcpy Link Companion` (`com.fengkaobanli.scrcpylink`, `versionCode >= 3`) — launches its
    ///    exported `CompanionService` (FGS -> startservice -> translucent trampoline Activity).
    /// 3. Legacy unified `Scrcpy Cam` (`com.fengkaobanli.scrcpycam`, `versionCode >= 2`).
    /// 4. Backward compatibility fallback: deprecated standalone `com.scrcpy.remote.companion` (or
    ///    optionally deploys the bundled legacy APK when `allowLegacyAPKInstallFallback` is true).
    public func ensureCompanionReady(
        serial: String,
        listenPort: Int,
        forceReinstall: Bool = false,
        allowLegacyAPKInstallFallback: Bool = true
    ) -> AndroidCompanionProtocol.PongInfo? {
        startCompanionWithDiagnostics(
            serial: serial,
            listenPort: listenPort,
            forceReinstall: forceReinstall,
            allowLegacyAPKInstallFallback: allowLegacyAPKInstallFallback,
            bypassCooldown: forceReinstall,
            collectExtendedDiagnostics: false
        ).pong
    }

    /// Runs the full companion launch pipeline and returns structured diagnostics so UI callers
    /// can always show an actionable message instead of failing silently.
    public func startCompanionWithDiagnostics(
        serial: String,
        listenPort: Int,
        forceReinstall: Bool = false,
        allowLegacyAPKInstallFallback: Bool = true,
        bypassCooldown: Bool = true,
        collectExtendedDiagnostics: Bool = true
    ) -> StartResult {
        if forceReinstall || bypassCooldown {
            resetFailureBackoff(for: serial)
        }
        return lifecycleQueue.sync {
            // 0. Circuit breaker: skip repeated automatic background loops until cooldown expires.
            if !forceReinstall && !bypassCooldown, let backoff = remainingBackoff(for: serial) {
                setStatusNote(backoff.lastError)
                return StartResult(pong: nil, target: .none, userMessage: backoff.lastError, technicalDetail: "")
            }

            // 1. Fast path (~15ms): already running with matching or newer protocol version!
            if !forceReinstall,
               let pong = ping(serial: serial, listenPort: listenPort, timeoutSeconds: 0.8),
               pong.protocolVersion >= AndroidCompanionProtocol.expectedProtocolVersion {
                recordSuccess(for: serial)
                let okMsg = String(
                    format: NSLocalizedString("Companion v%d is running (%@ API %d).", comment: "Companion active status"),
                    pong.protocolVersion,
                    pong.brand,
                    pong.sdkInt
                )
                setStatusNote(okMsg)
                return StartResult(pong: pong, target: .unified, userMessage: okMsg, technicalDetail: "")
            }

            // 1.5. Fast lock-free transport probe BEFORE touching `ADBClient.executeADBCommand` (`push`).
            guard isTransportOnline(serial: serial, listenPort: listenPort) else {
                let offlineMsg = NSLocalizedString("ADB device is offline or unreachable. Reconnect ADB and try again.", comment: "Companion ADB offline error")
                recordFailure(for: serial, error: offlineMsg)
                return StartResult(pong: nil, target: .none, userMessage: offlineMsg, technicalDetail: "transport offline: \(serial)")
            }

            // 2. Inspect 3-generation packages in priority order:
            //    `com.fengkaobanli.scrcpylink` -> `com.fengkaobanli.scrcpycam` -> `com.scrcpy.remote.companion`.
            let unifiedVersion = queryInstalledVersionCode(
                packageName: AndroidCompanionProtocol.unifiedPackageName,
                serial: serial,
                listenPort: listenPort
            )
            let legacyCamVersion = queryInstalledVersionCode(
                packageName: AndroidCompanionProtocol.legacyCamPackageName,
                serial: serial,
                listenPort: listenPort
            )
            let legacyVersion = queryInstalledVersionCode(
                packageName: AndroidCompanionProtocol.legacyPackageName,
                serial: serial,
                listenPort: listenPort
            )
            var launchTarget = AndroidCompanionProtocol.resolvePreferredTarget(
                unifiedVersionCode: unifiedVersion,
                legacyCamVersionCode: legacyCamVersion,
                legacyVersionCode: legacyVersion
            )

            // 2.5. Only fall back to bundled legacy APK if neither primary v1.2.0+ nor legacy unified v1.1.0+ is present.
            if launchTarget != .unified && launchTarget != .legacyCam {
                if allowLegacyAPKInstallFallback && (forceReinstall || legacyVersion < AndroidCompanionProtocol.legacyExpectedVersionCode) {
                    if installBundledLegacyCompanionAPK(serial: serial, listenPort: listenPort) {
                        launchTarget = .legacy
                    } else if launchTarget == .none {
                        let note = lastStatusNote
                        recordFailure(for: serial, error: note)
                        return StartResult(pong: nil, target: .none, userMessage: note, technicalDetail: note)
                    }
                } else if launchTarget == .none {
                    let message = (unifiedVersion > 0 || legacyCamVersion > 0)
                        ? NSLocalizedString("Current Scrcpy Link Companion is outdated. Upgrade to v1.2.0+ (scrcpy-link-companion-release.apk) to enable the latest Companion service.", comment: "Unified upgrade required guidance")
                        : NSLocalizedString("Install Scrcpy Link Companion v1.2.0+ (scrcpy-link-companion-release.apk) on your Android device to enable Companion & Remote Camera.", comment: "Install unified companion guidance")
                    recordFailure(for: serial, error: message)
                    return StartResult(
                        pong: nil,
                        target: .none,
                        userMessage: message,
                        technicalDetail: "unifiedVersion=\(unifiedVersion), legacyCamVersion=\(legacyCamVersion), legacyVersion=\(legacyVersion)"
                    )
                }
            }

            let hostLabel: String
            switch launchTarget {
            case .unified:
                hostLabel = "Scrcpy Link Companion"
            case .legacyCam:
                hostLabel = "Scrcpy Cam (Compat)"
            case .legacy, .none:
                hostLabel = "Legacy Companion"
            }

            var shellOutputs: [String] = []

            // 3A. Foreground service start with explicit `--user 0` and action
            let fgsOut = runShell(
                serial: serial,
                listenPort: listenPort,
                command: AndroidCompanionProtocol.buildStartForegroundServiceShellCommand(for: launchTarget),
                timeoutSeconds: 3.5
            )
            if !fgsOut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                shellOutputs.append("fgs: \(fgsOut.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            if !AndroidCompanionProtocol.shellOutputIndicatesLaunchError(fgsOut) {
                if let pong = waitForPing(serial: serial, listenPort: listenPort, attempts: 6, delayMs: 120, pingTimeoutSeconds: 0.6) {
                    recordSuccess(for: serial)
                    let okMsg = "\(hostLabel) v\(pong.protocolVersion) active (\(pong.brand) API \(pong.sdkInt))"
                    setStatusNote(okMsg)
                    return StartResult(pong: pong, target: launchTarget, userMessage: okMsg, technicalDetail: "")
                }
            }

            // 3B. Plain `am startservice` fallback (works around Android 15 dataSync background FGS limits)
            let bgOut = runShell(
                serial: serial,
                listenPort: listenPort,
                command: AndroidCompanionProtocol.buildStartBackgroundServiceShellCommand(for: launchTarget),
                timeoutSeconds: 3.5
            )
            if !bgOut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                shellOutputs.append("svc: \(bgOut.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            if !AndroidCompanionProtocol.shellOutputIndicatesLaunchError(bgOut) {
                if let pong = waitForPing(serial: serial, listenPort: listenPort, attempts: 5, delayMs: 120, pingTimeoutSeconds: 0.6) {
                    recordSuccess(for: serial)
                    let okMsg = "\(hostLabel) v\(pong.protocolVersion) active (\(pong.brand) API \(pong.sdkInt))"
                    setStatusNote(okMsg)
                    return StartResult(pong: pong, target: launchTarget, userMessage: okMsg, technicalDetail: "")
                }
            }

            // 3C. Translucent trampoline Activity fallback for strict OEM background-service restrictions (Android 14-16 / ColorOS)
            let actOut = runShell(
                serial: serial,
                listenPort: listenPort,
                command: AndroidCompanionProtocol.buildLaunchTrampolineShellCommand(for: launchTarget),
                timeoutSeconds: 3.5
            )
            if !actOut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                shellOutputs.append("act: \(actOut.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            if let pong = waitForPing(serial: serial, listenPort: listenPort, attempts: 8, delayMs: 140, pingTimeoutSeconds: 0.6) {
                recordSuccess(for: serial)
                let okMsg = "\(hostLabel) v\(pong.protocolVersion) active (\(pong.brand) API \(pong.sdkInt))"
                setStatusNote(okMsg)
                return StartResult(pong: pong, target: launchTarget, userMessage: okMsg, technicalDetail: "")
            }

            // 3D. Optional read-only diagnostics when triggered explicitly by user tapping Start
            if collectExtendedDiagnostics {
                let targetPkg = AndroidCompanionProtocol.packageName(for: launchTarget)
                let svcDump = runShell(
                    serial: serial,
                    listenPort: listenPort,
                    command: "dumpsys activity services \(targetPkg) 2>/dev/null | grep -iE 'CompanionService|isForeground|app=ProcessRecord' | head -n 3",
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
            }

            let summary = AndroidCompanionProtocol.summarizeLaunchFailure(
                target: launchTarget,
                shellOutputs: shellOutputs,
                hasLegacyResidue: (launchTarget == .unified && (legacyCamVersion > 0 || legacyVersion > 0))
            )
            recordFailure(for: serial, error: summary.userMessage)
            return StartResult(
                pong: nil,
                target: launchTarget,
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
                let report = self.inspectEcosystemStatus(serial: serial, host: host, listenPort: listenPort)
                continuation.resume(returning: (report, nil))
            }
        }
    }

    /// Lightweight read-only inspection across all 3 generations of Android Companion packages:
    /// 1. Primary `Scrcpy Link Companion` (`com.fengkaobanli.scrcpylink` v1.2.0+)
    /// 2. Legacy unified `Scrcpy Cam` (`com.fengkaobanli.scrcpycam` v1.1.0+)
    /// 3. Deprecated standalone Companion (`com.scrcpy.remote.companion`)
    /// plus Companion v3 socket liveness, NotificationListener permission, and TCP 19527 reachability.
    public func inspectEcosystemStatus(serial: String, host: String, listenPort: Int) -> AndroidEcosystemStatusReport {
        let unifiedDump = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "dumpsys package \(AndroidCompanionProtocol.unifiedPackageName) 2>/dev/null | grep -E 'versionCode=|versionName=' | head -n 4",
            timeoutSeconds: 4.0
        )
        let legacyCamDump = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "dumpsys package \(AndroidCompanionProtocol.legacyCamPackageName) 2>/dev/null | grep -E 'versionCode=|versionName=' | head -n 4",
            timeoutSeconds: 4.0
        )
        let legacyDump = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "dumpsys package \(AndroidCompanionProtocol.legacyPackageName) 2>/dev/null | grep -E 'versionCode=|versionName=' | head -n 4",
            timeoutSeconds: 4.0
        )
        let listenersOut = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "settings get secure enabled_notification_listeners 2>/dev/null",
            timeoutSeconds: 3.0
        )

        let pong = ping(serial: serial, listenPort: listenPort)
        let camPortOpen = Self.probeTCPPortOpen(host: host, port: AndroidCompanionProtocol.camDefaultPort, timeoutSeconds: 1.0)

        return AndroidEcosystemStatusReport.build(
            serial: serial,
            unifiedDumpsysOutput: unifiedDump,
            legacyCamDumpsysOutput: legacyCamDump,
            legacyDumpsysOutput: legacyDump,
            enabledListenersOutput: listenersOut,
            pong: pong,
            camPort: AndroidCompanionProtocol.camDefaultPort,
            camPortReachable: camPortOpen
        )
    }

    /// Grants notification-listener access via ADB in strict 3-generation priority:
    /// `com.fengkaobanli.scrcpylink` -> `com.fengkaobanli.scrcpycam` -> `com.scrcpy.remote.companion`.
    public func grantNotificationListenerPermission(
        serial: String,
        listenPort: Int,
        preferredTarget: AndroidCompanionProtocol.CompanionLaunchTarget? = nil
    ) -> Bool {
        let target: AndroidCompanionProtocol.CompanionLaunchTarget
        if let explicit = preferredTarget, explicit != .none {
            target = explicit
        } else {
            let unifiedVersion = queryInstalledVersionCode(
                packageName: AndroidCompanionProtocol.unifiedPackageName,
                serial: serial,
                listenPort: listenPort
            )
            let legacyCamVersion = queryInstalledVersionCode(
                packageName: AndroidCompanionProtocol.legacyCamPackageName,
                serial: serial,
                listenPort: listenPort
            )
            let legacyVersion = queryInstalledVersionCode(
                packageName: AndroidCompanionProtocol.legacyPackageName,
                serial: serial,
                listenPort: listenPort
            )
            target = AndroidCompanionProtocol.resolvePreferredTarget(
                unifiedVersionCode: unifiedVersion,
                legacyCamVersionCode: legacyCamVersion,
                legacyVersionCode: legacyVersion
            )
        }

        let cmd = AndroidCompanionProtocol.buildAllowNotificationListenerShellCommand(for: target)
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
        let component = AndroidCompanionProtocol.notificationListenerComponent(for: target)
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

    /// Manually stops and uninstalls one or more legacy companion packages (`com.fengkaobanli.scrcpycam`
    /// and/or `com.scrcpy.remote.companion`) to prevent `scrcpy_companion` socket or TCP 19527 port conflicts.
    /// Must ONLY be called after explicit user confirmation.
    public func uninstallLegacyPackages(
        _ packageNames: [String],
        serial: String,
        listenPort: Int
    ) -> LegacyCleanupResult {
        let allowed = Set([
            AndroidCompanionProtocol.legacyCamPackageName,
            AndroidCompanionProtocol.legacyPackageName
        ])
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

    /// Manually uninstalls the deprecated standalone `com.scrcpy.remote.companion` package.
    /// Must ONLY be called after explicit user confirmation.
    public func uninstallLegacyStandaloneCompanion(serial: String, listenPort: Int) -> (success: Bool, output: String) {
        let result = uninstallLegacyPackages(
            [AndroidCompanionProtocol.legacyPackageName],
            serial: serial,
            listenPort: listenPort
        )
        return (result.succeeded, result.output)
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

    private func installBundledLegacyCompanionAPK(serial: String, listenPort: Int) -> Bool {
        guard let localPath = Bundle.main.path(forResource: AndroidCompanionProtocol.bundledResourceName, ofType: "")
            ?? Bundle.main.path(forResource: AndroidCompanionProtocol.bundledResourceName, ofType: "apk") else {
            setStatusNote("Bundled Companion APK missing")
            return false
        }

        var pushRC: Int32 = -1
        let pushOut = ADBClient.shared().executeADBCommand(
            ["-s", serial, "push", localPath, AndroidCompanionProtocol.remoteTmpApkPath],
            returnCode: &pushRC
        )
        guard pushRC == 0 else {
            setStatusNote("Companion APK push failed: \(pushOut.prefix(80))")
            return false
        }

        var installOut = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "pm install -r -g \(AndroidCompanionProtocol.remoteTmpApkPath) 2>&1",
            timeoutSeconds: 20.0
        )
        if !installOut.contains("Success") {
            installOut = runShell(
                serial: serial,
                listenPort: listenPort,
                command: "pm install -r \(AndroidCompanionProtocol.remoteTmpApkPath) 2>&1",
                timeoutSeconds: 20.0
            )
        }
        _ = runShell(
            serial: serial,
            listenPort: listenPort,
            command: "rm -f \(AndroidCompanionProtocol.remoteTmpApkPath)",
            timeoutSeconds: 3.0
        )

        if installOut.contains("Success") {
            return true
        }
        let reason = installOut.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)
        setStatusNote("Companion APK install blocked: \(reason.isEmpty ? "enable Install via USB" : String(reason))")
        return false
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
