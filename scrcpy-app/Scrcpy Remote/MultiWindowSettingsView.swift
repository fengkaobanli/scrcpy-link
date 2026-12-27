//
//  MultiWindowSettingsView.swift
//  Scrcpy Remote
//
//  Settings screen for customizing:
//  1. Android App Launcher layout, grid density, sort order, cloned/multi-user visibility,
//     package subtitles, and cached app icons.
//  2. Multi-Window Floating Control Overlay: horizontal vs. vertical expansion and
//     customizing which controls appear on Level 1 vs. folded Level 2.
//

import SwiftUI

public struct MultiWindowAndLauncherSettingsView: View {
    @ObservedObject private var prefs = MultiWindowPreferencesStore.shared
    @ObservedObject private var iconCache = AndroidAppIconCache.shared
    @State private var cachedIconCount: Int = AndroidAppIconCache.shared.cachedDiskIconCount()
    @State private var showClearedAlert: Bool = false
    @State private var selectedEcoSessionID: UUID? = nil
    @State private var ecosystemReport: AndroidEcosystemStatusReport? = nil
    @State private var isCheckingEcosystem: Bool = false
    @State private var isStartingCompanion: Bool = false
    @State private var isGrantingNotification: Bool = false
    @State private var isGrantingPostNotifications: Bool = false
    @State private var isGrantingBatteryWhitelist: Bool = false
    @State private var isTogglingRemoteCam: Bool = false
    @State private var isUninstallingLegacy: Bool = false
    @State private var ecosystemActionNote: String? = nil
    @State private var ecosystemActionDetail: String? = nil
    @State private var ecosystemActionIsError: Bool = false
    @State private var showUninstallLegacyConfirm: Bool = false
    @State private var pendingUninstallSession: ScrcpySessionModel? = nil
    @State private var pendingUninstallPackages: [String] = []
    @State private var showDesktopModeGuide: Bool = false

    private var isEcosystemBusy: Bool {
        isCheckingEcosystem
            || isStartingCompanion
            || isGrantingNotification
            || isGrantingPostNotifications
            || isGrantingBatteryWhitelist
            || isTogglingRemoteCam
            || isUninstallingLegacy
    }

    private var savedADBSessions: [ScrcpySessionModel] {
        SessionManager.shared.loadSessions().filter { $0.deviceType == .adb }
    }

    private var activeCompatibilityTargetSession: ScrcpySessionModel? {
        let sessions = savedADBSessions
        if let selected = selectedEcoSessionID,
           let matched = sessions.first(where: { $0.id == selected }) {
            return matched
        }
        if let activeWindowSessionID = NativeVirtualAppWindowTracker.shared.orderedRecords.first?.payload.sessionID,
           let matched = sessions.first(where: { $0.id == activeWindowSessionID }) {
            return matched
        }
        return sessions.first
    }

    private func desktopModeDeviceKey(for session: ScrcpySessionModel?) -> String? {
        guard let session else { return nil }
        return MultiWindowPreferencesStore.normalizedDesktopModeDeviceKey(
            canonicalDeviceKey: session.effectiveCanonicalDeviceKey,
            sessionID: session.id,
            host: session.hostReal
        )
    }

    private func desktopModeAdvice(for session: ScrcpySessionModel?) -> DesktopModeAdvice {
        let key = desktopModeDeviceKey(for: session)
        let blocked = prefs.desktopModeBlockedRecord(forDeviceKey: key)
        return DesktopModeCompatibilityAdvisor.evaluate(
            identity: session?.deviceIdentity,
            blockedRecord: blocked
        )
    }

    public init() {}

