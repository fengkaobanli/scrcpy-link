//
//  VirtualAppDirectKeyboardProxy.swift
//  Scrcpy Remote
//
//  Native iOS/iPadOS software keyboard direct-input proxy for multi-window virtual apps:
//  - Wraps a lightweight hidden `UITextView` anchored inside the visible bottom safe area
//    of `NativeVirtualAppDisplayUIView` (invisible & non-hit-tested while idle).
//  - Maintains a zero-width sentinel (`\u{200B}`) so Backspace works reliably even on an
//    empty buffer and emits exactly one `KEYCODE_DEL` (zero double-delete).
//  - Uses `markedTextRange` gating so CJK Pinyin / Wubi / Handwriting / Dictation
//    composition text is NEVER leaked prematurely to Android; only committed text is
//    dispatched via pure ASCII `INJECT_TEXT`, standalone Enter `KEYCODE_ENTER`, or
//    display-isolated `SET_CLIPBOARD(paste: true)`.
//  - Provides an ultra-thin adaptive `inputAccessoryView` toolbar above the software
//    keyboard (Esc, Tab, Paste, live Pinyin composition preview pill, Dismiss button)
//    guarded against off-window `NSISEngine` teardown crashes.
//

import Foundation
import UIKit

// MARK: - 1. Pure Testable Direct-Input Dispatch Router

public enum VirtualAppDirectKeyboardAction: Equatable {
    case tapKeycode(Int32)
    case injectASCII(String)
    case pasteUnicode(String)
}

public enum VirtualAppDirectKeyboardRouter {
    /// Zero-width space sentinel keeping `UITextView` non-empty so Backspace reliably fires `deleteBackward()`.
    public static let sentinel: String = "\u{200B}"

    /// Strips any sentinel characters and produces the exact Android injection action(s)
    /// for committed (non-marked) text from the iOS software keyboard.
    public static func routeCommittedText(_ rawText: String) -> [VirtualAppDirectKeyboardAction] {
        let cleaned = rawText.replacingOccurrences(of: sentinel, with: "")
        guard !cleaned.isEmpty else { return [] }

        if cleaned == "\n" || cleaned == "\r" || cleaned == "\r\n" {
            return [.tapKeycode(AndroidKeycode.enter.rawValue)]
        }

        // Preserve trailing newline as an explicit Enter after sending/pasting the body text
        // (common for dictation or single-line send actions).
        let hasTrailingNewline = cleaned.hasSuffix("\n")
        let body = hasTrailingNewline ? String(cleaned.dropLast()) : cleaned

        var actions: [VirtualAppDirectKeyboardAction] = []
        if !body.isEmpty {
            let isPureVisibleASCII = body.unicodeScalars.allSatisfy {
                $0.isASCII && $0.value >= 0x20 && $0.value <= 0x7E
            }
            if isPureVisibleASCII && body.utf8.count <= ScrcpyV4ControlMessageEncoder.maxInjectTextBytes {
                actions.append(.injectASCII(body))
            } else {
                actions.append(.pasteUnicode(body))
            }
        }

        if hasTrailingNewline {
            actions.append(.tapKeycode(AndroidKeycode.enter.rawValue))
        }
        return actions
    }
}

// MARK: - 2. Ultra-Thin Keyboard Accessory Toolbar (Esc / Tab / Paste / Pinyin Pill / Dismiss)

