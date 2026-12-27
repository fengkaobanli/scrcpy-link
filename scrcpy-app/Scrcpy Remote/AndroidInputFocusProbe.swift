//
//  AndroidInputFocusProbe.swift
//  Scrcpy Remote
//
//  Lock-free ADB POSIX socket focus probe for Android multi-window virtual displays:
//  - Runs a lightweight trimmed `dumpsys input_method` over an isolated `ADBPOSIXSocket`
//    with a strict 1.0s fail-open timeout (never touches `ADBClient.commandLock`).
//  - Works reliably even when Android's own soft keyboard is hidden (`display_ime_policy=hide`
//    or `mInputShown=false`) by inspecting `mCurEditorInfo` / `mCurAttribute` `inputType != 0`.
//  - Enforces strict `displayId == expectedDisplayId` matching across AOSP, HyperOS,
//    ColorOS, One UI, and Android 12-17 multi-user `UserData` dumps so focus on Display 0
//    or another virtual display never triggers cross-window keyboard popups.
//

import Foundation
import UIKit

public enum AndroidInputKeyboardKind: Equatable, Sendable {
    case standard
    case number
    case phone

    public var uiKeyboardType: UIKeyboardType {
        switch self {
        case .standard: return .default
        case .number: return .numberPad
        case .phone: return .phonePad
        }
    }
}

public struct AndroidInputFocusState: Equatable, Sendable {
    public let isEditing: Bool
    public let displayId: Int
    public let inputType: Int
    public let isPassword: Bool
    public let keyboardKind: AndroidInputKeyboardKind
    public let isInputShown: Bool
    public let isHiddenByDisplayPolicy: Bool

    public init(
        isEditing: Bool,
        displayId: Int,
        inputType: Int,
        isPassword: Bool,
        keyboardKind: AndroidInputKeyboardKind,
        isInputShown: Bool,
        isHiddenByDisplayPolicy: Bool
    ) {
        self.isEditing = isEditing
        self.displayId = displayId
        self.inputType = inputType
        self.isPassword = isPassword
        self.keyboardKind = keyboardKind
        self.isInputShown = isInputShown
        self.isHiddenByDisplayPolicy = isHiddenByDisplayPolicy
    }
}

public enum AndroidInputFocusProbeResult: Equatable, Sendable {
    /// Target virtual display currently has an editable input focus (`inputType != 0`).
    case focusedEditable(AndroidInputFocusState)
    /// Target virtual display is focused, but not on an editable input (`inputType == 0`).
    case focusedNonEditable(displayId: Int)
    /// Focus belongs to another display (e.g. phone main display 0 or another virtual window).
    case otherDisplay(displayId: Int)
    /// Output unavailable, timed out, or unparseable (fail-open: do not hijack or dismiss).
    case unknown
}

public enum AndroidInputFocusProbe {
    /// Trimmed single-roundtrip `dumpsys input_method` query keeping payload tiny on OEM ROMs.
    public static let probeShellCommand: String =
        "dumpsys input_method 2>/dev/null | grep -E 'mInputShown=|mImeHiddenByDisplayPolicy=|mCurFocusedWindow|mCurFocusedWindowClient|mCurEditorInfo|mCurAttribute|inputType=|mCurClient|mCurDisplayId|displayId=' | head -n 48"

    public static let defaultTimeoutSeconds: Double = 1.0

    // Android `android.text.InputType` bitmasks
    private static let typeMaskClass: Int = 0x0000_000F
    private static let typeMaskVariation: Int = 0x0000_0FF0
    private static let typeClassText: Int = 0x0000_0001
    private static let typeClassNumber: Int = 0x0000_0002
    private static let typeClassPhone: Int = 0x0000_0003

    private static let typeTextVariationPassword: Int = 0x0000_0080
    private static let typeTextVariationVisiblePassword: Int = 0x0000_0090
    private static let typeTextVariationWebPassword: Int = 0x0000_00E0
    private static let typeNumberVariationPassword: Int = 0x0000_0010

    /// Classifies Android `EditorInfo.inputType` into password & keyboard kind recommendations.
    public static func classifyInputType(_ inputType: Int) -> (isPassword: Bool, keyboardKind: AndroidInputKeyboardKind) {
        guard inputType != 0 else {
            return (false, .standard)
        }
        let inputClass = inputType & typeMaskClass
        let variation = inputType & typeMaskVariation

        switch inputClass {
        case typeClassNumber:
            let isPass = (variation == typeNumberVariationPassword)
            return (isPass, .number)
        case typeClassPhone:
            return (false, .phone)
        case typeClassText:
            let isPass = (variation == typeTextVariationPassword)
                || (variation == typeTextVariationVisiblePassword)
                || (variation == typeTextVariationWebPassword)
            return (isPass, .standard)
        default:
            return (false, .standard)
        }
    }

