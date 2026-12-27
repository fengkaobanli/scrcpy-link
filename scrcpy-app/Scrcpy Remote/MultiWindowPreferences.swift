//
//  MultiWindowPreferences.swift
//  Scrcpy Remote
//
//  Persistent user preferences for:
//  1. Android App Launcher layout, grid density, sort order, cloned/multi-user visibility,
//     system apps default, and package subtitle display (configured in Settings).
//  2. Multi-Window Floating Control Overlay: expand direction (horizontal / vertical) and
//     customizable Level-1 controls (remaining items automatically flow into Level-2 drawer).
//

import Foundation
import SwiftUI

// MARK: - 1. App Launcher Customization Enums

public enum AppLauncherLayoutStyle: String, Codable, CaseIterable, Identifiable {
    case grid = "grid"
    case list = "list"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .grid:
            return NSLocalizedString("Grid View", comment: "App launcher layout option")
        case .list:
            return NSLocalizedString("List View", comment: "App launcher layout option")
        }
    }
}

public enum AppLauncherGridDensity: String, Codable, CaseIterable, Identifiable {
    case compact = "compact"
    case standard = "standard"
    case large = "large"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .compact:
            return NSLocalizedString("Compact (More Columns)", comment: "App launcher grid density")
        case .standard:
            return NSLocalizedString("Standard (Recommended)", comment: "App launcher grid density")
        case .large:
            return NSLocalizedString("Large Icons", comment: "App launcher grid density")
        }
    }

    public func idealTileWidth(isPad: Bool) -> CGFloat {
        switch self {
        case .compact:
            return isPad ? 92 : 76
        case .standard:
            return isPad ? 114 : 94
        case .large:
            return isPad ? 144 : 118
        }
    }

    public func iconSize(isPad: Bool) -> CGFloat {
        switch self {
        case .compact:
            return isPad ? 48 : 42
        case .standard:
            return isPad ? 58 : 52
        case .large:
            return isPad ? 72 : 62
        }
    }
}

public enum AppLauncherSortOrder: String, Codable, CaseIterable, Identifiable {
    case recentFirst = "recent_first"
    case nameAscending = "name_asc"
    case packageNameAscending = "package_asc"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .recentFirst:
            return NSLocalizedString("Recently Used First", comment: "App launcher sort order")
        case .nameAscending:
            return NSLocalizedString("App Name (A-Z)", comment: "App launcher sort order")
        case .packageNameAscending:
            return NSLocalizedString("Package Name (A-Z)", comment: "App launcher sort order")
        }
    }
}

public enum AppIconSourceMode: String, Codable, CaseIterable, Identifiable {
    case autoIconPack = "auto_icon_pack"
    case customIconPack = "custom_icon_pack"
    case originalAppIcons = "original"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .autoIconPack:
            return NSLocalizedString("Auto Detect Phone Icon Pack (Recommended)", comment: "Icon source mode")
        case .customIconPack:
            return NSLocalizedString("Specific Installed Icon Pack", comment: "Icon source mode")
        case .originalAppIcons:
            return NSLocalizedString("Original App Icons Only", comment: "Icon source mode")
        }
    }
}

// MARK: - 2. Floating Menu Customization Enums

public enum FloatingMenuExpandDirection: String, Codable, CaseIterable, Identifiable {
    case horizontal = "horizontal"
    case vertical = "vertical"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .horizontal:
            return NSLocalizedString("Horizontal", comment: "Floating menu expand direction")
        case .vertical:
            return NSLocalizedString("Vertical", comment: "Floating menu expand direction")
        }
    }

    public var symbolName: String {
        switch self {
        case .horizontal:
            return "rectangle.split.3x1"
        case .vertical:
            return "rectangle.split.1x2"
        }
    }
}

public enum VirtualDisplayResolutionCap: String, Codable, CaseIterable, Identifiable {
    case balanced1280 = "1280"
    case hd1920 = "1920"
    case qhd2432 = "2432"
    case native = "native"

    public var id: String { rawValue }

    public var maxLongEdge: Int {
        switch self {
        case .balanced1280: return 1280
        case .hd1920: return 1920
        case .qhd2432: return 2432
        case .native: return VirtualDisplayResolutionCalculator.maxAllowedLongEdge
        }
    }

    public var localizedTitle: String {
        switch self {
        case .balanced1280:
            return NSLocalizedString("1280px (Multi-Window Smooth)", comment: "VD resolution cap 1280")
        case .hd1920:
            return NSLocalizedString("1920px (Balanced HD)", comment: "VD resolution cap 1920")
        case .qhd2432:
            return NSLocalizedString("2432px (2K Sharp)", comment: "VD resolution cap 2432")
        case .native:
            return NSLocalizedString("Native (Match iPad Screen)", comment: "VD resolution cap native")
        }
    }

    /// Recommends a healthy minimum encoder bit rate for crisp text at high virtual resolutions.
    public static func recommendedMinimumBitRate(forLongEdge longEdge: Int) -> Int {
        if longEdge >= 2200 { return 12_000_000 }
        if longEdge >= 1600 { return 8_000_000 }
        return 4_000_000
    }
}

public enum FloatingControlItem: String, Codable, CaseIterable, Identifiable {
    case back = "back"
    case home = "home"
    case recents = "recents"
    case rotate = "rotate"
    case dpi = "dpi"
    case audio = "audio"
    case notifications = "notifications"
    case forceStop = "force_stop"
    case switchApp = "switch_app"
    case handBack = "hand_back"
    case textInput = "text_input"
    case pasteClipboard = "paste_clipboard"
    case screenshot = "screenshot"
    case volumeUp = "volume_up"
    case volumeDown = "volume_down"
    case power = "power"
    case autoFit = "auto_fit"
    case refreshVideo = "refresh_video"

    public var id: String { rawValue }

