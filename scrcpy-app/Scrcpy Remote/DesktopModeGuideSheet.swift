//
//  DesktopModeGuideSheet.swift
//  Scrcpy Remote
//
//  In-app interactive step-by-step setup & troubleshooting guide for
//  Android 17+ Virtual Display Desktop Mode (`vd_desktop_mode`).
//

import SwiftUI

public struct DesktopModeGuideSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let deviceDisplayName: String?
    public let osVersion: String?
    public let advice: DesktopModeAdvice
    public let onClearBlockedRecord: (() -> Void)?

    public init(
        deviceDisplayName: String?,
        osVersion: String?,
        advice: DesktopModeAdvice,
        onClearBlockedRecord: (() -> Void)? = nil
    ) {
        self.deviceDisplayName = deviceDisplayName
        self.osVersion = osVersion
        self.advice = advice
        self.onClearBlockedRecord = onClearBlockedRecord
    }

    private var accentTint: Color {
        switch advice.level {
        case .recommended: return .green
        case .cautionOEM: return .orange
        case .blockedOnDevice: return .orange
        case .unsupportedOS: return .red
        case .unknownOS: return .secondary
        }
    }

    private var orderedBrandCards: [OEMBrandGuide] {
        let all: [OEMBrandGuide] = [
            OEMBrandGuide(
                family: .colorOS,
                title: NSLocalizedString("OPPO / OnePlus / Realme (ColorOS)", comment: "OEM ROM family: ColorOS"),
                icon: "cpu",
                tint: .red,
                bullets: [
                    NSLocalizedString("In Developer Options, enable \"Disable permission monitoring\" (required so ADB can launch windows without SafeActivityOptions denial).", comment: "ColorOS desktop guide step 1"),
                    NSLocalizedString("Enable \"USB debugging (Security settings)\" if shown on your ROM.", comment: "ColorOS desktop guide step 2"),
                    NSLocalizedString("Allow Scrcpy Link Companion background activity (disable Battery Auto-Freeze / Background Freeze) so companion sync stays alive.", comment: "ColorOS desktop guide step 3")
                ]
            ),
            OEMBrandGuide(
                family: .hyperOS,
                title: NSLocalizedString("Xiaomi / Redmi / POCO (HyperOS / MIUI)", comment: "OEM ROM family: HyperOS"),
                icon: "flame",
                tint: .orange,
                bullets: [
                    NSLocalizedString("In Developer Options, enable \"USB debugging (Security settings)\" (requires a SIM / Mi Account confirmation on some builds).", comment: "HyperOS desktop guide step 1"),
                    NSLocalizedString("If virtual display launches are blocked, check \"MIUI / System optimization\" and grant freeform / pop-up window permissions.", comment: "HyperOS desktop guide step 2")
                ]
            ),
            OEMBrandGuide(
                family: .oneUI,
                title: NSLocalizedString("Samsung (One UI)", comment: "OEM ROM family: One UI"),
                icon: "rectangle.on.rectangle.angled",
                tint: .blue,
                bullets: [
                    NSLocalizedString("In Settings → Advanced Features → Labs (or Good Lock / MultiStar), enable \"Multi window for all apps\".", comment: "OneUI desktop guide step 1"),
                    NSLocalizedString("Keep Samsung DeX turned off while testing scrcpy virtual desktop windows to avoid display manager conflicts.", comment: "OneUI desktop guide step 2")
                ]
            ),
            OEMBrandGuide(
                family: .aospPixel,
                title: NSLocalizedString("Google Pixel / AOSP", comment: "OEM ROM family: Pixel / AOSP"),
                icon: "sparkles",
                tint: .green,
                bullets: [
                    NSLocalizedString("Enable the Developer Options freeform & desktop experience toggles below, then reboot your Android phone once.", comment: "Pixel desktop guide step 1"),
                    NSLocalizedString("No extra OEM permission toggles are needed on stock Pixel / AOSP.", comment: "Pixel desktop guide step 2")
                ]
            )
        ]

        // Pin the user's detected OEM ROM to the top for instant visibility.
        return all.sorted { lhs, rhs in
            let lhsMatch = (lhs.family == advice.oemFamily)
            let rhsMatch = (rhs.family == advice.oemFamily)
            if lhsMatch != rhsMatch {
                return lhsMatch
            }
            return false
        }
    }

    public var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    currentDeviceBanner
                    step1SystemRequirementCard
                    step2AndroidDeveloperOptionsCard
                    step2OEMSpecificCard
                    step3IOSOrderCard
                    step4TroubleshootingCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .background(Color(UIColor.systemGroupedBackground))
            .navigationTitle(NSLocalizedString("Desktop Mode Setup Guide", comment: "Desktop mode guide sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(NSLocalizedString("Done", comment: "Done button")) {
                        dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: - Current Device Status Header

    private var currentDeviceBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: bannerSymbolName)
                    .font(.title2.weight(.semibold))
                    .foregroundColor(accentTint)

                VStack(alignment: .leading, spacing: 2) {
                    Text(deviceDisplayName ?? NSLocalizedString("No ADB Device Selected", comment: "No ADB device selected title"))
                        .font(.headline)
                    if let osVersion, !osVersion.isEmpty {
                        Text(String(format: NSLocalizedString("Detected OS: Android %@", comment: "Detected Android OS label"), osVersion))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text(NSLocalizedString("OS version not detected yet", comment: "Unknown Android OS label"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer(minLength: 4)
            }

            Text(advice.badgeTitle)
                .font(.caption.weight(.semibold))
                .foregroundColor(accentTint)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(accentTint.opacity(0.14), in: Capsule())

            Text(advice.summary)
                .font(.subheadline)
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if advice.isBlockedRecordActive, let onClearBlockedRecord {
                Button {
                    ScrcpyHaptics.mediumImpact()
                    onClearBlockedRecord()
                } label: {
                    Label(
                        NSLocalizedString("Clear Block Record & Retest", comment: "Clear desktop mode block record button"),
                        systemImage: "arrow.counterclockwise.circle.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var bannerSymbolName: String {
        switch advice.level {
        case .recommended: return "checkmark.seal.fill"
        case .cautionOEM: return "exclamationmark.shield.fill"
        case .blockedOnDevice: return "hand.raised.fill"
        case .unsupportedOS: return "xmark.octagon.fill"
        case .unknownOS: return "questionmark.circle.fill"
        }
    }

    // MARK: - Step 1: Android 17+ Requirement

    private var step1SystemRequirementCard: some View {
        guideCard(
            stepNumber: "1",
            title: NSLocalizedString("Step 1 · Verify Android Version", comment: "Guide step 1 title"),
            tint: .blue
        ) {
            VStack(alignment: .leading, spacing: 8) {
                Text(NSLocalizedString("Native virtual display Desktop Mode (vd_desktop_mode) is an Android 17 (API 37+) feature in scrcpy-server v5.2.", comment: "Guide step 1 body 1"))
                    .font(.subheadline)
                Text(NSLocalizedString("If your phone runs Android 16 or earlier, leave Desktop Mode OFF — standard compatible virtual display already supports iPadOS multi-window, live resolution resizing, and independent app windows with faster startup.", comment: "Guide step 1 body 2"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - Step 2A: General Android Developer Options

    private var step2AndroidDeveloperOptionsCard: some View {
        guideCard(
            stepNumber: "2",
            title: NSLocalizedString("Step 2 · Android Developer Options (Required)", comment: "Guide step 2 title"),
            tint: .indigo
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Text(NSLocalizedString("On your Android phone, open Settings → About Phone → tap Build Number 7 times, then open System / Additional Settings → Developer Options and enable:", comment: "Guide step 2 intro"))
                    .font(.caption)
                    .foregroundColor(.secondary)

                checklistRow(
                    index: "1",
                    title: NSLocalizedString("USB Debugging & Wireless Debugging", comment: "Dev option 1 title"),
                    detail: NSLocalizedString("Required for ADB virtual display creation and input injection.", comment: "Dev option 1 detail")
                )

                checklistRow(
                    index: "2",
                    title: NSLocalizedString("Force activities to be resizable", comment: "Dev option 2 title"),
                    detail: NSLocalizedString("Allows portrait-locked or fixed-size apps to scale freely inside desktop windows.", comment: "Dev option 2 detail")
                )

                checklistRow(
                    index: "3",
                    title: NSLocalizedString("Enable freeform windows / Freeform on secondary display", comment: "Dev option 3 title"),
                    detail: NSLocalizedString("Enables Android's windowing engine to render draggable, resizable windows on virtual displays.", comment: "Dev option 3 detail")
                )

                checklistRow(
                    index: "4",
                    title: NSLocalizedString("Enable desktop mode / Experimental desktop experience on secondary displays", comment: "Dev option 4 title"),
                    detail: NSLocalizedString("Turns on Android 17 desktop mode & content-mode switching (also enable \"Enable non-resizable in multi window\" if present).", comment: "Dev option 4 detail")
                )

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .foregroundColor(.orange)
                        .font(.subheadline)
                    Text(NSLocalizedString("Important: After turning on freeform / desktop toggles in Developer Options, you MUST reboot your Android phone once for Android's WindowManager to apply them.", comment: "Guide reboot warning"))
                        .font(.caption.weight(.medium))
                        .foregroundColor(.primary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    // MARK: - Step 2B: Brand-Specific OEM ROM Checklist

    private var step2OEMSpecificCard: some View {
        guideCard(
            stepNumber: "2B",
            title: NSLocalizedString("Brand-Specific OEM ROM Settings", comment: "Guide OEM section title"),
            tint: .orange
        ) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(orderedBrandCards) { brand in
                    let isCurrentBrand = (brand.family == advice.oemFamily)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: brand.icon)
                                .font(.caption.weight(.bold))
                                .foregroundColor(brand.tint)
                            Text(brand.title)
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 4)
                            if isCurrentBrand {
                                Text(NSLocalizedString("Current Device", comment: "Current device OEM badge"))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundColor(brand.tint)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(brand.tint.opacity(0.14), in: Capsule())
                            }
                        }

                        ForEach(Array(brand.bullets.enumerated()), id: \.offset) { _, bullet in
                            HStack(alignment: .top, spacing: 6) {
                                Text("•")
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.secondary)
                                Text(bullet)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        isCurrentBrand
                            ? brand.tint.opacity(0.08)
                            : Color(UIColor.tertiarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(isCurrentBrand ? brand.tint.opacity(0.35) : Color.clear, lineWidth: 1)
                    )
                }
            }
        }
    }

    // MARK: - Step 3: iOS / iPadOS Enable Sequence

    private var step3IOSOrderCard: some View {
        guideCard(
            stepNumber: "3",
            title: NSLocalizedString("Step 3 · Enable in Scrcpy Remote", comment: "Guide step 3 title"),
            tint: .green
        ) {
            VStack(alignment: .leading, spacing: 10) {
                checklistRow(
                    index: "1",
                    title: NSLocalizedString("Turn on \"Show System Decorations\"", comment: "Guide iOS step 1 title"),
                    detail: NSLocalizedString("Required prerequisite so Android renders window title bars and system navigation bars on the virtual display.", comment: "Guide iOS step 1 detail")
                )
                checklistRow(
                    index: "2",
                    title: NSLocalizedString("Turn on \"Android 17+ Desktop Mode\"", comment: "Guide iOS step 2 title"),
                    detail: NSLocalizedString("Enables vd_desktop_mode=true for Android 17+ sessions.", comment: "Guide iOS step 2 detail")
                )
                checklistRow(
                    index: "3",
                    title: NSLocalizedString("Clear Block Record (if previously blocked)", comment: "Guide iOS step 3 title"),
                    detail: NSLocalizedString("If your device previously triggered fallback, tap \"Clear Block Record & Retest\" (or toggle Desktop Mode off and on again).", comment: "Guide iOS step 3 detail")
                )
                checklistRow(
                    index: "4",
                    title: NSLocalizedString("Test with a lightweight app first", comment: "Guide iOS step 4 title"),
                    detail: NSLocalizedString("Open Settings or Calculator from the App List and check for the system window title bar and smooth freeform resizing.", comment: "Guide iOS step 4 detail")
                )
            }
        }
    }

    // MARK: - Step 4: Troubleshooting FAQ

    private var step4TroubleshootingCard: some View {
        guideCard(
            stepNumber: "4",
            title: NSLocalizedString("Step 4 · Troubleshooting FAQ", comment: "Guide step 4 title"),
            tint: .purple
        ) {
            VStack(alignment: .leading, spacing: 10) {
                faqItem(
                    question: NSLocalizedString("Toast says \"Desktop Mode blocked launching this app\"?", comment: "FAQ 1 question"),
                    answer: NSLocalizedString("Your Android ROM's SafeActivityOptions blocked launching an activity directly on a desktop virtual display. Verify the Developer Options & brand toggles above, then reboot your Android phone. If your ROM kernel enforces a hard block, simply turn off Desktop Mode — standard compatible virtual display retains full multi-window and adaptive resizing with virtually zero feature loss.", comment: "FAQ 1 answer")
                )
                Divider()
                faqItem(
                    question: NSLocalizedString("Enabled Developer Options but nothing changed?", comment: "FAQ 2 question"),
                    answer: NSLocalizedString("Android freeform and desktop display flags are read by WindowManager at boot. Reboot your Android phone once, then tap \"Clear Block Record & Retest\" in Settings.", comment: "FAQ 2 answer")
                )
                Divider()
                faqItem(
                    question: NSLocalizedString("Black screen or app controls covered by system bars?", comment: "FAQ 3 question"),
                    answer: NSLocalizedString("Turn off \"Show System Decorations\" or tap \"Restore Recommended Defaults\" in Virtual Display Compatibility settings to return to clean edge-to-edge virtual windows.", comment: "FAQ 3 answer")
                )
            }
        }
    }

    // MARK: - Shared Building Blocks

    @ViewBuilder
    private func guideCard<Content: View>(
        stepNumber: String,
        title: String,
        tint: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(stepNumber)
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(tint, in: Capsule())
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func checklistRow(index: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(index)
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundColor(.accentColor)
                .frame(width: 18, height: 18)
                .background(Color.accentColor.opacity(0.14), in: Circle())
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.primary)
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func faqItem(question: String, answer: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(question)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.primary)
            Text(answer)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct OEMBrandGuide: Identifiable {
    let family: DesktopModeOEMFamily
    let title: String
    let icon: String
    let tint: Color
    let bullets: [String]

    var id: String { family.rawValue }
}