    /// Parses trimmed `dumpsys input_method` output for a specific virtual display ID (`expectedDisplayId > 0`).
    /// Compatible with AOSP, HyperOS, ColorOS, One UI, and Android 12-17 multi-user `UserData` sections.
    public static func parseFocusResult(
        fromDumpsysOutput output: String,
        expectedDisplayId: Int
    ) -> AndroidInputFocusProbeResult {
        guard expectedDisplayId > 0 else { return .unknown }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unknown }

        // Split into logical sections when Android 15-17 prints multiple `UserData` blocks or
        // repeated `mCurFocusedWindow` / `mCurClient` state groups. Evaluate each block and prefer
        // an exact match on `expectedDisplayId` over unrelated inactive user blocks.
        let blocks = splitIntoCandidateBlocks(trimmed)
        var otherDisplayCandidate: Int? = nil

        for block in blocks {
            guard let parsed = parseSingleBlock(block) else { continue }

            guard let resolvedDisplayId = parsed.displayId else {
                continue
            }

            if resolvedDisplayId == expectedDisplayId {
                let effectiveInputType = parsed.inputType ?? 0
                let isEditable = (effectiveInputType != 0) || (parsed.inputType == nil && parsed.isInputShown)
                if isEditable {
                    let classified = classifyInputType(effectiveInputType)
                    return .focusedEditable(
                        AndroidInputFocusState(
                            isEditing: true,
                            displayId: resolvedDisplayId,
                            inputType: effectiveInputType,
                            isPassword: classified.isPassword,
                            keyboardKind: classified.keyboardKind,
                            isInputShown: parsed.isInputShown,
                            isHiddenByDisplayPolicy: parsed.isHiddenByDisplayPolicy
                        )
                    )
                }
                return .focusedNonEditable(displayId: resolvedDisplayId)
            } else if parsed.hasActiveFocus && otherDisplayCandidate == nil {
                otherDisplayCandidate = resolvedDisplayId
            }
        }

        // Fall back to whole-output parsing when fields for a single active client were interleaved
        // across lines without explicit block boundaries.
        if let whole = parseSingleBlock(trimmed), let resolvedDisplayId = whole.displayId {
            if resolvedDisplayId == expectedDisplayId {
                let effectiveInputType = whole.inputType ?? 0
                let isEditable = (effectiveInputType != 0) || (whole.inputType == nil && whole.isInputShown)
                if isEditable {
                    let classified = classifyInputType(effectiveInputType)
                    return .focusedEditable(
                        AndroidInputFocusState(
                            isEditing: true,
                            displayId: resolvedDisplayId,
                            inputType: effectiveInputType,
                            isPassword: classified.isPassword,
                            keyboardKind: classified.keyboardKind,
                            isInputShown: whole.isInputShown,
                            isHiddenByDisplayPolicy: whole.isHiddenByDisplayPolicy
                        )
                    )
                }
                return .focusedNonEditable(displayId: resolvedDisplayId)
            }
            if whole.hasActiveFocus {
                return .otherDisplay(displayId: resolvedDisplayId)
            }
        }