    public static let defaultPrimaryItems: [FloatingControlItem] = [
        .back,
        .home,
        .recents,
        .textInput,
        .rotate,
        .dpi,
        .audio
    ]

    public var localizedTitle: String {
        switch self {
        case .back:
            return NSLocalizedString("Back", comment: "Floating control item")
        case .home:
            return NSLocalizedString("Home", comment: "Floating control item")
        case .recents:
            return NSLocalizedString("App Switcher", comment: "Floating control item")
        case .rotate:
            return NSLocalizedString("Rotate Display", comment: "Floating control item")
        case .dpi:
            return NSLocalizedString("Display DPI", comment: "Floating control item")
        case .audio:
            return NSLocalizedString("Window Audio", comment: "Floating control item")
        case .notifications:
            return NSLocalizedString("Notifications", comment: "Floating control item")
        case .forceStop:
            return NSLocalizedString("Force Stop App", comment: "Floating control item")
        case .switchApp:
            return NSLocalizedString("Switch App", comment: "Floating control item")
        case .handBack:
            return NSLocalizedString("Send to Phone", comment: "Floating control item")
        case .textInput:
            return NSLocalizedString("Send Text", comment: "Floating control item")
        case .pasteClipboard:
            return NSLocalizedString("Paste Clipboard", comment: "Floating control item")
        case .screenshot:
            return NSLocalizedString("Device Screenshot", comment: "Floating control item")
        case .volumeUp:
            return NSLocalizedString("Volume Up", comment: "Floating control item")
        case .volumeDown:
            return NSLocalizedString("Volume Down", comment: "Floating control item")
        case .power:
            return NSLocalizedString("Power Button", comment: "Floating control item")
        case .autoFit:
            return NSLocalizedString("Auto-Adapt to Window Size", comment: "Floating control item")
        case .refreshVideo:
            return NSLocalizedString("Refresh Video Stream", comment: "Floating control item")
        }
    }

    public var symbolName: String {
        switch self {
        case .back: return "chevron.backward"
        case .home: return "house.fill"
        case .recents: return "square.on.square"
        case .rotate: return "rotate.right"
        case .dpi: return "textformat.size"
        case .audio: return "speaker.wave.2.fill"
        case .notifications: return "bell.badge.fill"
        case .forceStop: return "xmark.octagon.fill"
        case .switchApp: return "square.grid.2x2"
        case .handBack: return "iphone.and.arrow.forward"
        case .textInput: return "keyboard"
        case .pasteClipboard: return "doc.on.clipboard"
        case .screenshot: return "camera.viewfinder"
        case .volumeUp: return "speaker.wave.3.fill"
        case .volumeDown: return "speaker.wave.1.fill"
        case .power: return "power"
        case .autoFit: return "arrow.up.left.and.arrow.down.right"
        case .refreshVideo: return "arrow.clockwise"
        }
    }

    public var supportsLongPress: Bool {
        switch self {
        case .volumeUp, .volumeDown, .power, .textInput:
            return true
        default:
            return false
        }
    }
}

// MARK: - 3. Preferences Store

public final class MultiWindowPreferencesStore: ObservableObject {
    public static let shared = MultiWindowPreferencesStore()

    private enum Keys {
        static let launcherLayout = "settings.multiwindow.launcher.layout"
        static let launcherDensity = "settings.multiwindow.launcher.density"
        static let launcherSortOrder = "settings.multiwindow.launcher.sort_order"
        static let showClonedUsers = "settings.multiwindow.launcher.show_cloned_users"
        static let showSystemApps = "settings.multiwindow.launcher.show_system_apps"
        static let showPackageSubtitle = "settings.multiwindow.launcher.show_package_subtitle"
        static let iconSourceMode = "settings.multiwindow.launcher.icon_source_mode"
        static let selectedIconPackPackage = "settings.multiwindow.launcher.selected_icon_pack"
        static let customAppAliases = "settings.multiwindow.launcher.custom_app_aliases"
        static let floatingExpandDirection = "settings.multiwindow.floating.expand_direction"
        static let floatingPrimaryItems = "settings.multiwindow.floating.primary_items"
        static let floatingPosRatioX = "settings.multiwindow.floating.pos_ratio_x"
        static let floatingPosRatioY = "settings.multiwindow.floating.pos_ratio_y"
        static let defaultVirtualDPI = "settings.multiwindow.virtual_display.default_dpi"
        static let perAppVirtualDPIs = "settings.multiwindow.virtual_display.per_app_dpis"
        static let vdSystemDecorations = "settings.multiwindow.virtual_display.system_decorations"
        static let vdDesktopMode = "settings.multiwindow.virtual_display.desktop_mode"
        static let vdFlexDisplayEnabled = "settings.multiwindow.virtual_display.flex_display"
        static let vdIgnoreEncoderConstraints = "settings.multiwindow.virtual_display.ignore_encoder_constraints"
        static let vdDestroyContentOnClose = "settings.multiwindow.virtual_display.destroy_content_on_close"
        static let vdResolutionCap = "settings.multiwindow.virtual_display.resolution_cap"
        static let vdDesktopModeBlockedDevices = "settings.multiwindow.virtual_display.desktop_mode_blocked_devices"
        static let showLiveTelemetryInFloatingBar = "settings.multiwindow.floating.show_live_telemetry"
        static let autoEnableMultiWindowAudio = "settings.multiwindow.audio.auto_enable"
        static let multiWindowAudioDuplicateToPhone = "settings.multiwindow.audio.duplicate_to_phone"
        static let checkDeviceUnlockBeforeLaunch = "settings.multiwindow.unlock.check_before_launch"
        static let hideAndroidSoftKeyboard = "settings.multiwindow.keyboard.hide_android_ime"
        static let autoShowLocalKeyboard = "settings.multiwindow.keyboard.auto_show_local"
        static let didMigrateTextInputPrimary = "settings.multiwindow.floating.migrated_text_input_primary_v1"
    }

    private let defaults: UserDefaults