@MainActor
final class VirtualAppKeyboardAccessoryBar: UIView {
    var onTapEsc: (() -> Void)?
    var onTapTab: (() -> Void)?
    var onTapPaste: (() -> Void)?
    var onTapDismiss: (() -> Void)?

    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let topDivider = UIView()
    private let leftStack = UIStackView()
    private let escButton = UIButton(type: .system)
    private let tabButton = UIButton(type: .system)
    private let pasteButton = UIButton(type: .system)
    private let compositionPill = UIView()
    private let compositionLabel = UILabel()
    private let dismissButton = UIButton(type: .system)

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 40))
        autoresizingMask = [.flexibleWidth]
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        backgroundColor = .clear

        blurView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blurView)

        topDivider.backgroundColor = UIColor.separator.withAlphaComponent(0.35)
        topDivider.translatesAutoresizingMaskIntoConstraints = false
        blurView.contentView.addSubview(topDivider)

        configureCompactKeyButton(escButton, title: "Esc", systemImage: nil, accessibility: NSLocalizedString("Esc", comment: "Keyboard toolbar Esc key"))
        escButton.addTarget(self, action: #selector(handleEsc), for: .touchUpInside)

        configureCompactKeyButton(tabButton, title: "Tab", systemImage: nil, accessibility: NSLocalizedString("Tab", comment: "Keyboard toolbar Tab key"))
        tabButton.addTarget(self, action: #selector(handleTab), for: .touchUpInside)

        configureCompactKeyButton(
            pasteButton,
            title: NSLocalizedString("Paste", comment: "Keyboard toolbar Paste button"),
            systemImage: "doc.on.clipboard",
            accessibility: NSLocalizedString("Paste Clipboard", comment: "Floating control item")
        )
        pasteButton.addTarget(self, action: #selector(handlePaste), for: .touchUpInside)

        leftStack.axis = .horizontal
        leftStack.alignment = .center
        leftStack.spacing = 6
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        leftStack.addArrangedSubview(escButton)
        leftStack.addArrangedSubview(tabButton)
        leftStack.addArrangedSubview(pasteButton)
        blurView.contentView.addSubview(leftStack)

        compositionPill.backgroundColor = UIColor.tintColor.withAlphaComponent(0.16)
        compositionPill.layer.cornerRadius = 12
        compositionPill.layer.cornerCurve = .continuous
        compositionPill.layer.borderWidth = 0.5
        compositionPill.layer.borderColor = UIColor.tintColor.withAlphaComponent(0.32).cgColor
        compositionPill.isHidden = true
        compositionPill.alpha = 0
        compositionPill.translatesAutoresizingMaskIntoConstraints = false

        compositionLabel.font = .systemFont(ofSize: 13, weight: .medium)
        compositionLabel.textColor = .label
        compositionLabel.lineBreakMode = .byTruncatingHead
        compositionLabel.translatesAutoresizingMaskIntoConstraints = false
        compositionPill.addSubview(compositionLabel)
        blurView.contentView.addSubview(compositionPill)

        let hideImg = UIImage(systemName: "keyboard.chevron.compact.down") ?? UIImage(systemName: "keyboard")
        dismissButton.setImage(hideImg, for: .normal)
        dismissButton.tintColor = .label
        dismissButton.backgroundColor = UIColor.secondarySystemFill
        dismissButton.layer.cornerRadius = 8
        dismissButton.layer.cornerCurve = .continuous
        dismissButton.accessibilityLabel = NSLocalizedString("Hide Keyboard", comment: "Dismiss keyboard toolbar button")
        dismissButton.translatesAutoresizingMaskIntoConstraints = false
        dismissButton.addTarget(self, action: #selector(handleDismiss), for: .touchUpInside)
        blurView.contentView.addSubview(dismissButton)

        NSLayoutConstraint.activate([
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),

            topDivider.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor),
            topDivider.topAnchor.constraint(equalTo: blurView.contentView.topAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 0.5),

            leftStack.leadingAnchor.constraint(equalTo: blurView.contentView.safeAreaLayoutGuide.leadingAnchor, constant: 8),
            leftStack.centerYAnchor.constraint(equalTo: blurView.contentView.centerYAnchor),

            dismissButton.trailingAnchor.constraint(equalTo: blurView.contentView.safeAreaLayoutGuide.trailingAnchor, constant: -8),
            dismissButton.centerYAnchor.constraint(equalTo: blurView.contentView.centerYAnchor),
            dismissButton.widthAnchor.constraint(equalToConstant: 36),
            dismissButton.heightAnchor.constraint(equalToConstant: 28),

            compositionPill.centerXAnchor.constraint(greaterThanOrEqualTo: leftStack.trailingAnchor, constant: 8),
            compositionPill.leadingAnchor.constraint(greaterThanOrEqualTo: leftStack.trailingAnchor, constant: 8),
            compositionPill.trailingAnchor.constraint(lessThanOrEqualTo: dismissButton.leadingAnchor, constant: -8),
            compositionPill.centerYAnchor.constraint(equalTo: blurView.contentView.centerYAnchor),
            compositionPill.heightAnchor.constraint(equalToConstant: 24),

            compositionLabel.leadingAnchor.constraint(equalTo: compositionPill.leadingAnchor, constant: 9),
            compositionLabel.trailingAnchor.constraint(equalTo: compositionPill.trailingAnchor, constant: -9),
            compositionLabel.centerYAnchor.constraint(equalTo: compositionPill.centerYAnchor),
        ])
    }

    private func configureCompactKeyButton(
        _ button: UIButton,
        title: String,
        systemImage: String?,
        accessibility: String
    ) {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = UIColor.secondarySystemFill
        config.baseForegroundColor = UIColor.label
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 9, bottom: 4, trailing: 9)
        if let systemImage {
            config.image = UIImage(systemName: systemImage, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
            config.imagePadding = 4
        }
        var attr = AttributedString(title)
        attr.font = .systemFont(ofSize: 12.5, weight: .semibold)
        config.attributedTitle = attr
        button.configuration = config
        button.accessibilityLabel = accessibility
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    func updateMarkedTextPreview(_ markedText: String?) {
        let cleaned = (markedText ?? "")
            .replacingOccurrences(of: VirtualAppDirectKeyboardRouter.sentinel, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let shouldShow = !cleaned.isEmpty
        if shouldShow {
            compositionLabel.text = cleaned
        }

        // Off-window guard: never run UIView animations when detached (prevents NSISEngine crashes).
        guard window != nil, superview != nil else {
            compositionPill.isHidden = !shouldShow
            compositionPill.alpha = shouldShow ? 1 : 0
            return
        }

        if shouldShow {
            if compositionPill.isHidden {
                compositionPill.isHidden = false
                compositionPill.alpha = 0
                UIView.animate(withDuration: 0.14) {
                    self.compositionPill.alpha = 1
                }
            }
        } else if !compositionPill.isHidden {
            UIView.animate(withDuration: 0.12, animations: {
                self.compositionPill.alpha = 0
            }, completion: { _ in
                if self.compositionPill.alpha == 0 {
                    self.compositionPill.isHidden = true
                    self.compositionLabel.text = nil
                }
            })
        }
    }

    @objc private func handleEsc() {
        ScrcpyHaptics.lightImpact()
        onTapEsc?()
    }

    @objc private func handleTab() {
        ScrcpyHaptics.lightImpact()
        onTapTab?()
    }

    @objc private func handlePaste() {
        ScrcpyHaptics.lightImpact()
        onTapPaste?()
    }

    @objc private func handleDismiss() {
        ScrcpyHaptics.lightImpact()
        onTapDismiss?()
    }
}

// MARK: - 3. Direct Software Keyboard Proxy UITextView

@MainActor
public final class VirtualAppDirectKeyboardProxyView: UITextView, UITextViewDelegate {
    /// Emits translated Android input actions for committed text / Enter / Backspace / toolbar keys.
    public var onEmitAction: ((VirtualAppDirectKeyboardAction) -> Void)?
    /// Invoked when the proxy gains or loses first-responder (keyboard active) state.
    public var onActiveStateChanged: ((Bool) -> Void)?
    /// Invoked whenever marked (composing) CJK text changes (exposed for UI previews & tests).
    public var onMarkedTextChanged: ((String?) -> Void)?

    private let accessoryToolbar = VirtualAppKeyboardAccessoryBar()
    private var isResettingSentinel = false
    private var lastAppliedFocusState: AndroidInputFocusState?

    public var isDirectKeyboardActive: Bool {
        isFirstResponder
    }

    public override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configureProxy()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureProxy()
    }

    private func configureProxy() {
        delegate = self
        backgroundColor = .clear
        textColor = .clear
        tintColor = .clear
        alpha = 0.01
        isScrollEnabled = false
        isEditable = true
        isSelectable = true
        isUserInteractionEnabled = false
        autocorrectionType = .default
        autocapitalizationType = .sentences
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        returnKeyType = .default
        inputAccessoryView = accessoryToolbar

        accessoryToolbar.onTapEsc = { [weak self] in
            self?.onEmitAction?(.tapKeycode(AndroidKeycode.escape.rawValue))
        }
        accessoryToolbar.onTapTab = { [weak self] in
            self?.onEmitAction?(.tapKeycode(AndroidKeycode.tab.rawValue))
        }
        accessoryToolbar.onTapPaste = { [weak self] in
            guard let text = UIPasteboard.general.string, !text.isEmpty else { return }
            self?.onEmitAction?(.pasteUnicode(text))
        }
        accessoryToolbar.onTapDismiss = { [weak self] in
            self?.deactivateSafely()
        }

        resetToSentinel()
    }

    /// Updates keyboard traits (number pad / phone pad / password non-prediction) from Android focus metadata.
    public func applyFocusState(_ focusState: AndroidInputFocusState?) {
        guard focusState != lastAppliedFocusState else { return }
        lastAppliedFocusState = focusState

        let targetKeyboardType: UIKeyboardType
        let targetAutocorrection: UITextAutocorrectionType
        let targetAutocapitalization: UITextAutocapitalizationType

        if let focusState {
            if focusState.isPassword {
                targetKeyboardType = (focusState.keyboardKind == .number) ? .numberPad : .asciiCapable
                targetAutocorrection = .no
                targetAutocapitalization = .none
            } else {
                targetKeyboardType = focusState.keyboardKind.uiKeyboardType
                targetAutocorrection = (focusState.keyboardKind == .standard) ? .default : .no
                targetAutocapitalization = (focusState.keyboardKind == .standard) ? .sentences : .none
            }
        } else {
            targetKeyboardType = .default
            targetAutocorrection = .default
            targetAutocapitalization = .sentences
        }

        let needsReload = (keyboardType != targetKeyboardType)
            || (autocorrectionType != targetAutocorrection)
            || (autocapitalizationType != targetAutocapitalization)

        keyboardType = targetKeyboardType
        autocorrectionType = targetAutocorrection
        autocapitalizationType = targetAutocapitalization

        if needsReload && isFirstResponder && window != nil {
            reloadInputViews()
        }
    }

    @discardableResult
    public func activate(focusState: AndroidInputFocusState? = nil) -> Bool {
        if let focusState {
            applyFocusState(focusState)
        }
        guard window != nil else { return false }
        if !isFirstResponder {
            resetToSentinel()
            let became = becomeFirstResponder()
            if became {
                onActiveStateChanged?(true)
            }
            return became
        }
        return true
    }

    /// Safely dismisses the software keyboard with off-window guards to prevent `NSISEngine` crashes.
    public func deactivateSafely() {
        accessoryToolbar.updateMarkedTextPreview(nil)
        onMarkedTextChanged?(nil)

        guard window != nil, superview != nil else {
            if isFirstResponder {
                resignFirstResponder()
            }
            resetToSentinel()
            onActiveStateChanged?(false)
            return
        }

        let wasActive = isFirstResponder
        if wasActive {
            resignFirstResponder()
        }
        resetToSentinel()
        if wasActive {
            onActiveStateChanged?(false)
        }
    }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            resetToSentinel()
            onActiveStateChanged?(true)
        }
        return ok
    }

    public override func resignFirstResponder() -> Bool {
        accessoryToolbar.updateMarkedTextPreview(nil)
        onMarkedTextChanged?(nil)
        let ok = super.resignFirstResponder()
        if ok {
            resetToSentinel()
            onActiveStateChanged?(false)
        }
        return ok
    }

    /// Intercepts Backspace:
    /// - During CJK composition (`markedTextRange != nil`), lets iOS delete Pinyin letters locally.
    /// - Outside composition on the sentinel-only buffer, emits exactly ONE `KEYCODE_DEL`
    ///   without calling `super.deleteBackward()` so `textViewDidChange` cannot double-fire.
    public override func deleteBackward() {
        if let marked = markedTextRange, !marked.isEmpty {
            super.deleteBackward()
            syncMarkedTextPreview()
            return
        }

        let current = text ?? ""
        let nonSentinel = current.replacingOccurrences(of: VirtualAppDirectKeyboardRouter.sentinel, with: "")
        if nonSentinel.isEmpty {
            onEmitAction?(.tapKeycode(AndroidKeycode.del.rawValue))
            resetToSentinel()
            return
        }

        super.deleteBackward()
    }

    // MARK: - UITextViewDelegate

    public func textView(
        _ textView: UITextView,
        shouldChangeTextIn range: NSRange,
        replacementText replacement: String
    ) -> Bool {
        guard !isResettingSentinel else { return true }

        // Handle third-party IMEs that delete across the sentinel range directly without calling deleteBackward().
        if markedTextRange == nil, replacement.isEmpty {
            let current = (textView.text ?? "") as NSString
            let afterDelete = current.replacingCharacters(in: range, with: "")
            let remainingClean = afterDelete.replacingOccurrences(of: VirtualAppDirectKeyboardRouter.sentinel, with: "")
            let beforeClean = (textView.text ?? "").replacingOccurrences(of: VirtualAppDirectKeyboardRouter.sentinel, with: "")
            if beforeClean.isEmpty && remainingClean.isEmpty {
                onEmitAction?(.tapKeycode(AndroidKeycode.del.rawValue))
                resetToSentinel()
                return false
            }
        }
        return true
    }

    public func textViewDidChange(_ textView: UITextView) {
        guard !isResettingSentinel else { return }

        // Gate composing CJK / handwriting / swipe text strictly on `markedTextRange`.
        if let marked = markedTextRange, !marked.isEmpty {
            syncMarkedTextPreview()
            return
        }

        accessoryToolbar.updateMarkedTextPreview(nil)
        onMarkedTextChanged?(nil)

        let raw = textView.text ?? ""
        let cleaned = raw.replacingOccurrences(of: VirtualAppDirectKeyboardRouter.sentinel, with: "")

        if raw.isEmpty {
            // Defensive fallback if an IME cleared the sentinel directly.
            onEmitAction?(.tapKeycode(AndroidKeycode.del.rawValue))
            resetToSentinel()
            return
        }

        guard !cleaned.isEmpty else {
            resetToSentinel()
            return
        }

        resetToSentinel()
        let actions = VirtualAppDirectKeyboardRouter.routeCommittedText(cleaned)
        for action in actions {
            onEmitAction?(action)
        }
    }

    public func textViewDidEndEditing(_ textView: UITextView) {
        accessoryToolbar.updateMarkedTextPreview(nil)
        onMarkedTextChanged?(nil)
        resetToSentinel()
        onActiveStateChanged?(false)
    }

    // MARK: - Internal Helpers

    private func syncMarkedTextPreview() {
        guard let marked = markedTextRange, !marked.isEmpty,
              let markedString = text(in: marked) else {
            accessoryToolbar.updateMarkedTextPreview(nil)
            onMarkedTextChanged?(nil)
            return
        }
        let cleaned = markedString.replacingOccurrences(of: VirtualAppDirectKeyboardRouter.sentinel, with: "")
        let value = cleaned.isEmpty ? nil : cleaned
        accessoryToolbar.updateMarkedTextPreview(value)
        onMarkedTextChanged?(value)
    }

    private func resetToSentinel() {
        isResettingSentinel = true
        text = VirtualAppDirectKeyboardRouter.sentinel
        selectedRange = NSRange(location: (VirtualAppDirectKeyboardRouter.sentinel as NSString).length, length: 0)
        isResettingSentinel = false
    }
}