    public var body: some View {
        Form {
            // MARK: - App List Arrangement
            Section(
                header: Text("App List Arrangement"),
                footer: Text("Customize how Android apps and cloned/multi-user profiles are displayed and sorted.")
            ) {
                Picker("Layout Style", selection: $prefs.launcherLayoutStyle) {
                    ForEach(AppLauncherLayoutStyle.allCases) { style in
                        Text(style.localizedTitle).tag(style)
                    }
                }

                if prefs.launcherLayoutStyle == .grid {
                    Picker("Grid Density", selection: $prefs.launcherGridDensity) {
                        ForEach(AppLauncherGridDensity.allCases) { density in
                            Text(density.localizedTitle).tag(density)
                        }
                    }
                }

                Picker("Sort Order", selection: $prefs.launcherSortOrder) {
                    ForEach(AppLauncherSortOrder.allCases) { order in
                        Text(order.localizedTitle).tag(order)
                    }
                }

                Toggle("Show Cloned / Multi-User Apps", isOn: $prefs.showClonedUsers)

                Toggle("Show System Apps by Default", isOn: $prefs.showSystemAppsByDefault)

                Toggle("Show Package Name Subtitle", isOn: $prefs.showPackageSubtitle)

                Picker("App Icon Source", selection: $prefs.iconSourceMode) {
                    ForEach(AppIconSourceMode.allCases) { mode in
                        Text(mode.localizedTitle).tag(mode)
                    }
                }

                if prefs.iconSourceMode == .customIconPack && !iconCache.discoveredIconPacks.isEmpty {
                    Picker("Icon Pack", selection: $prefs.selectedIconPackPackage) {
                        ForEach(iconCache.discoveredIconPacks) { pack in
                            Text(pack.displayName).tag(pack.packageName)
                        }
                    }
                } else if let activePack = iconCache.activeIconPackName, prefs.iconSourceMode != .originalAppIcons {
                    HStack {
                        Text("Active Icon Pack")
                        Spacer()
                        Text(activePack)
                            .foregroundColor(.purple)
                            .font(.subheadline.weight(.medium))
                    }
                }

                HStack(alignment: .top, spacing: 8) {
                    Text("Companion Engine")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(
                        iconCache.helperDiagnosticSummary.isEmpty
                            ? NSLocalizedString("Ready (connects on app list refresh)", comment: "Companion engine idle state")
                            : iconCache.helperDiagnosticSummary
                    )
                    .font(.caption2.monospaced())
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(3)
                }

                Button {
                    AndroidAppIconCache.shared.clearAllCachedIcons()
                    cachedIconCount = AndroidAppIconCache.shared.cachedDiskIconCount()
                    showClearedAlert = true
                } label: {
                    HStack {
                        Label("Clear App Icon Cache", systemImage: "trash")
                            .foregroundColor(.primary)
                        Spacer()
                        Text("\(cachedIconCount)")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                }
            }

            // MARK: - Multi-Window Audio & Unlock
            Section(
                header: Text(NSLocalizedString("Multi-Window Audio & Unlock", comment: "Multi-window audio and unlock section header")),
                footer: Text(NSLocalizedString("Multi-app windows share one audio stream per Android device. Phone speaker coexistence requires Android 13+ playback capture. Pre-launch unlock check pops a compact main-screen window only when the phone is locked.", comment: "Multi-window audio and unlock section footer"))
            ) {
                Toggle(
                    NSLocalizedString("Auto-Enable Audio on Multi-App Launch", comment: "Auto-enable multi-app audio toggle"),
                    isOn: $prefs.autoEnableMultiWindowAudio
                )

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(
                        NSLocalizedString("Keep Audio Playing on Phone (Android 13+)", comment: "Multi-app audio duplicate to phone toggle"),
                        isOn: $prefs.multiWindowAudioDuplicateToPhone
                    )
                    Text(NSLocalizedString("Uses audio_source=playback with audio_dup=true so sound plays on both iPad/iPhone and Android. Changes restart active multi-app audio immediately.", comment: "Duplicate audio to phone explanation"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Toggle(
                    NSLocalizedString("Check Device Lock Before Opening Multi-App", comment: "Check lockscreen before launch toggle"),
                    isOn: $prefs.checkDeviceUnlockBeforeLaunch
                )
            }

            // MARK: - Multi-Window Keyboard & Input
            Section(
                header: Text(NSLocalizedString("Multi-Window Keyboard & Input", comment: "Multi-window keyboard section header")),
                footer: Text(NSLocalizedString("Use your iPad or iPhone system keyboard (including Chinese Pinyin, handwriting, and dictation) directly inside virtual windows. Changing the Android soft keyboard policy takes effect on newly opened or reconnected windows.", comment: "Multi-window keyboard section footer"))
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(
                        NSLocalizedString("Hide Android Soft Keyboard in Virtual Windows", comment: "Hide Android soft keyboard toggle"),
                        isOn: $prefs.hideAndroidSoftKeyboard
                    )
                    Text(NSLocalizedString("Uses display_ime_policy=hide (Android 12+) to suppress Android's on-screen keyboard only inside virtual windows without affecting your phone's main screen. Turn off to fall back to display_ime_policy=local.", comment: "Hide Android soft keyboard explanation"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(
                        NSLocalizedString("Auto-Show Local Keyboard on Input Focus", comment: "Auto show local keyboard toggle"),
                        isOn: $prefs.autoShowLocalKeyboard
                    )
                    Text(NSLocalizedString("Automatically raises your iPad/iPhone keyboard when tapping an Android text field inside a virtual window and dismisses it when tapping away. You can always tap the keyboard button in the floating bar to toggle manually, or long-press it for the multi-line text composer.", comment: "Auto show local keyboard explanation"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // MARK: - Virtual Display Compatibility (scrcpy v5.2)
            Section(
                header: Text(NSLocalizedString("Virtual Display Compatibility (v5.2)", comment: "VD compat section header")),
                footer: Text(NSLocalizedString("Native matches your iPad's full pixel resolution (up to 2880px). If running 3+ windows at once stalls or hits encoder limits, lower the cap to 1280px or 1920px.", comment: "VD compat section footer"))
            ) {
                Picker(NSLocalizedString("Resolution Cap", comment: "VD resolution cap picker"), selection: $prefs.virtualDisplayResolutionCap) {
                    ForEach(VirtualDisplayResolutionCap.allCases) { cap in
                        Text(cap.localizedTitle).tag(cap)
                    }
                }
                Toggle(NSLocalizedString("Dynamic Flex Display", comment: "Flex display toggle"), isOn: $prefs.vdFlexDisplayEnabled)
                Toggle(NSLocalizedString("Ignore Encoder Size Constraints", comment: "Ignore encoder constraints toggle"), isOn: $prefs.vdIgnoreEncoderConstraints)

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(NSLocalizedString("Show System Decorations", comment: "VD system decorations toggle"), isOn: $prefs.vdSystemDecorations)
                    Text(NSLocalizedString("Draws Android's status bar, navigation bar, and window title bar inside the virtual display (required prerequisite for Desktop Mode).", comment: "VD system decorations explanation"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(NSLocalizedString("Android 17+ Desktop Mode", comment: "VD desktop mode toggle"), isOn: $prefs.vdDesktopMode)
                        .disabled(!prefs.vdSystemDecorations)
                    Text(NSLocalizedString("Injects Android 17 (API 37+) desktop mode & ALLOWS_CONTENT_MODE_SWITCH flags for freeform window resizing, desktop taskbar, and native desktop interaction.", comment: "VD desktop mode explanation"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !prefs.vdSystemDecorations {
                        Text(NSLocalizedString("Enable \"Show System Decorations\" above first (required by scrcpy v5.2).", comment: "Why desktop mode is disabled"))
                            .font(.caption2)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                let compatTarget = activeCompatibilityTargetSession
                let compatDeviceKey = desktopModeDeviceKey(for: compatTarget)
                let compatAdvice = desktopModeAdvice(for: compatTarget)

                desktopModeCompatibilityCard(
                    target: compatTarget,
                    advice: compatAdvice,
                    availableSessions: savedADBSessions
                )

                if compatAdvice.isBlockedRecordActive {
                    Button {
                        ScrcpyHaptics.mediumImpact()
                        prefs.clearDesktopModeBlocked(forDeviceKey: compatDeviceKey)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.counterclockwise.circle.fill")
                                .foregroundColor(.orange)
                            Text(NSLocalizedString("Clear Block Record & Retest", comment: "Clear desktop mode block record button"))
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(.orange)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                }

                Button {
                    ScrcpyHaptics.lightImpact()
                    showDesktopModeGuide = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "book.pages.fill")
                            .foregroundColor(.accentColor)
                        Text(NSLocalizedString("How to Enable Correctly (Full Guide)", comment: "Open desktop mode setup guide button"))
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.accentColor)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)

                Toggle(NSLocalizedString("Destroy App Task on Close", comment: "VD destroy content toggle"), isOn: $prefs.vdDestroyContentOnClose)

                Button {
                    ScrcpyHaptics.lightImpact()
                    prefs.resetVirtualDisplayCompatToDefault()
                } label: {
                    Text(NSLocalizedString("Restore Recommended Defaults", comment: "Reset VD compat defaults"))
                }
            }

            // MARK: - Unified Android Companion & Remote Cam (Scrcpy Link Companion v1.2.1+)
            Section(
                header: Text(NSLocalizedString("Scrcpy Link Companion (Android)", comment: "Unified Scrcpy Link Companion section header")),
                footer: Text(NSLocalizedString("Install Scrcpy Link Companion v1.2.1+ (scrcpy-link-companion-release.apk) on Android for root-free Companion sync, remote permission setup, and one-tap Remote Camera & Haptics control.", comment: "Unified Scrcpy Link Companion section footer"))
            ) {
                let adbSessions = savedADBSessions
                if adbSessions.isEmpty {
                    Text(NSLocalizedString("Save an ADB device first to inspect Scrcpy Link Companion status.", comment: "No saved ADB device hint"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    let activeTarget = adbSessions.first(where: { $0.id == (selectedEcoSessionID ?? adbSessions.first?.id) })

                    Picker(NSLocalizedString("Target Device", comment: "Ecosystem check target device"), selection: Binding(
                        get: { selectedEcoSessionID ?? adbSessions.first?.id },
                        set: { newID in
                            if selectedEcoSessionID != newID {
                                selectedEcoSessionID = newID
                                ecosystemReport = nil
                                ecosystemActionNote = nil
                                ecosystemActionDetail = nil
                                ecosystemActionIsError = false
                            }
                        }
                    )) {
                        ForEach(adbSessions, id: \.id) { s in
                            Text("\(s.displayTitle) (\(s.hostReal):\(s.port))").tag(Optional(s.id))
                        }
                    }

                    if let target = activeTarget {
                        unifiedScrcpyCamRows(report: ecosystemReport, target: target)
                    }
                }
            }

            // MARK: - Floating Control Overlay Direction
            Section(
                header: Text("Floating Control Window"),
                footer: Text("Choose whether the multi-window floating bar expands horizontally or vertically, and whether live bitrate and latency telemetry appear.")
            ) {
                Picker("Expand Direction", selection: $prefs.floatingExpandDirection) {
                    ForEach(FloatingMenuExpandDirection.allCases) { direction in
                        Label(direction.localizedTitle, systemImage: direction.symbolName)
                            .tag(direction)
                    }
                }
                Toggle(NSLocalizedString("Show Live Bitrate & Latency", comment: "Live telemetry toggle"), isOn: $prefs.showLiveTelemetryInFloatingBar)
            }

            // MARK: - Level 1 Primary Controls (Customizable & Reorderable)
            Section(
                header: Text("Level 1 Quick Controls"),
                footer: Text("These buttons appear directly on the first level of the floating bar. Tap arrows to reorder or remove items to move them into the folded Level 2 drawer.")
            ) {
                ForEach(Array(prefs.primaryFloatingControls.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 12) {
                        Image(systemName: item.symbolName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.accentColor)
                            .frame(width: 24)

                        Text(item.localizedTitle)
                            .font(.body)

                        Spacer()

                        if index > 0 {
                            Button {
                                ScrcpyHaptics.selectionChanged()
                                prefs.movePrimaryItems(from: IndexSet(integer: index), to: index - 1)
                            } label: {
                                Image(systemName: "arrow.up.circle")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }

                        if index < prefs.primaryFloatingControls.count - 1 {
                            Button {
                                ScrcpyHaptics.selectionChanged()
                                prefs.movePrimaryItems(from: IndexSet(integer: index), to: index + 2)
                            } label: {
                                Image(systemName: "arrow.down.circle")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            ScrcpyHaptics.lightImpact()
                            prefs.setPrimary(item, enabled: false)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundColor(prefs.primaryFloatingControls.count > 1 ? .red : .gray.opacity(0.4))
                        }
                        .buttonStyle(.plain)
                        .disabled(prefs.primaryFloatingControls.count <= 1)
                    }
                }
                .onMove { source, destination in
                    prefs.movePrimaryItems(from: source, to: destination)
                }
            }

            // MARK: - Level 2 Folded Controls
            if !prefs.secondaryFloatingControls.isEmpty {
                Section(
                    header: Text("Level 2 Folded Controls"),
                    footer: Text("These controls live inside the collapsible second-level drawer. Tap + to promote any control to Level 1.")
                ) {
                    ForEach(prefs.secondaryFloatingControls) { item in
                        HStack(spacing: 12) {
                            Image(systemName: item.symbolName)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.secondary)
                                .frame(width: 24)

                            Text(item.localizedTitle)
                                .font(.body)
                                .foregroundColor(.primary)

                            Spacer()

                            Button {
                                ScrcpyHaptics.lightImpact()
                                prefs.setPrimary(item, enabled: true)
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundColor(.green)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Section {
                Button(role: .destructive) {
                    ScrcpyHaptics.lightImpact()
                    prefs.resetFloatingControlsToDefault()
                } label: {
                    HStack {
                        Spacer()
                        Text("Reset Floating Controls to Default")
                        Spacer()
                    }
                }
            }
        }
        .navigationTitle("App List & Floating Controls")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            cachedIconCount = AndroidAppIconCache.shared.cachedDiskIconCount()
        }
        .alert("Icon Cache Cleared", isPresented: $showClearedAlert) {
            Button("OK") {}
        } message: {
            Text("Cached Android app icons have been cleared and will reload automatically next time you open an app list.")
        }
        .alert(NSLocalizedString("Uninstall Legacy Companion?", comment: "Uninstall legacy companion alert title"), isPresented: $showUninstallLegacyConfirm) {
            Button(NSLocalizedString("Cancel", comment: "Cancel button"), role: .cancel) {
                pendingUninstallSession = nil
                pendingUninstallPackages = []
            }
            Button(NSLocalizedString("Uninstall Legacy App", comment: "Confirm uninstall legacy companion"), role: .destructive) {
                if let session = pendingUninstallSession {
                    let packages = pendingUninstallPackages
                    pendingUninstallSession = nil
                    pendingUninstallPackages = []
                    uninstallLegacyPackages(packages, for: session)
                }
            }
        } message: {
            Text(String(
                format: NSLocalizedString("Scrcpy Link Companion v1.2.1+ already includes both Companion and Remote Camera features. Removing legacy package(s) (%@) prevents scrcpy_companion socket and TCP 19527 port conflicts.", comment: "Uninstall legacy companion packages message"),
                pendingUninstallPackages.joined(separator: ", ")
            ))
        }
        .sheet(isPresented: $showDesktopModeGuide) {
            let target = activeCompatibilityTargetSession
            let targetKey = desktopModeDeviceKey(for: target)
            DesktopModeGuideSheet(
                deviceDisplayName: target?.displayTitle,
                osVersion: target?.deviceIdentity?.osVersion,
                advice: desktopModeAdvice(for: target),
                onClearBlockedRecord: targetKey == nil ? nil : {
                    prefs.clearDesktopModeBlocked(forDeviceKey: targetKey)
                }
            )
        }
    }

    private func desktopModeBadgeColor(for level: DesktopModeRecommendationLevel) -> Color {
        switch level {
        case .recommended: return .green
        case .cautionOEM: return .orange
        case .blockedOnDevice: return .orange
        case .unsupportedOS: return .red
        case .unknownOS: return .secondary
        }
    }

    @ViewBuilder
    private func desktopModeCompatibilityCard(
        target: ScrcpySessionModel?,
        advice: DesktopModeAdvice,
        availableSessions: [ScrcpySessionModel]
    ) -> some View {
        let tint = desktopModeBadgeColor(for: advice.level)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text(NSLocalizedString("System Compatibility & Impact", comment: "Desktop mode compatibility card title"))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer(minLength: 4)
                if availableSessions.count > 1, let current = target {
                    Menu {
                        ForEach(availableSessions, id: \.id) { session in
                            Button {
                                selectedEcoSessionID = session.id
                            } label: {
                                if session.id == current.id {
                                    Label(session.displayTitle, systemImage: "checkmark")
                                } else {
                                    Text(session.displayTitle)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(current.displayTitle)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundColor(.accentColor)
                    }
                    .buttonStyle(.borderless)
                } else if let current = target {
                    Text(current.displayTitle)
                        .font(.caption2.weight(.medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(tint)
                    .frame(width: 7, height: 7)
                Text(advice.badgeTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(tint)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(tint.opacity(0.14), in: Capsule())

            Text(advice.summary)
                .font(.caption)
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 5) {
                Text(NSLocalizedString("Effects & Consequences", comment: "Desktop mode impacts heading"))
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)

                ForEach(advice.impacts) { impact in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: impact.isPositive ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundColor(impact.isPositive ? .green : .orange)
                            .padding(.top, 1)
                        Text(impact.text)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.top, 2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.vertical, 2)
    }

    /// Renders each Scrcpy Link Companion control as its own Form row with `.buttonStyle(.borderless)`
    /// so SwiftUI's `Form` never merges or swallows taps across multiple buttons inside a single cell.
    @ViewBuilder
    private func unifiedScrcpyCamRows(report: AndroidEcosystemStatusReport?, target: ScrcpySessionModel) -> some View {
        // Row 1: Unified App Header (v4-B Brand Icon) + Version Badge + Refresh Action
        HStack(alignment: .center, spacing: 10) {
            Image("CompanionCardIcon")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(NSLocalizedString("Scrcpy Link Companion", comment: "Android companion app display name"))
                    .font(.subheadline.weight(.semibold))
                Text(report?.activePackageName ?? AndroidCompanionProtocol.unifiedPackageName)
                    .font(.caption2.monospaced())
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if let report {
                unifiedVersionBadge(for: report)
            }

            Button {
                ScrcpyHaptics.lightImpact()
                checkEcosystemStatus(for: target)
            } label: {
                Group {
                    if isCheckingEcosystem {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .frame(width: 30, height: 28)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.borderless)
            .disabled(isEcosystemBusy)
            .accessibilityLabel(NSLocalizedString("Check Status & Version", comment: "Check companion and cam status"))
        }
        .padding(.vertical, 2)

        if let report {
            // Optional contextual upgrade / install guidance
            if let guidance = installGuidanceMessage(for: report) {
                Text(guidance)
                    .font(.caption2)
                    .foregroundColor(report.needsUnifiedUpgrade ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Row 2: Capability — Companion Service (v3) with dedicated Start spinner
            capabilityStatusRow(
                title: NSLocalizedString("Companion Service", comment: "Capability row: companion service"),
                subtitle: NSLocalizedString("Icons / Clones / Telemetry · scrcpy_companion", comment: "Capability subtitle: companion service"),
                statusText: companionServiceStatusText(for: report),
                statusColor: report.companionService.isRunning
                    ? .green
                    : (report.canLaunchCompanion ? .orange : .secondary)
            ) {
                if !report.companionService.isRunning && report.canLaunchCompanion {
                    Button {
                        ScrcpyHaptics.mediumImpact()
                        startUnifiedCompanion(for: target)
                    } label: {
                        HStack(spacing: 4) {
                            if isStartingCompanion {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(NSLocalizedString("Starting...", comment: "Companion starting button state"))
                                    .font(.caption2.weight(.semibold))
                            } else {
                                Text(NSLocalizedString("Start", comment: "Start companion service button"))
                                    .font(.caption2.weight(.semibold))
                            }
                        }
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.borderless)
                    .disabled(isEcosystemBusy)
                }
            }

            // Row 3: Capability — Notification Permission (Android 13+ POST_NOTIFICATIONS)
            capabilityStatusRow(
                title: NSLocalizedString("Notification Permission", comment: "Capability row: post notifications"),
                subtitle: NSLocalizedString("Android 13+ · Foreground service & alerts", comment: "Capability subtitle: post notifications"),
                statusText: postNotificationsStatusText(for: report),
                statusColor: report.postNotificationsGranted
                    ? .green
                    : (report.app.isInstalled ? .orange : .secondary)
            ) {
                if !report.postNotificationsGranted && report.app.isInstalled {
                    Button {
                        ScrcpyHaptics.lightImpact()
                        grantPostNotifications(for: target)
                    } label: {
                        HStack(spacing: 4) {
                            if isGrantingPostNotifications {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(NSLocalizedString("Granting...", comment: "Granting notification permission state"))
                                    .font(.caption2.weight(.semibold))
                            } else {
                                Text(NSLocalizedString("Grant", comment: "Grant notification access button"))
                                    .font(.caption2.weight(.semibold))
                            }
                        }
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.borderless)
                    .disabled(isEcosystemBusy)
                }
            }

            // Row 4: Capability — Notification Access (NotificationListener)
            capabilityStatusRow(
                title: NSLocalizedString("Notification Sync", comment: "Capability row: notification sync"),
                subtitle: NSLocalizedString("NotificationListener · Live alerts & media", comment: "Capability subtitle: notification sync"),
                statusText: notificationAccessStatusText(for: report),
                statusColor: report.notificationAccessGranted
                    ? .green
                    : (report.app.isInstalled ? .orange : .secondary)
            ) {
                if !report.notificationAccessGranted && report.app.isInstalled {
                    Button {
                        ScrcpyHaptics.lightImpact()
                        grantNotificationAccess(for: target)
                    } label: {
                        HStack(spacing: 4) {
                            if isGrantingNotification {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(NSLocalizedString("Granting...", comment: "Granting notification permission state"))
                                    .font(.caption2.weight(.semibold))
                            } else {
                                Text(NSLocalizedString("Grant", comment: "Grant notification access button"))
                                    .font(.caption2.weight(.semibold))
                            }
                        }
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.borderless)
                    .disabled(isEcosystemBusy)
                }
            }

            // Row 5: Capability — Battery Optimization Whitelist
            capabilityStatusRow(
                title: NSLocalizedString("Battery Optimization", comment: "Capability row: battery optimization whitelist"),
                subtitle: NSLocalizedString("Doze whitelist & background keep-alive", comment: "Capability subtitle: battery optimization"),
                statusText: batteryOptimizationStatusText(for: report),
                statusColor: report.batteryOptimizationIgnored
                    ? .green
                    : (report.app.isInstalled ? .orange : .secondary)
            ) {
                if !report.batteryOptimizationIgnored && report.app.isInstalled {
                    Button {
                        ScrcpyHaptics.lightImpact()
                        grantBatteryOptimizationWhitelist(for: target)
                    } label: {
                        HStack(spacing: 4) {
                            if isGrantingBatteryWhitelist {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(NSLocalizedString("Exempting...", comment: "Battery whitelist applying state"))
                                    .font(.caption2.weight(.semibold))
                            } else {
                                Text(NSLocalizedString("Exempt", comment: "Exempt battery optimization button"))
                                    .font(.caption2.weight(.semibold))
                            }
                        }
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.borderless)
                    .disabled(isEcosystemBusy)
                }
            }

            // Row 6: Capability — Remote Camera & Haptics (TCP 19527) with one-tap Start / Stop
            capabilityStatusRow(
                title: NSLocalizedString("Remote Camera & Haptics", comment: "Capability row: remote cam and haptics"),
                subtitle: remoteCamSubtitleText(for: report),
                statusText: remoteCamStatusText(for: report),
                statusColor: report.remoteCamService.isActive
                    ? .green
                    : (report.app.isInstalled ? .orange : .secondary)
            ) {
                if report.canControlRemoteCam {
                    let isActive = report.remoteCamService.isActive
                    Button {
                        ScrcpyHaptics.mediumImpact()
                        toggleRemoteCamera(start: !isActive, for: target)
                    } label: {
                        HStack(spacing: 4) {
                            if isTogglingRemoteCam {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(
                                    isActive
                                        ? NSLocalizedString("Stopping...", comment: "Remote camera stopping button state")
                                        : NSLocalizedString("Starting...", comment: "Companion starting button state")
                                )
                                .font(.caption2.weight(.semibold))
                            } else {
                                Text(
                                    isActive
                                        ? NSLocalizedString("Stop", comment: "Stop remote camera service button")
                                        : NSLocalizedString("Start", comment: "Start companion service button")
                                )
                                .font(.caption2.weight(.semibold))
                            }
                        }
                        .foregroundColor(isActive ? .red : .accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background((isActive ? Color.red : Color.accentColor).opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.borderless)
                    .disabled(isEcosystemBusy)
                }
            }

            // Row 7: Action Feedback Banner (always visible & unmistakable on both success and failure)
            if let note = ecosystemActionNote, !note.isEmpty {
                ecosystemFeedbackBanner(note: note, detail: ecosystemActionDetail, isError: ecosystemActionIsError)
            }

            // Row 8: Optional Legacy Package Residue Banner (`com.fengkaobanli.scrcpycam` and/or `com.scrcpy.remote.companion`)
            if report.hasLegacyResidue {
                let residuePackageNames = report.legacyResiduePackages.map(\.packageName)
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(.orange)
                    Text(String(
                        format: NSLocalizedString("Legacy package residue detected (%@). Uninstall to avoid scrcpy_companion channel or TCP 19527 port conflicts.", comment: "Legacy companion residue warning with package names"),
                        residuePackageNames.joined(separator: ", ")
                    ))
                        .font(.caption2)
                        .foregroundColor(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        ScrcpyHaptics.lightImpact()
                        pendingUninstallSession = target
                        pendingUninstallPackages = residuePackageNames
                        showUninstallLegacyConfirm = true
                    } label: {
                        HStack(spacing: 4) {
                            if isUninstallingLegacy {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(NSLocalizedString("Uninstalling...", comment: "Uninstalling legacy companion state"))
                                    .font(.caption2.weight(.semibold))
                            } else {
                                Text(residuePackageNames.count > 1
                                     ? NSLocalizedString("Uninstall All", comment: "Uninstall all legacy companion packages button")
                                     : NSLocalizedString("Uninstall", comment: "Uninstall legacy companion button"))
                                    .font(.caption2.weight(.semibold))
                            }
                        }
                        .foregroundColor(.orange)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.borderless)
                    .disabled(isEcosystemBusy)
                }
                .padding(8)
                .background(Color.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        } else {
            Text(NSLocalizedString("Tap Refresh to check Scrcpy Link Companion v1.2.1+ version, permissions, battery whitelist, and TCP 19527 Remote Camera status.", comment: "Prompt before first unified status check"))
                .font(.caption)
                .foregroundColor(.secondary)

            if let note = ecosystemActionNote, !note.isEmpty {
                ecosystemFeedbackBanner(note: note, detail: ecosystemActionDetail, isError: ecosystemActionIsError)
            }
        }
    }

    @ViewBuilder
    private func ecosystemFeedbackBanner(note: String, detail: String?, isError: Bool) -> some View {
        let tint: Color = isError ? .red : .green
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: isError ? "exclamationmark.octagon.fill" : "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundColor(tint)
                Text(note)
                    .font(.caption)
                    .foregroundColor(isError ? .primary : tint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2.monospaced())
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func unifiedVersionBadge(for report: AndroidEcosystemStatusReport) -> some View {
        let (label, color): (String, Color) = {
            switch report.installState {
            case .unifiedReady:
                let ver = report.app.versionName.isEmpty ? AndroidCompanionProtocol.unifiedExpectedVersionName : report.app.versionName
                return ("v\(ver) (\(report.app.versionCode)) · \(NSLocalizedString("Unified", comment: "Unified companion+cam badge"))", .green)
            case .unifiedNeedsUpgrade:
                let ver = report.app.versionName.isEmpty ? "1.2.0" : report.app.versionName
                return ("v\(ver) · \(NSLocalizedString("Upgrade Required", comment: "Companion needs upgrade badge"))", .orange)
            case .notInstalled:
                return (NSLocalizedString("Not Installed", comment: "Not installed"), .red)
            }
        }()

        return Text(label)
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundColor(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func installGuidanceMessage(for report: AndroidEcosystemStatusReport) -> String? {
        switch report.installState {
        case .unifiedReady:
            return nil
        case .unifiedNeedsUpgrade:
            return NSLocalizedString("Upgrade Scrcpy Link Companion to v1.2.1+ (scrcpy-link-companion-release.apk) on Android to unlock remote TCP 19527 start/stop and expanded status telemetry.", comment: "Unified upgrade to v1.2.1 guidance")
        case .notInstalled:
            return NSLocalizedString("Install Scrcpy Link Companion v1.2.1+ (scrcpy-link-companion-release.apk) on your Android device to enable Companion & Remote Camera.", comment: "Install unified companion guidance")
        }
    }

    private func companionServiceStatusText(for report: AndroidEcosystemStatusReport) -> String {
        if report.companionService.isRunning {
            let proto = report.companionService.protocolVersion > 0 ? "v\(report.companionService.protocolVersion)" : "v3"
            return "\(NSLocalizedString("Running", comment: "Service running")) · \(proto)"
        }
        if report.canLaunchCompanion {
            return NSLocalizedString("Idle", comment: "Service idle")
        }
        return NSLocalizedString("Unavailable", comment: "Capability unavailable")
    }

    private func postNotificationsStatusText(for report: AndroidEcosystemStatusReport) -> String {
        if !report.app.isInstalled {
            return NSLocalizedString("Unavailable", comment: "Capability unavailable")
        }
        return report.postNotificationsGranted
            ? NSLocalizedString("Granted", comment: "Permission granted")
            : NSLocalizedString("Not Granted", comment: "Permission not granted")
    }

    private func notificationAccessStatusText(for report: AndroidEcosystemStatusReport) -> String {
        if !report.app.isInstalled {
            return NSLocalizedString("Unavailable", comment: "Capability unavailable")
        }
        return report.notificationAccessGranted
            ? NSLocalizedString("Granted", comment: "Permission granted")
            : NSLocalizedString("Not Granted", comment: "Permission not granted")
    }

    private func batteryOptimizationStatusText(for report: AndroidEcosystemStatusReport) -> String {
        if !report.app.isInstalled {
            return NSLocalizedString("Unavailable", comment: "Capability unavailable")
        }
        return report.batteryOptimizationIgnored
            ? NSLocalizedString("Exempt", comment: "Battery optimization exempt status")
            : NSLocalizedString("Restricted", comment: "Battery optimization restricted status")
    }

    private func remoteCamSubtitleText(for report: AndroidEcosystemStatusReport) -> String {
        let engineText = AndroidCompanionBridge.localizedEngineLabel(report.remoteCamService.engine)
        return String(
            format: NSLocalizedString("TCP %d · %@", comment: "Capability subtitle: remote cam port and engine"),
            report.remoteCamService.port,
            engineText
        )
    }

    private func remoteCamStatusText(for report: AndroidEcosystemStatusReport) -> String {
        if !report.app.isInstalled {
            return NSLocalizedString("Not Installed", comment: "Not installed")
        }
        if report.remoteCamService.isStreaming {
            return String(
                format: NSLocalizedString("Streaming · %d", comment: "Remote cam streaming status"),
                report.remoteCamService.port
            )
        }
        if report.remoteCamService.isActive {
            return String(
                format: NSLocalizedString("Port %d Active", comment: "Cam port active dynamic"),
                report.remoteCamService.port
            )
        }
        if report.remoteCamService.isStarting {
            return NSLocalizedString("Starting...", comment: "Companion starting button state")
        }
        if !report.canControlRemoteCam {
            return NSLocalizedString("Needs v1.2.1+", comment: "Remote cam requires v1.2.1")
        }
        return NSLocalizedString("Standby", comment: "Remote cam standby")
    }

    @ViewBuilder
    private func capabilityStatusRow<Trailing: View>(
        title: String,
        subtitle: String,
        statusText: String,
        statusColor: Color,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundColor(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Text(statusText)
                .font(.caption2.weight(.semibold))
                .foregroundColor(statusColor)

            trailing()
        }
    }

    private func checkEcosystemStatus(for session: ScrcpySessionModel) {
        isCheckingEcosystem = true
        ecosystemActionNote = nil
        ecosystemActionDetail = nil
        ecosystemActionIsError = false
        Task {
            let result = await AndroidCompanionBridge.shared.inspectEcosystemStatus(for: session)
            await MainActor.run {
                isCheckingEcosystem = false
                if let report = result.report {
                    ecosystemReport = report
                }
                if let err = result.errorNote {
                    ecosystemActionIsError = true
                    ecosystemActionNote = err
                }
            }
        }
    }

    private func startUnifiedCompanion(for session: ScrcpySessionModel) {
        isStartingCompanion = true
        ecosystemActionNote = nil
        ecosystemActionDetail = nil
        ecosystemActionIsError = false
        Task {
            let resolved = await DeviceEndpointResolver.shared.resolveBestADBTarget(for: session)
            let serial = resolved?.serial ?? DeviceEndpointAddress.formatSerial(host: session.hostReal, port: session.port)
            let host = resolved?.endpoint.host ?? DeviceEndpointAddress.normalizeHost(session.hostReal)
            DispatchQueue.global(qos: .userInitiated).async {
                let adb = ADBClient.shared()
                guard adb.ensureADBLaunched(), adb.listenPort > 0 else {
                    DispatchQueue.main.async {
                        isStartingCompanion = false
                        ecosystemActionIsError = true
                        ecosystemActionNote = NSLocalizedString("Local ADB service failed to start.", comment: "ADB start error")
                    }
                    return
                }
                let listenPort = Int(adb.listenPort)
                if resolved == nil {
                    var rc: Int32 = -1
                    _ = adb.executeADBCommand(["connect", serial], returnCode: &rc)
                }
                let startResult = AndroidCompanionBridge.shared.startCompanionWithDiagnostics(
                    serial: serial,
                    listenPort: listenPort,
                    bypassCooldown: true,
                    collectExtendedDiagnostics: true
                )
                let updatedReport = AndroidCompanionBridge.shared.inspectEcosystemStatus(serial: serial, host: host, listenPort: listenPort)
                DispatchQueue.main.async {
                    isStartingCompanion = false
                    ecosystemReport = updatedReport
                    if startResult.succeeded || updatedReport.companionService.isRunning {
                        ecosystemActionIsError = false
                        ecosystemActionNote = NSLocalizedString("Companion service started and connected.", comment: "Companion start success feedback")
                        ecosystemActionDetail = nil
                        AndroidCompanionHubRegistry.shared.forceReconnectMatching(serial: serial, host: host)
                    } else {
                        ecosystemActionIsError = true
                        ecosystemActionNote = startResult.userMessage
                        ecosystemActionDetail = startResult.technicalDetail.isEmpty ? nil : startResult.technicalDetail
                    }
                }
            }
        }
    }

    private func grantNotificationAccess(for session: ScrcpySessionModel) {
        isGrantingNotification = true
        ecosystemActionNote = nil
        ecosystemActionDetail = nil
        ecosystemActionIsError = false
        Task {
            let resolved = await DeviceEndpointResolver.shared.resolveBestADBTarget(for: session)
            let serial = resolved?.serial ?? DeviceEndpointAddress.formatSerial(host: session.hostReal, port: session.port)
            let host = resolved?.endpoint.host ?? DeviceEndpointAddress.normalizeHost(session.hostReal)
            DispatchQueue.global(qos: .userInitiated).async {
                let adb = ADBClient.shared()
                guard adb.ensureADBLaunched(), adb.listenPort > 0 else {
                    DispatchQueue.main.async {
                        isGrantingNotification = false
                        ecosystemActionIsError = true
                        ecosystemActionNote = NSLocalizedString("Local ADB service failed to start.", comment: "ADB start error")
                    }
                    return
                }
                let listenPort = Int(adb.listenPort)
                if resolved == nil {
                    var rc: Int32 = -1
                    _ = adb.executeADBCommand(["connect", serial], returnCode: &rc)
                }
                let ok = AndroidCompanionBridge.shared.grantNotificationListenerPermission(
                    serial: serial,
                    listenPort: listenPort
                )
                let updatedReport = AndroidCompanionBridge.shared.inspectEcosystemStatus(serial: serial, host: host, listenPort: listenPort)
                DispatchQueue.main.async {
                    isGrantingNotification = false
                    ecosystemReport = updatedReport
                    if ok && updatedReport.notificationAccessGranted {
                        ecosystemActionIsError = false
                        ecosystemActionNote = NSLocalizedString("Notification sync permission granted.", comment: "Notification access granted feedback")
                    } else {
                        ecosystemActionIsError = true
                        ecosystemActionNote = NSLocalizedString("Auto-grant failed. Please allow notification access in Android Settings.", comment: "Auto grant failed")
                    }
                }
            }
        }
    }

    private func grantPostNotifications(for session: ScrcpySessionModel) {
        isGrantingPostNotifications = true
        ecosystemActionNote = nil
        ecosystemActionDetail = nil
        ecosystemActionIsError = false
        Task {
            let resolved = await DeviceEndpointResolver.shared.resolveBestADBTarget(for: session)
            let serial = resolved?.serial ?? DeviceEndpointAddress.formatSerial(host: session.hostReal, port: session.port)
            let host = resolved?.endpoint.host ?? DeviceEndpointAddress.normalizeHost(session.hostReal)
            DispatchQueue.global(qos: .userInitiated).async {
                let adb = ADBClient.shared()
                guard adb.ensureADBLaunched(), adb.listenPort > 0 else {
                    DispatchQueue.main.async {
                        isGrantingPostNotifications = false
                        ecosystemActionIsError = true
                        ecosystemActionNote = NSLocalizedString("Local ADB service failed to start.", comment: "ADB start error")
                    }
                    return
                }
                let listenPort = Int(adb.listenPort)
                if resolved == nil {
                    var rc: Int32 = -1
                    _ = adb.executeADBCommand(["connect", serial], returnCode: &rc)
                }
                let res = AndroidCompanionBridge.shared.grantPostNotificationsPermission(
                    serial: serial,
                    listenPort: listenPort
                )
                let updatedReport = AndroidCompanionBridge.shared.inspectEcosystemStatus(serial: serial, host: host, listenPort: listenPort)
                DispatchQueue.main.async {
                    isGrantingPostNotifications = false
                    ecosystemReport = updatedReport
                    let ok = res.succeeded || updatedReport.postNotificationsGranted
                    ecosystemActionIsError = !ok
                    ecosystemActionNote = ok
                        ? NSLocalizedString("Notification permission granted.", comment: "POST_NOTIFICATIONS grant success")
                        : res.userMessage
                    ecosystemActionDetail = ok || res.technicalDetail.isEmpty ? nil : res.technicalDetail
                }
            }
        }
    }

    private func grantBatteryOptimizationWhitelist(for session: ScrcpySessionModel) {
        isGrantingBatteryWhitelist = true
        ecosystemActionNote = nil
        ecosystemActionDetail = nil
        ecosystemActionIsError = false
        Task {
            let resolved = await DeviceEndpointResolver.shared.resolveBestADBTarget(for: session)
            let serial = resolved?.serial ?? DeviceEndpointAddress.formatSerial(host: session.hostReal, port: session.port)
            let host = resolved?.endpoint.host ?? DeviceEndpointAddress.normalizeHost(session.hostReal)
            DispatchQueue.global(qos: .userInitiated).async {
                let adb = ADBClient.shared()
                guard adb.ensureADBLaunched(), adb.listenPort > 0 else {
                    DispatchQueue.main.async {
                        isGrantingBatteryWhitelist = false
                        ecosystemActionIsError = true
                        ecosystemActionNote = NSLocalizedString("Local ADB service failed to start.", comment: "ADB start error")
                    }
                    return
                }
                let listenPort = Int(adb.listenPort)
                if resolved == nil {
                    var rc: Int32 = -1
                    _ = adb.executeADBCommand(["connect", serial], returnCode: &rc)
                }
                let res = AndroidCompanionBridge.shared.grantBatteryOptimizationWhitelist(
                    serial: serial,
                    listenPort: listenPort
                )
                let updatedReport = AndroidCompanionBridge.shared.inspectEcosystemStatus(serial: serial, host: host, listenPort: listenPort)
                DispatchQueue.main.async {
                    isGrantingBatteryWhitelist = false
                    ecosystemReport = updatedReport
                    let ok = res.succeeded || updatedReport.batteryOptimizationIgnored
                    ecosystemActionIsError = !ok
                    ecosystemActionNote = ok
                        ? NSLocalizedString("Battery optimization whitelist and background keep-alive granted.", comment: "Battery whitelist grant success")
                        : res.userMessage
                    ecosystemActionDetail = ok || res.technicalDetail.isEmpty ? nil : res.technicalDetail
                }
            }
        }
    }

    private func toggleRemoteCamera(start: Bool, for session: ScrcpySessionModel) {
        isTogglingRemoteCam = true
        ecosystemActionNote = nil
        ecosystemActionDetail = nil
        ecosystemActionIsError = false
        Task {
            let resolved = await DeviceEndpointResolver.shared.resolveBestADBTarget(for: session)
            let serial = resolved?.serial ?? DeviceEndpointAddress.formatSerial(host: session.hostReal, port: session.port)
            let host = resolved?.endpoint.host ?? DeviceEndpointAddress.normalizeHost(session.hostReal)
            DispatchQueue.global(qos: .userInitiated).async {
                let adb = ADBClient.shared()
                guard adb.ensureADBLaunched(), adb.listenPort > 0 else {
                    DispatchQueue.main.async {
                        isTogglingRemoteCam = false
                        ecosystemActionIsError = true
                        ecosystemActionNote = NSLocalizedString("Local ADB service failed to start.", comment: "ADB start error")
                    }
                    return
                }
                let listenPort = Int(adb.listenPort)
                if resolved == nil {
                    var rc: Int32 = -1
                    _ = adb.executeADBCommand(["connect", serial], returnCode: &rc)
                }
                let res = start
                    ? AndroidCompanionBridge.shared.startRemoteCamera(serial: serial, listenPort: listenPort)
                    : AndroidCompanionBridge.shared.stopRemoteCamera(serial: serial, listenPort: listenPort)
                let updatedReport = AndroidCompanionBridge.shared.inspectEcosystemStatus(serial: serial, host: host, listenPort: listenPort)
                DispatchQueue.main.async {
                    isTogglingRemoteCam = false
                    ecosystemReport = updatedReport
                    ecosystemActionIsError = !res.succeeded
                    ecosystemActionNote = res.userMessage
                    ecosystemActionDetail = res.technicalDetail.isEmpty ? nil : res.technicalDetail
                    if res.succeeded {
                        AndroidCompanionHubRegistry.shared.forceReconnectMatching(serial: serial, host: host)
                    }
                }
            }
        }
    }

    private func uninstallLegacyPackages(_ packages: [String], for session: ScrcpySessionModel) {
        isUninstallingLegacy = true
        ecosystemActionNote = nil
        ecosystemActionDetail = nil
        ecosystemActionIsError = false
        Task {
            let resolved = await DeviceEndpointResolver.shared.resolveBestADBTarget(for: session)
            let serial = resolved?.serial ?? DeviceEndpointAddress.formatSerial(host: session.hostReal, port: session.port)
            let host = resolved?.endpoint.host ?? DeviceEndpointAddress.normalizeHost(session.hostReal)
            DispatchQueue.global(qos: .userInitiated).async {
                let adb = ADBClient.shared()
                guard adb.ensureADBLaunched(), adb.listenPort > 0 else {
                    DispatchQueue.main.async {
                        isUninstallingLegacy = false
                        ecosystemActionIsError = true
                        ecosystemActionNote = NSLocalizedString("Local ADB service failed to start.", comment: "ADB start error")
                    }
                    return
                }
                let listenPort = Int(adb.listenPort)
                let result = AndroidCompanionBridge.shared.uninstallLegacyPackages(
                    packages,
                    serial: serial,
                    listenPort: listenPort
                )
                let updatedReport = AndroidCompanionBridge.shared.inspectEcosystemStatus(serial: serial, host: host, listenPort: listenPort)
                DispatchQueue.main.async {
                    isUninstallingLegacy = false
                    ecosystemReport = updatedReport
                    ecosystemActionIsError = !result.succeeded
                    if result.succeeded {
                        ecosystemActionNote = String(
                            format: NSLocalizedString("Removed legacy package(s): %@.", comment: "Legacy companion packages removed"),
                            result.removedPackages.joined(separator: ", ")
                        )
                        ecosystemActionDetail = nil
                    } else if !result.removedPackages.isEmpty {
                        ecosystemActionNote = String(
                            format: NSLocalizedString("Partially removed (%@). Failed to uninstall: %@.", comment: "Partial legacy uninstall"),
                            result.removedPackages.joined(separator: ", "),
                            result.failedPackages.joined(separator: ", ")
                        )
                        ecosystemActionDetail = result.output.isEmpty ? nil : result.output
                    } else {
                        ecosystemActionNote = NSLocalizedString("Uninstall failed. You can remove the legacy package(s) manually on Android.", comment: "Legacy companion uninstall failed")
                        ecosystemActionDetail = result.output.isEmpty ? nil : result.output
                    }
                }
            }
        }
    }
}