    @Published public var launcherLayoutStyle: AppLauncherLayoutStyle {
        didSet { defaults.set(launcherLayoutStyle.rawValue, forKey: Keys.launcherLayout) }
    }

    @Published public var launcherGridDensity: AppLauncherGridDensity {
        didSet { defaults.set(launcherGridDensity.rawValue, forKey: Keys.launcherDensity) }
    }

    @Published public var launcherSortOrder: AppLauncherSortOrder {
        didSet { defaults.set(launcherSortOrder.rawValue, forKey: Keys.launcherSortOrder) }
    }

    @Published public var showClonedUsers: Bool {
        didSet { defaults.set(showClonedUsers, forKey: Keys.showClonedUsers) }
    }

    @Published public var showSystemAppsByDefault: Bool {
        didSet { defaults.set(showSystemAppsByDefault, forKey: Keys.showSystemApps) }
    }

    @Published public var showPackageSubtitle: Bool {
        didSet { defaults.set(showPackageSubtitle, forKey: Keys.showPackageSubtitle) }
    }

    @Published public var iconSourceMode: AppIconSourceMode {
        didSet { defaults.set(iconSourceMode.rawValue, forKey: Keys.iconSourceMode) }
    }

    @Published public var selectedIconPackPackage: String {
        didSet { defaults.set(selectedIconPackPackage, forKey: Keys.selectedIconPackPackage) }
    }

    @Published public var customAppAliases: [String: String] {
        didSet { defaults.set(customAppAliases, forKey: Keys.customAppAliases) }
    }

    @Published public var floatingExpandDirection: FloatingMenuExpandDirection {
        didSet { defaults.set(floatingExpandDirection.rawValue, forKey: Keys.floatingExpandDirection) }
    }

    @Published public var primaryFloatingControls: [FloatingControlItem] {
        didSet {
            let rawList = primaryFloatingControls.map(\.rawValue)
            defaults.set(rawList, forKey: Keys.floatingPrimaryItems)
        }
    }

    /// Global default virtual display DPI (`0` means Auto tablet/phone density).
    @Published public var defaultVirtualDisplayDPI: Int {
        didSet { defaults.set(defaultVirtualDisplayDPI, forKey: Keys.defaultVirtualDPI) }
    }

    /// Per-app remembered virtual display DPI keyed by `"<packageName>"` (user 0) or `"<packageName>#u<userId>"`.
    @Published public var perAppVirtualDisplayDPIs: [String: Int] {
        didSet { defaults.set(perAppVirtualDisplayDPIs, forKey: Keys.perAppVirtualDPIs) }
    }

    /// scrcpy v5.2 / OpenDeX compatibility flags for OEM ROMs (ColorOS / HyperOS / Android 17+).
    @Published public var vdSystemDecorations: Bool {
        didSet {
            defaults.set(vdSystemDecorations, forKey: Keys.vdSystemDecorations)
            if !vdSystemDecorations && vdDesktopMode {
                vdDesktopMode = false
            }
        }
    }

    @Published public var vdDesktopMode: Bool {
        didSet {
            defaults.set(vdDesktopMode, forKey: Keys.vdDesktopMode)
            if !oldValue && vdDesktopMode {
                // Re-enabling desktop mode intentionally lets the user retry after adjusting Android Developer Options.
                clearAllDesktopModeBlockedRecords()
            }
        }
    }

    /// Per-device persisted records of ROMs that blocked app launch under `vd_desktop_mode=true`.
    @Published public private(set) var desktopModeBlockedDevices: [String: DesktopModeBlockedRecord] {
        didSet {
            if let encoded = try? JSONEncoder().encode(desktopModeBlockedDevices) {
                defaults.set(encoded, forKey: Keys.vdDesktopModeBlockedDevices)
            }
        }
    }

    @Published public var vdFlexDisplayEnabled: Bool {
        didSet { defaults.set(vdFlexDisplayEnabled, forKey: Keys.vdFlexDisplayEnabled) }
    }

    @Published public var vdIgnoreEncoderConstraints: Bool {
        didSet { defaults.set(vdIgnoreEncoderConstraints, forKey: Keys.vdIgnoreEncoderConstraints) }
    }

    @Published public var vdDestroyContentOnClose: Bool {
        didSet { defaults.set(vdDestroyContentOnClose, forKey: Keys.vdDestroyContentOnClose) }
    }

    @Published public var virtualDisplayResolutionCap: VirtualDisplayResolutionCap {
        didSet { defaults.set(virtualDisplayResolutionCap.rawValue, forKey: Keys.vdResolutionCap) }
    }

    @Published public var showLiveTelemetryInFloatingBar: Bool {
        didSet { defaults.set(showLiveTelemetryInFloatingBar, forKey: Keys.showLiveTelemetryInFloatingBar) }
    }

    /// Automatically start the shared device audio stream once a multi-app virtual window begins streaming.
    @Published public var autoEnableMultiWindowAudio: Bool {
        didSet { defaults.set(autoEnableMultiWindowAudio, forKey: Keys.autoEnableMultiWindowAudio) }
    }

    /// Keep audio playing on the Android phone speaker as well (`audio_dup=true`, Android 13+ playback capture).
    @Published public var multiWindowAudioDuplicateToPhone: Bool {
        didSet {
            defaults.set(multiWindowAudioDuplicateToPhone, forKey: Keys.multiWindowAudioDuplicateToPhone)
            if oldValue != multiWindowAudioDuplicateToPhone && self === Self.shared {
                let enabled = multiWindowAudioDuplicateToPhone
                Task { @MainActor in
                    NativeVirtualAppAudioCoordinator.shared.handleDuplicateToPhonePreferenceChanged(enabled)
                }
            }
        }
    }