        if let otherDisplayCandidate {
            return .otherDisplay(displayId: otherDisplayCandidate)
        }
        return .unknown
    }

    /// Executes a synchronous lock-free probe on the current thread (call from a background queue).
    public static func probeSync(
        serial: String,
        listenPort: Int,
        expectedDisplayId: Int,
        timeoutSeconds: Double = defaultTimeoutSeconds
    ) -> AndroidInputFocusProbeResult {
        guard !serial.isEmpty, listenPort > 0, expectedDisplayId > 0 else {
            return .unknown
        }
        guard let output = AndroidLockStateProbe.runLockFreeShell(
            serial: serial,
            listenPort: listenPort,
            command: probeShellCommand,
            timeoutSeconds: timeoutSeconds
        ) else {
            return .unknown
        }
        return parseFocusResult(fromDumpsysOutput: output, expectedDisplayId: expectedDisplayId)
    }

    /// Asynchronous lock-free probe with fail-open timeout protection.
    public static func probeAsync(
        serial: String,
        listenPort: Int,
        expectedDisplayId: Int,
        timeoutSeconds: Double = defaultTimeoutSeconds
    ) async -> AndroidInputFocusProbeResult {
        guard !serial.isEmpty, listenPort > 0, expectedDisplayId > 0 else {
            return .unknown
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = probeSync(
                    serial: serial,
                    listenPort: listenPort,
                    expectedDisplayId: expectedDisplayId,
                    timeoutSeconds: timeoutSeconds
                )
                continuation.resume(returning: result)
            }
        }
    }

    // MARK: - Internal Multi-ROM Parser Helpers

    private struct ParsedBlock {
        var displayId: Int?
        var displayIdPriority: Int = -1
        var inputType: Int?
        var inputTypePriority: Int = -1
        var isInputShown: Bool = false
        var isHiddenByDisplayPolicy: Bool = false
        var hasFocusedWindow: Bool = false
        var hasActiveClient: Bool = false

        var hasActiveFocus: Bool {
            hasFocusedWindow || hasActiveClient || inputType != nil || isInputShown
        }
    }

    private static func splitIntoCandidateBlocks(_ text: String) -> [String] {
        let lines = text.components(separatedBy: .newlines)
        var blocks: [String] = []
        var current: [String] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            // Start a new block whenever a second `mCurClient=` or `mCurDisplayId=` appears
            // after the current block already recorded one (Android 15+ multi-user UserData dump).
            let startsNewUserSection =
                (trimmed.hasPrefix("mCurClient=") || trimmed.hasPrefix("mCurDisplayId="))
                && current.contains(where: {
                    let t = $0.trimmingCharacters(in: .whitespaces)
                    return t.hasPrefix("mCurClient=") || t.hasPrefix("mCurDisplayId=")
                })

            if startsNewUserSection, !current.isEmpty {
                blocks.append(current.joined(separator: "\n"))
                current = [line]
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty {
            blocks.append(current.joined(separator: "\n"))
        }
        return blocks
    }

    private static func parseSingleBlock(_ block: String) -> ParsedBlock? {
        let lines = block.components(separatedBy: .newlines)
        var parsed = ParsedBlock()

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let lower = line.lowercased()

            // 1. Soft keyboard visibility & display policy flags
            if let shown = extractBoolValue(after: "minputshown=", in: lower) {
                parsed.isInputShown = shown
            }
            if let hiddenByPolicy = extractBoolValue(after: "mimehiddenbydisplaypolicy=", in: lower) {
                parsed.isHiddenByDisplayPolicy = hiddenByPolicy
            }

            // 2. Track whether this block has a non-null focused window or active client
            if lower.contains("mcurfocusedwindow=") && !lower.contains("mcurfocusedwindow=null") {
                parsed.hasFocusedWindow = true
            }
            if (lower.contains("mcurfocusedwindowclient=") && !lower.contains("mcurfocusedwindowclient=null"))
                || (lower.contains("mcurclient=") && !lower.contains("mcurclient=null")) {
                parsed.hasActiveClient = true
            }

            // 3. Extract displayId with strict priority:
            //    P4: mCurDisplayId= / mCurTokenDisplayId=
            //    P3: displayId= on mCurFocusedWindowClient / mCurClient line
            //    P2: displayId= on mCurFocusedWindow line
            //    P1: generic displayId= line (excluding unrelated ClientState list entries)
            if let explicitCurDisplay = extractFirstInt(pattern: #"mCur(?:Token)?DisplayId=(-?\d+)"#, in: line),
               explicitCurDisplay >= 0 {
                if 4 >= parsed.displayIdPriority {
                    parsed.displayId = explicitCurDisplay
                    parsed.displayIdPriority = 4
                }
            } else if let lineDisplay = extractFirstInt(pattern: #"\bdisplayId=(-?\d+)"#, in: line),
                      lineDisplay >= 0 {
                let priority: Int
                if lower.contains("mcurfocusedwindowclient") || lower.contains("mcurclient") {
                    priority = 3
                } else if lower.contains("mcurfocusedwindow") {
                    priority = 2
                } else if lower.contains("clientstate{") && !lower.contains("mcur") {
                    priority = 0
                } else {
                    priority = 1
                }
                if priority > 0 && priority >= parsed.displayIdPriority {
                    parsed.displayId = lineDisplay
                    parsed.displayIdPriority = priority
                }
            }

            // 4. Extract EditorInfo / Attribute inputType (hex `0x...` or decimal)
            if let extractedType = extractInputType(in: line) {
                let priority: Int
                if lower.contains("mcureditorinfo") || lower.contains("mcurattribute") {
                    priority = 3
                } else {
                    priority = 2
                }
                if priority >= parsed.inputTypePriority {
                    parsed.inputType = extractedType
                    parsed.inputTypePriority = priority
                }
            }
        }

        if parsed.displayId == nil && parsed.inputType == nil && !parsed.isInputShown {
            return nil
        }
        return parsed
    }

    private static func extractBoolValue(after key: String, in lowerLine: String) -> Bool? {
        guard let range = lowerLine.range(of: key) else { return nil }
        let suffix = lowerLine[range.upperBound...].trimmingCharacters(in: .whitespaces)
        if suffix.hasPrefix("true") { return true }
        if suffix.hasPrefix("false") { return false }
        return nil
    }

    private static func extractFirstInt(pattern: String, in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Int(text[range])
    }

    private static func extractInputType(in line: String) -> Int? {
        if let hexRegex = try? NSRegularExpression(pattern: #"\binputType=0[xX]([0-9a-fA-F]+)"#),
           let match = hexRegex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           match.numberOfRanges >= 2,
           let range = Range(match.range(at: 1), in: line),
           let value = Int(line[range], radix: 16) {
            return value
        }
        if let decRegex = try? NSRegularExpression(pattern: #"\binputType=(\d+)"#),
           let match = decRegex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           match.numberOfRanges >= 2,
           let range = Range(match.range(at: 1), in: line),
           let value = Int(line[range]) {
            return value
        }
        return nil
    }
}