    /// Check whether the Android device is locked before launching a multi-app virtual window,
    /// popping a lightweight main-display unlock mini-window when locked.
    @Published public var checkDeviceUnlockBeforeLaunch: Bool {
        didSet { defaults.set(checkDeviceUnlockBeforeLaunch, forKey: Keys.checkDeviceUnlockBeforeLaunch) }
    }

    /// Hide Android's own soft keyboard inside virtual displays (`display_ime_policy=hide`, Android 12+)
    /// so iPad/iPhone direct keyboard input does not collide with the remote IME. Phone main display is unaffected.
    @Published public var hideAndroidSoftKeyboard: Bool {
        didSet { defaults.set(hideAndroidSoftKeyboard, forKey: Keys.hideAndroidSoftKeyboard) }
    }

    /// Automatically summon/dismiss the local iPad/iPhone software keyboard when tapping into or out of
    /// editable Android input fields inside a virtual window.
    @Published public var autoShowLocalKeyboard: Bool {
        didSet { defaults.set(autoShowLocalKeyboard, forKey: Keys.autoShowLocalKeyboard) }
    }

    public var secondaryFloatingControls: [FloatingControlItem] {
        let primarySet = Set(primaryFloatingControls)
        return FloatingControlItem.allCases.filter { !primarySet.contains($0) }
    }

    public init(userDefaults: UserDefaults = .standard) {
        self.defaults = userDefaults

        let defaultLayout: AppLauncherLayoutStyle = (UIDevice.current.userInterfaceIdiom == .pad) ? .grid : .list
        if let raw = userDefaults.string(forKey: Keys.launcherLayout),
           let parsed = AppLauncherLayoutStyle(rawValue: raw) {
            self.launcherLayoutStyle = parsed
        } else {
            self.launcherLayoutStyle = defaultLayout
        }

        if let raw = userDefaults.string(forKey: Keys.launcherDensity),
           let parsed = AppLauncherGridDensity(rawValue: raw) {
            self.launcherGridDensity = parsed
        } else {
            self.launcherGridDensity = .standard
        }

        if let raw = userDefaults.string(forKey: Keys.launcherSortOrder),
           let parsed = AppLauncherSortOrder(rawValue: raw) {
            self.launcherSortOrder = parsed
        } else {
            self.launcherSortOrder = .recentFirst
        }

        if userDefaults.object(forKey: Keys.showClonedUsers) != nil {
            self.showClonedUsers = userDefaults.bool(forKey: Keys.showClonedUsers)
        } else {
            self.showClonedUsers = true
        }

        if userDefaults.object(forKey: Keys.showSystemApps) != nil {
            self.showSystemAppsByDefault = userDefaults.bool(forKey: Keys.showSystemApps)
        } else {
            self.showSystemAppsByDefault = false
        }

        if userDefaults.object(forKey: Keys.showPackageSubtitle) != nil {
            self.showPackageSubtitle = userDefaults.bool(forKey: Keys.showPackageSubtitle)
        } else {
            self.showPackageSubtitle = false
        }

        if let raw = userDefaults.string(forKey: Keys.iconSourceMode),
           let parsed = AppIconSourceMode(rawValue: raw) {
            self.iconSourceMode = parsed
        } else {
            self.iconSourceMode = .autoIconPack
        }

        self.selectedIconPackPackage = userDefaults.string(forKey: Keys.selectedIconPackPackage) ?? ""
        self.customAppAliases = (userDefaults.dictionary(forKey: Keys.customAppAliases) as? [String: String]) ?? [:]

        if let raw = userDefaults.string(forKey: Keys.floatingExpandDirection),
           let parsed = FloatingMenuExpandDirection(rawValue: raw) {
            self.floatingExpandDirection = parsed
        } else {
            self.floatingExpandDirection = .horizontal
        }

        if let rawItems = userDefaults.stringArray(forKey: Keys.floatingPrimaryItems) {
            var decoded = Self.sanitizedPrimaryItems(from: rawItems)
            if decoded.isEmpty {
                decoded = FloatingControlItem.defaultPrimaryItems
            } else if !userDefaults.bool(forKey: Keys.didMigrateTextInputPrimary) {
                if !decoded.contains(.textInput) {
                    let insertIndex = min(3, decoded.count)
                    decoded.insert(.textInput, at: insertIndex)
                    userDefaults.set(decoded.map(\.rawValue), forKey: Keys.floatingPrimaryItems)
                }
                userDefaults.set(true, forKey: Keys.didMigrateTextInputPrimary)
            }
            self.primaryFloatingControls = decoded
        } else {
            userDefaults.set(true, forKey: Keys.didMigrateTextInputPrimary)
            self.primaryFloatingControls = FloatingControlItem.defaultPrimaryItems
        }

        let storedDefaultDPI = userDefaults.integer(forKey: Keys.defaultVirtualDPI)
        self.defaultVirtualDisplayDPI = (120...640).contains(storedDefaultDPI) ? storedDefaultDPI : 0
        self.perAppVirtualDisplayDPIs = (userDefaults.dictionary(forKey: Keys.perAppVirtualDPIs) as? [String: Int]) ?? [:]

        let storedSystemDecorations = userDefaults.object(forKey: Keys.vdSystemDecorations) != nil
            ? userDefaults.bool(forKey: Keys.vdSystemDecorations)
            : false
        self.vdSystemDecorations = storedSystemDecorations
        let storedDesktopMode = userDefaults.object(forKey: Keys.vdDesktopMode) != nil
            ? userDefaults.bool(forKey: Keys.vdDesktopMode)
            : false
        self.vdDesktopMode = storedSystemDecorations && storedDesktopMode
        if let rawBlocked = userDefaults.data(forKey: Keys.vdDesktopModeBlockedDevices),
           let decoded = try? JSONDecoder().decode([String: DesktopModeBlockedRecord].self, from: rawBlocked) {
            self.desktopModeBlockedDevices = decoded
        } else {
            self.desktopModeBlockedDevices = [:]
        }
        self.vdFlexDisplayEnabled = userDefaults.object(forKey: Keys.vdFlexDisplayEnabled) != nil
            ? userDefaults.bool(forKey: Keys.vdFlexDisplayEnabled)
            : true
        self.vdIgnoreEncoderConstraints = userDefaults.object(forKey: Keys.vdIgnoreEncoderConstraints) != nil
            ? userDefaults.bool(forKey: Keys.vdIgnoreEncoderConstraints)
            : false
        self.vdDestroyContentOnClose = userDefaults.object(forKey: Keys.vdDestroyContentOnClose) != nil
            ? userDefaults.bool(forKey: Keys.vdDestroyContentOnClose)
            : true
        if let rawCap = userDefaults.string(forKey: Keys.vdResolutionCap),
           let parsedCap = VirtualDisplayResolutionCap(rawValue: rawCap) {
            self.virtualDisplayResolutionCap = parsedCap
        } else {
            self.virtualDisplayResolutionCap = .native
        }
        self.showLiveTelemetryInFloatingBar = userDefaults.object(forKey: Keys.showLiveTelemetryInFloatingBar) != nil
            ? userDefaults.bool(forKey: Keys.showLiveTelemetryInFloatingBar)
            : true
        self.autoEnableMultiWindowAudio = userDefaults.object(forKey: Keys.autoEnableMultiWindowAudio) != nil
            ? userDefaults.bool(forKey: Keys.autoEnableMultiWindowAudio)
            : true
        self.multiWindowAudioDuplicateToPhone = userDefaults.object(forKey: Keys.multiWindowAudioDuplicateToPhone) != nil
            ? userDefaults.bool(forKey: Keys.multiWindowAudioDuplicateToPhone)
            : false
        self.checkDeviceUnlockBeforeLaunch = userDefaults.object(forKey: Keys.checkDeviceUnlockBeforeLaunch) != nil
            ? userDefaults.bool(forKey: Keys.checkDeviceUnlockBeforeLaunch)
            : true
        self.hideAndroidSoftKeyboard = userDefaults.object(forKey: Keys.hideAndroidSoftKeyboard) != nil
            ? userDefaults.bool(forKey: Keys.hideAndroidSoftKeyboard)
            : true
        self.autoShowLocalKeyboard = userDefaults.object(forKey: Keys.autoShowLocalKeyboard) != nil
            ? userDefaults.bool(forKey: Keys.autoShowLocalKeyboard)
            : true
    }

    public func resetVirtualDisplayCompatToDefault() {
        vdSystemDecorations = false
        vdDesktopMode = false
        vdFlexDisplayEnabled = true
        vdIgnoreEncoderConstraints = false
        vdDestroyContentOnClose = true
    }

    public static func sanitizedPrimaryItems(from rawValues: [String]) -> [FloatingControlItem] {
        var seen = Set<FloatingControlItem>()
        var ordered: [FloatingControlItem] = []
        for raw in rawValues {
            if let item = FloatingControlItem(rawValue: raw), !seen.contains(item) {
                seen.insert(item)
                ordered.append(item)
            }
        }
        return ordered
    }

    public func isPrimary(_ item: FloatingControlItem) -> Bool {
        primaryFloatingControls.contains(item)
    }

    public func setPrimary(_ item: FloatingControlItem, enabled: Bool) {
        if enabled {
            if !primaryFloatingControls.contains(item) {
                primaryFloatingControls.append(item)
            }
        } else {
            // Keep at least 1 primary item so the first-level bar is never empty
            if primaryFloatingControls.count > 1 {
                primaryFloatingControls.removeAll { $0 == item }
            }
        }
    }

    public func movePrimaryItems(from source: IndexSet, to destination: Int) {
        primaryFloatingControls.move(fromOffsets: source, toOffset: destination)
    }

    public func customAlias(forAppID appID: String) -> String? {
        let value = customAppAliases[appID]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty == false) ? value : nil
    }

    public func setCustomAlias(_ alias: String?, forAppID appID: String) {
        let trimmed = alias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            customAppAliases.removeValue(forKey: appID)
        } else {
            customAppAliases[appID] = trimmed
        }
    }

    // MARK: - Virtual Display DPI Memory (Per-App & Global Default)

    public static func appDPIKey(packageName: String, userId: Int) -> String {
        userId == 0 ? packageName : "\(packageName)#u\(userId)"
    }

    public func customDPI(forPackage packageName: String, userId: Int = 0) -> Int? {
        let key = Self.appDPIKey(packageName: packageName, userId: userId)
        if let specific = perAppVirtualDisplayDPIs[key], (120...640).contains(specific) {
            return specific
        }
        if userId != 0, let base = perAppVirtualDisplayDPIs[packageName], (120...640).contains(base) {
            return base
        }
        return nil
    }

    public func setCustomDPI(_ dpi: Int?, forPackage packageName: String, userId: Int = 0) {
        let key = Self.appDPIKey(packageName: packageName, userId: userId)
        if let dpi, (120...640).contains(dpi) {
            perAppVirtualDisplayDPIs[key] = dpi
        } else {
            perAppVirtualDisplayDPIs.removeValue(forKey: key)
        }
    }

    /// Resolves the effective DPI override for a virtual app window:
    /// 1) Per-app remembered DPI -> 2) Global default DPI -> 3) nil (Auto tablet/phone density).
    public func resolvedPreferredDPI(forPackage packageName: String, userId: Int = 0) -> Int? {
        if let perApp = customDPI(forPackage: packageName, userId: userId) {
            return perApp
        }
        if (120...640).contains(defaultVirtualDisplayDPI) {
            return defaultVirtualDisplayDPI
        }
        return nil
    }

    public func setGlobalDefaultDPI(_ dpi: Int?) {
        if let dpi, (120...640).contains(dpi) {
            defaultVirtualDisplayDPI = dpi
        } else {
            defaultVirtualDisplayDPI = 0
        }
    }

    public func resetFloatingControlsToDefault() {
        primaryFloatingControls = FloatingControlItem.defaultPrimaryItems
        floatingExpandDirection = .horizontal
    }

    public func loadFloatingPositionRatio() -> CGPoint {
        if defaults.object(forKey: Keys.floatingPosRatioX) != nil,
           defaults.object(forKey: Keys.floatingPosRatioY) != nil {
            let x = CGFloat(defaults.double(forKey: Keys.floatingPosRatioX))
            let y = CGFloat(defaults.double(forKey: Keys.floatingPosRatioY))
            return CGPoint(x: max(0.02, min(0.98, x)), y: max(0.04, min(0.96, y)))
        }
        // Default: compact handle tucked neatly near bottom-right corner (non-intrusive)
        return CGPoint(x: 0.92, y: 0.86)
    }

    public func saveFloatingPositionRatio(_ ratio: CGPoint) {
        defaults.set(Double(max(0.02, min(0.98, ratio.x))), forKey: Keys.floatingPosRatioX)
        defaults.set(Double(max(0.04, min(0.96, ratio.y))), forKey: Keys.floatingPosRatioY)
    }

    // MARK: - Per-Device Desktop Mode Blocklist Persistence

    public static func normalizedDesktopModeDeviceKey(
        canonicalDeviceKey: String?,
        sessionID: UUID? = nil,
        host: String? = nil
    ) -> String? {
        if let canonical = canonicalDeviceKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !canonical.isEmpty {
            return canonical
        }
        if let sessionID {
            return "session:\(sessionID.uuidString.lowercased())"
        }
        if let host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !host.isEmpty {
            return "host:\(host)"
        }
        return nil
    }

    public func desktopModeBlockedRecord(forDeviceKey key: String?) -> DesktopModeBlockedRecord? {
        guard let normalized = key?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return nil
        }
        return desktopModeBlockedDevices[normalized]
    }

    public func isDesktopModeBlocked(forDeviceKey key: String?) -> Bool {
        desktopModeBlockedRecord(forDeviceKey: key) != nil
    }

    public func recordDesktopModeBlocked(
        forDeviceKey key: String?,
        reason: String,
        osVersion: String? = nil,
        date: Date = Date()
    ) {
        guard let normalized = key?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return
        }
        let compactReason = reason
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let clippedReason = compactReason.count > 180
            ? String(compactReason.prefix(180)) + "…"
            : compactReason
        desktopModeBlockedDevices[normalized] = DesktopModeBlockedRecord(
            blockedAt: date,
            reason: clippedReason.isEmpty ? "SafeActivityOptions / ROM launch block" : clippedReason,
            osVersion: osVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    public func clearDesktopModeBlocked(forDeviceKey key: String?) {
        guard let normalized = key?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return
        }
        desktopModeBlockedDevices.removeValue(forKey: normalized)
    }

    public func clearAllDesktopModeBlockedRecords() {
        guard !desktopModeBlockedDevices.isEmpty else { return }
        desktopModeBlockedDevices.removeAll()
    }
}

// MARK: - 4. Android 17+ Desktop Mode Compatibility Advisor

public struct DesktopModeBlockedRecord: Codable, Equatable {
    public let blockedAt: Date
    public let reason: String
    public let osVersion: String?

    public init(blockedAt: Date, reason: String, osVersion: String? = nil) {
        self.blockedAt = blockedAt
        self.reason = reason
        self.osVersion = osVersion
    }
}

public enum DesktopModeOEMFamily: String, Equatable, CaseIterable {
    case colorOS = "coloros"
    case hyperOS = "hyperos"
    case originOS = "originos"
    case magicOS = "magicos"
    case otherRestrictiveOEM = "other_restrictive_oem"
    case oneUI = "oneui"
    case aospPixel = "aosp_pixel"
    case other = "other"

    public var isRestrictiveCustomROM: Bool {
        switch self {
        case .colorOS, .hyperOS, .originOS, .magicOS, .otherRestrictiveOEM:
            return true
        case .oneUI, .aospPixel, .other:
            return false
        }
    }

    public var localizedDisplayName: String {
        switch self {
        case .colorOS:
            return NSLocalizedString("OPPO / OnePlus / Realme (ColorOS)", comment: "OEM ROM family: ColorOS")
        case .hyperOS:
            return NSLocalizedString("Xiaomi / Redmi / POCO (HyperOS / MIUI)", comment: "OEM ROM family: HyperOS")
        case .originOS:
            return NSLocalizedString("vivo / iQOO (OriginOS)", comment: "OEM ROM family: OriginOS")
        case .magicOS:
            return NSLocalizedString("Honor / Huawei (MagicOS / HarmonyOS)", comment: "OEM ROM family: MagicOS")
        case .otherRestrictiveOEM:
            return NSLocalizedString("Custom Android ROM", comment: "OEM ROM family: Other restrictive custom ROM")
        case .oneUI:
            return NSLocalizedString("Samsung (One UI)", comment: "OEM ROM family: One UI")
        case .aospPixel:
            return NSLocalizedString("Google Pixel / AOSP", comment: "OEM ROM family: Pixel / AOSP")
        case .other:
            return NSLocalizedString("Android Device", comment: "OEM ROM family: Other")
        }
    }
}

public enum DesktopModeRecommendationLevel: String, Equatable {
    case unsupportedOS
    case blockedOnDevice
    case cautionOEM
    case recommended
    case unknownOS

    public var shouldSkipDesktopModeAtRuntime: Bool {
        switch self {
        case .unsupportedOS, .blockedOnDevice:
            return true
        case .cautionOEM, .recommended, .unknownOS:
            return false
        }
    }
}

public struct DesktopModeImpactItem: Identifiable, Equatable {
    public let id: String
    public let isPositive: Bool
    public let text: String

    public init(id: String, isPositive: Bool, text: String) {
        self.id = id
        self.isPositive = isPositive
        self.text = text
    }
}

public struct DesktopModeAdvice: Equatable {
    public let level: DesktopModeRecommendationLevel
    public let androidMajorVersion: Int?
    public let oemFamily: DesktopModeOEMFamily
    public let badgeTitle: String
    public let summary: String
    public let impacts: [DesktopModeImpactItem]
    public let blockedRecord: DesktopModeBlockedRecord?

    public var isBlockedRecordActive: Bool {
        blockedRecord != nil
    }

    public var shouldSkipDesktopModeAtRuntime: Bool {
        level.shouldSkipDesktopModeAtRuntime
    }
}

public enum DesktopModeCompatibilityAdvisor {
    public static let minimumSupportedAndroidMajorVersion = 17

    /// Extracts the major Android OS version number from values such as:
    /// `"14"`, `"15"`, `"16"`, `"17"`, `"17.0"`, `"17.1.2"`, `"17 Beta"`, `"Android 17"`, `"Android 16 QPR1"`.
    public static func parseAndroidMajorVersion(from rawOSVersion: String?) -> Int? {
        guard let raw = rawOSVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased()
        if lower == "unknown" || lower == "n/a" || lower == "null" {
            return nil
        }

        // First handle explicit API / SDK strings if present (e.g. "API 37" -> Android 17).
        if let apiRegex = try? NSRegularExpression(pattern: #"\b(?:api|sdk)\s*[:=]?\s*(\d{2})\b"#, options: .caseInsensitive),
           let match = apiRegex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let range = Range(match.range(at: 1), in: raw),
           let apiLevel = Int(raw[range]),
           apiLevel >= 30 {
            return apiLevel - 20
        }

        // Extract the leading Android version number (e.g. "17", "17.0", "17 Beta 2", "Android 16").
        let pattern = #"(?:^|android\s*)(\d{1,2})(?:\.\d+|\b)"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
           let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let range = Range(match.range(at: 1), in: raw),
           let major = Int(raw[range]),
           (5...40).contains(major) {
            return major
        }
        return nil
    }

    /// Identifies the Android OEM ROM family from device metadata.
    public static func detectOEMFamily(
        manufacturer: String?,
        brand: String? = nil,
        model: String? = nil,
        marketName: String? = nil
    ) -> DesktopModeOEMFamily {
        let combined = [manufacturer, brand, model, marketName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !combined.isEmpty else { return .other }

        let colorOSKeywords = ["oppo", "oneplus", "realme", "oplus", "coloros", "oxygenos", "一加", "真我"]
        if colorOSKeywords.contains(where: { combined.contains($0) }) {
            return .colorOS
        }

        let hyperOSKeywords = ["xiaomi", "redmi", "poco", "blackshark", "miui", "hyperos", "小米", "红米"]
        if hyperOSKeywords.contains(where: { combined.contains($0) }) {
            return .hyperOS
        }

        let originOSKeywords = ["vivo", "iqoo", "originos", "funtouch"]
        if originOSKeywords.contains(where: { combined.contains($0) }) {
            return .originOS
        }

        let magicOSKeywords = ["honor", "huawei", "magicos", "harmonyos", "emui", "荣耀", "华为"]
        if magicOSKeywords.contains(where: { combined.contains($0) }) {
            return .magicOS
        }

        let samsungKeywords = ["samsung", "galaxy", "one ui", "oneui", "三星"]
        if samsungKeywords.contains(where: { combined.contains($0) }) {
            return .oneUI
        }

        let aospKeywords = ["google", "pixel", "aosp", "nothing", "sony", "motorola", "fairphone"]
        if aospKeywords.contains(where: { combined.contains($0) }) {
            return .aospPixel
        }

        // Additional custom Chinese ROMs known for stricter background/window permission guards.
        let extraRestrictive = ["meizu", "flyme", "nubia", "redmagic", "zte", "魅族", "努比亚"]
        if extraRestrictive.contains(where: { combined.contains($0) }) {
            return .otherRestrictiveOEM
        }

        return .other
    }

    public static func isKnownRestrictiveOEM(
        manufacturer: String?,
        brand: String? = nil,
        model: String? = nil,
        marketName: String? = nil
    ) -> Bool {
        detectOEMFamily(
            manufacturer: manufacturer,
            brand: brand,
            model: model,
            marketName: marketName
        ).isRestrictiveCustomROM
    }

    public static func evaluate(
        osVersion: String?,
        manufacturer: String?,
        brand: String? = nil,
        model: String? = nil,
        marketName: String? = nil,
        blockedRecord: DesktopModeBlockedRecord?
    ) -> DesktopModeAdvice {
        let major = parseAndroidMajorVersion(from: osVersion)
        let oemFamily = detectOEMFamily(
            manufacturer: manufacturer,
            brand: brand,
            model: model,
            marketName: marketName
        )

        // Case 1: Explicitly detected Android < 17 -> strictly unsupported regardless of stale cache.
        if let major, major < minimumSupportedAndroidMajorVersion {
            return DesktopModeAdvice(
                level: .unsupportedOS,
                androidMajorVersion: major,
                oemFamily: oemFamily,
                badgeTitle: String(
                    format: NSLocalizedString("Not Recommended · Android %d Unsupported", comment: "Desktop mode badge: OS below 17"),
                    major
                ),
                summary: String(
                    format: NSLocalizedString("This device runs Android %d. Native desktop mode requires Android 17 (API 37) or later; standard virtual display mode is faster and cleaner here.", comment: "Desktop mode summary: OS below 17"),
                    major
                ),
                impacts: [
                    DesktopModeImpactItem(
                        id: "unsupported_ignored",
                        isPositive: false,
                        text: NSLocalizedString("scrcpy-server v5.2 ignores vd_desktop_mode below Android 17, so turning it on grants no desktop window features.", comment: "Impact: ignored below Android 17")
                    ),
                    DesktopModeImpactItem(
                        id: "unsupported_decor_space",
                        isPositive: false,
                        text: NSLocalizedString("Requires enabling System Decorations, which occupies screen area with top/bottom system bars for no benefit.", comment: "Impact: wastes space below Android 17")
                    )
                ],
                blockedRecord: blockedRecord
            )
        }

        // Case 2: This device previously hit a ROM launch block under desktop mode.
        if let blockedRecord {
            return DesktopModeAdvice(
                level: .blockedOnDevice,
                androidMajorVersion: major,
                oemFamily: oemFamily,
                badgeTitle: NSLocalizedString("Not Recommended · Blocked on This Device", comment: "Desktop mode badge: blocked on device"),
                summary: NSLocalizedString("This device's ROM previously blocked direct app launches under Desktop Mode. Compatible mode is now used automatically to avoid repeated fallback restarts.", comment: "Desktop mode summary: blocked on device"),
                impacts: [
                    DesktopModeImpactItem(
                        id: "blocked_rom_guard",
                        isPositive: false,
                        text: NSLocalizedString("SafeActivityOptions or OEM permission guards rejected launching apps in desktop mode, causing a 2–3s fallback restart each time.", comment: "Impact: ROM guard rejected launch")
                    ),
                    DesktopModeImpactItem(
                        id: "blocked_auto_bypass",
                        isPositive: true,
                        text: NSLocalizedString("Auto-bypass is active for this device. After updating Android Developer Options and rebooting, tap \"Clear Block Record & Retest\" below.", comment: "Impact: auto bypass and retest")
                    )
                ],
                blockedRecord: blockedRecord
            )
        }

        // Case 3 & 4: Confirmed Android 17+
        if let major, major >= minimumSupportedAndroidMajorVersion {
            if oemFamily.isRestrictiveCustomROM {
                return DesktopModeAdvice(
                    level: .cautionOEM,
                    androidMajorVersion: major,
                    oemFamily: oemFamily,
                    badgeTitle: String(
                        format: NSLocalizedString("Use with Caution · Android %d (OEM Experimental)", comment: "Desktop mode badge: caution OEM Android 17+"),
                        major
                    ),
                    summary: String(
                        format: NSLocalizedString("Detected %@ on Android %d. Desktop mode is supported at the OS level, but custom OEM ROMs often enforce extra Developer Options permissions.", comment: "Desktop mode summary: caution OEM"),
                        oemFamily.localizedDisplayName,
                        major
                    ),
                    impacts: [
                        DesktopModeImpactItem(
                            id: "oem_positive_freeform",
                            isPositive: true,
                            text: NSLocalizedString("Enables native Android 17 freeform resizing, window title bars, and desktop content-mode switching.", comment: "Impact: positive freeform")
                        ),
                        DesktopModeImpactItem(
                            id: "oem_risk_permissions",
                            isPositive: false,
                            text: NSLocalizedString("Usually requires \"USB Debugging (Security Settings)\", \"Disable Permission Monitoring\", and \"Enable Freeform Windows\" — otherwise launches trigger a 1–2s fallback restart.", comment: "Impact: OEM permission risk")
                        )
                    ],
                    blockedRecord: nil
                )
            }

            return DesktopModeAdvice(
                level: .recommended,
                androidMajorVersion: major,
                oemFamily: oemFamily,
                badgeTitle: String(
                    format: NSLocalizedString("Supported · Android %d", comment: "Desktop mode badge: supported Android 17+"),
                    major
                ),
                summary: String(
                    format: NSLocalizedString("Detected Android %d. You can enable Desktop Mode on demand for native freeform windows and desktop window controls.", comment: "Desktop mode summary: supported"),
                    major
                ),
                impacts: [
                    DesktopModeImpactItem(
                        id: "rec_positive_native",
                        isPositive: true,
                        text: NSLocalizedString("Unlocks native freeform resizing, system window title bars, and desktop multitasking interaction.", comment: "Impact: native freeform positive")
                    ),
                    DesktopModeImpactItem(
                        id: "rec_cost_chrome",
                        isPositive: false,
                        text: NSLocalizedString("System decorations use a small portion of screen area, and a few portrait-locked or non-resizable apps will still fall back to compatible mode.", comment: "Impact: chrome cost")
                    )
                ],
                blockedRecord: nil
            )
        }

        // Case 5: OS version unknown / no device selected yet
        return DesktopModeAdvice(
            level: .unknownOS,
            androidMajorVersion: nil,
            oemFamily: oemFamily,
            badgeTitle: NSLocalizedString("Requires Android 17+ · Off Recommended", comment: "Desktop mode badge: unknown OS"),
            summary: NSLocalizedString("Android OS version has not been detected for this device yet. Connect once to detect the OS version before enabling Desktop Mode.", comment: "Desktop mode summary: unknown OS"),
            impacts: [
                DesktopModeImpactItem(
                    id: "unknown_default_fast",
                    isPositive: true,
                    text: NSLocalizedString("Keeping this off guarantees the fastest window startup and maximum compatibility across all Android versions.", comment: "Impact: keep off fast and compatible")
                ),
                DesktopModeImpactItem(
                    id: "unknown_requirement",
                    isPositive: false,
                    text: NSLocalizedString("Only Android 17 (API 37+) supports vd_desktop_mode; older versions ignore it while still rendering system bars.", comment: "Impact: Android 17 requirement")
                )
            ],
            blockedRecord: nil
        )
    }

    internal static func evaluate(
        identity: DeviceIdentity?,
        blockedRecord: DesktopModeBlockedRecord?
    ) -> DesktopModeAdvice {
        evaluate(
            osVersion: identity?.osVersion,
            manufacturer: identity?.resolvedManufacturer ?? identity?.manufacturer ?? identity?.rawManufacturer,
            brand: identity?.brand,
            model: identity?.model,
            marketName: identity?.marketName,
            blockedRecord: blockedRecord
        )
    }
}
