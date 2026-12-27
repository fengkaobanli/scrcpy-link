//
//  NativeVirtualAppDisplayView.swift
//  Scrcpy Remote
//
//  Native UIKit video display surface backed by `AVSampleBufferDisplayLayer`:
//  - Completely independent of SDL3; each iPadOS window instantiates its own view
//    and hardware decoder layer.
//  - 100% bound to its enclosing `UIWindowScene` bounds with `.resizeAspect` fit.
//  - Full multi-touch tracking (`UITouch` -> unique `pointerId` -> `INJECT_TOUCH_EVENT`).
//  - iPadOS trackpad/scroll-wheel two-finger scroll -> `INJECT_SCROLL_EVENT`.
//  - Hardware keyboard mapping (`UIKeyboardHIDUsage` -> Android keycode / text).
//  - Automatic viewport resize reporting and decode-error recovery.
//

import AVFoundation
import CoreMedia
import SwiftUI
import UIKit

@MainActor
public protocol NativeDisplayStreamInteractiveSession: AnyObject {
    var onVideoSampleBuffer: ((CMSampleBuffer, Bool) -> Void)? { get set }
    var onRequestLayerFlush: (() -> Void)? { get set }
    func handleViewportSizeChanged(_ sizePoints: CGSize, scale: CGFloat)
    nonisolated func currentRemoteVideoSize() -> CGSize
    nonisolated func sendTouch(action: AndroidMotionEventAction, pointerId: UInt64, remotePoint: CGPoint, pressure: Float)
    nonisolated func sendScroll(remotePoint: CGPoint, hScroll: Float, vScroll: Float)
    func sendKeycode(_ keycode: Int32, action: AndroidKeyEventAction, metaState: UInt32)
    func sendText(_ text: String)
    func pasteText(_ text: String)
    nonisolated func resetVideo()
}

extension NativeVirtualAppSession: NativeDisplayStreamInteractiveSession {}

public final class NativeVirtualAppDisplayUIView: UIView {
    public weak var session: (any NativeDisplayStreamInteractiveSession)?
    /// Reports the exact rendered display surface `bounds.size` and `window.screen.scale`
    /// whenever layout or window attachment produces a valid size/scale change.
    public var onViewportBoundsChanged: ((CGSize, CGFloat) -> Void)?

    public let displayLayer: AVSampleBufferDisplayLayer = {
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
        return layer
    }()

    /// Enables the embedded iOS/iPadOS software keyboard proxy & single-tap focus callback.
    /// Must remain `false` for `NativeMainDisplayUnlockRepresentable` (`display_id=0` unlock mini-window).
    public var isDirectKeyboardEnabled: Bool = false {
        didSet {
            if isDirectKeyboardEnabled {
                installDirectKeyboardProxyIfNeeded()
            } else {
                teardownDirectKeyboard()
            }
        }
    }
    /// Reports when the embedded software keyboard proxy becomes active/inactive.
    public var onDirectKeyboardActiveChanged: ((Bool) -> Void)?
    /// Reports a qualifying short single-finger tap (`< 14pt` travel, `< 350ms` duration, zero multi-touch).
    public var onDirectSingleTapEnded: (() -> Void)?

    public var isDirectKeyboardActive: Bool {
        directKeyboardProxy?.isDirectKeyboardActive ?? false
    }

    private var directKeyboardProxy: VirtualAppDirectKeyboardProxyView?
    private var singleTapCandidateTouchID: ObjectIdentifier?
    private var singleTapStartPoint: CGPoint = .zero
    private var singleTapStartTime: CFTimeInterval = 0
    private var singleTapInvalidated: Bool = false

    private var touchPointerMap: [ObjectIdentifier: UInt64] = [:]
    private var lastTouchMoveTimestamps: [UInt64: CFTimeInterval] = [:]
    private let minTouchMoveInterval: CFTimeInterval = 1.0 / 60.0 // Cap 120/240Hz ProMotion flood to crisp 60Hz
    private var nextPointerId: UInt64 = 1
    private var lastReportedBoundsSize: CGSize = .zero
    private var lastReportedScale: CGFloat = 0
    private var isForegroundObserverInstalled = false
    private let layerLock = NSLock()
    private var stallStartTime: CFAbsoluteTime = 0
    private var lastRecoveryTime: CFAbsoluteTime = 0
    public private(set) var trackpadScrollGesture: UIPanGestureRecognizer?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func commonInit() {
        backgroundColor = .black
        clipsToBounds = true
        isUserInteractionEnabled = true
        isMultipleTouchEnabled = true
        layer.addSublayer(displayLayer)

        // Trackpad / mouse scroll wheel support for iPadOS
        let scrollPan = UIPanGestureRecognizer(target: self, action: #selector(handleTrackpadScroll(_:)))
        scrollPan.allowedScrollTypesMask = .all
        scrollPan.maximumNumberOfTouches = 0 // Scroll wheel / indirect trackpad scroll only
        scrollPan.cancelsTouchesInView = false
        addGestureRecognizer(scrollPan)
        trackpadScrollGesture = scrollPan

        if !isForegroundObserverInstalled {
            isForegroundObserverInstalled = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleDidBecomeActive),
                name: UIApplication.didBecomeActiveNotification,
                object: nil
            )
        }
    }

    /// Blocks external ancestor pan/swipe gesture recognizers (e.g. UISheetPresentationController
    /// interactive dismiss pan, UIScrollView pan, or navigation pop gestures) from stealing direct
    /// touch drags on the mirrored display surface while keeping our own indirect trackpad scroll intact.
    public static func shouldBlockExternalGestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        for displayView: UIView
    ) -> Bool {
        if gestureRecognizer.view === displayView {
            return false
        }
        return gestureRecognizer is UIPanGestureRecognizer || gestureRecognizer is UISwipeGestureRecognizer
    }

    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if let trackpadScrollGesture, gestureRecognizer === trackpadScrollGesture {
            return true
        }
        if Self.shouldBlockExternalGestureRecognizer(gestureRecognizer, for: self) {
            return false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    public override var canBecomeFirstResponder: Bool {
        true
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        reportViewportBoundsIfNeeded()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()

        layoutDirectKeyboardProxyAnchor()
        reportViewportBoundsIfNeeded()
    }

    public func setDirectKeyboardActive(_ active: Bool, focusState: AndroidInputFocusState? = nil) {
        guard isDirectKeyboardEnabled else { return }
        if active {
            installDirectKeyboardProxyIfNeeded()
            _ = directKeyboardProxy?.activate(focusState: focusState)
        } else {
            directKeyboardProxy?.deactivateSafely()
        }
    }

    public func teardownDirectKeyboard() {
        directKeyboardProxy?.deactivateSafely()
        directKeyboardProxy?.removeFromSuperview()
        directKeyboardProxy = nil
    }

    private func installDirectKeyboardProxyIfNeeded() {
        guard isDirectKeyboardEnabled, directKeyboardProxy == nil else { return }
        let proxy = VirtualAppDirectKeyboardProxyView(frame: .zero, textContainer: nil)
        proxy.onEmitAction = { [weak self] action in
            self?.dispatchDirectKeyboardAction(action)
        }
        proxy.onActiveStateChanged = { [weak self] active in
            self?.onDirectKeyboardActiveChanged?(active)
        }
        addSubview(proxy)
        directKeyboardProxy = proxy
        layoutDirectKeyboardProxyAnchor()
    }

    private func layoutDirectKeyboardProxyAnchor() {
        guard let proxy = directKeyboardProxy else { return }
        // Anchor inside visible bottom safe area so iOS/iPadOS IME candidates anchor cleanly.
        let safeBottom = safeAreaInsets.bottom
        let anchorY = max(0, bounds.height - safeBottom - 2)
        proxy.frame = CGRect(x: max(0, bounds.width * 0.5 - 1), y: anchorY, width: 2, height: 2)
    }

    private func dispatchDirectKeyboardAction(_ action: VirtualAppDirectKeyboardAction) {
        guard let session else { return }
        switch action {
        case .tapKeycode(let code):
            session.sendKeycode(code, action: .down, metaState: 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(35)) { [weak session] in
                session?.sendKeycode(code, action: .up, metaState: 0)
            }
        case .injectASCII(let text):
            session.sendText(text)
        case .pasteUnicode(let text):
            session.pasteText(text)
        }
    }

    public func reportViewportBoundsIfNeeded(forceNotifyHost: Bool = false) {
        let currentSize = bounds.size
        guard currentSize.width > 120, currentSize.height > 120 else { return }
        let scale = window?.screen.scale ?? UIScreen.main.scale
        let sizeChanged = abs(currentSize.width - lastReportedBoundsSize.width) >= 1
            || abs(currentSize.height - lastReportedBoundsSize.height) >= 1
        let scaleChanged = abs(scale - lastReportedScale) >= 0.1

        guard sizeChanged || scaleChanged || forceNotifyHost else { return }

        if sizeChanged || scaleChanged {
            lastReportedBoundsSize = currentSize
            lastReportedScale = scale
            session?.handleViewportSizeChanged(currentSize, scale: scale)
        }
        if let onViewportBoundsChanged {
            DispatchQueue.main.async {
                onViewportBoundsChanged(currentSize, scale)
            }
        }
    }

    /// Thread-safe background enqueue for uncompressed `CVPixelBuffer` sample buffers.
    /// Mirrors `ScrcpyRuntime.m`'s proven tier-1/tier-2 policy:
    /// - Never flushes on transient backpressure (drops display frame while `VTDecompressionSession`
    ///   keeps all H.264/H.265 reference frames intact).
    /// - Only triggers `flush + resetVideo` if the queue remains stalled continuously for >= 2.0s
    ///   or enters `.failed` state.
    nonisolated public func enqueueDecodedFrame(_ sampleBuffer: CMSampleBuffer, flushFirst: Bool) {
        layerLock.lock()
        var needsVideoReset = false
        let now = CFAbsoluteTimeGetCurrent()

        let layer = displayLayer
        if #available(iOS 17.0, *) {
            let renderer = layer.sampleBufferRenderer
            if flushFirst || renderer.status == .failed {
                if renderer.status == .failed && (now - lastRecoveryTime) > 1.5 {
                    lastRecoveryTime = now
                    needsVideoReset = true
                }
                renderer.flush()
                stallStartTime = 0
            }
            if !renderer.isReadyForMoreMediaData {
                if stallStartTime == 0 {
                    stallStartTime = now
                } else if (now - stallStartTime) >= 2.0 && (now - lastRecoveryTime) > 1.5 {
                    renderer.flush()
                    stallStartTime = 0
                    lastRecoveryTime = now
                    needsVideoReset = true
                }
                layerLock.unlock()
                if needsVideoReset {
                    let target = session
                    target?.resetVideo()
                }
                return
            }
            stallStartTime = 0
            renderer.enqueue(sampleBuffer)
            if renderer.status == .failed {
                renderer.flush()
            }
        } else {
            if flushFirst || layer.status == .failed {
                if layer.status == .failed && (now - lastRecoveryTime) > 1.5 {
                    lastRecoveryTime = now
                    needsVideoReset = true
                }
                layer.flush()
                stallStartTime = 0
            }
            if !layer.isReadyForMoreMediaData {
                if stallStartTime == 0 {
                    stallStartTime = now
                } else if (now - stallStartTime) >= 2.0 && (now - lastRecoveryTime) > 1.5 {
                    layer.flush()
                    stallStartTime = 0
                    lastRecoveryTime = now
                    needsVideoReset = true
                }
                layerLock.unlock()
                if needsVideoReset {
                    let target = session
                    target?.resetVideo()
                }
                return
            }
            stallStartTime = 0
            layer.enqueue(sampleBuffer)
            if layer.status == .failed {
                layer.flush()
            }
        }
        layerLock.unlock()

        if needsVideoReset {
            let target = session
            target?.resetVideo()
        }
    }

    public func flushLayer() {
        layerLock.lock()
        defer { layerLock.unlock() }
        if #available(iOS 17.0, *) {
            displayLayer.sampleBufferRenderer.flush()
        } else {
            displayLayer.flush()
        }
    }

    @objc private func handleDidBecomeActive() {
        if displayLayer.status == .failed {
            displayLayer.flush()
            session?.resetVideo()
        }
    }

    // MARK: - Coordinate Mapping

    private func mappedRemotePoint(for locationInView: CGPoint) -> CGPoint? {
        guard let session else { return nil }
        let remoteSize = session.currentRemoteVideoSize()
        guard remoteSize.width > 0, remoteSize.height > 0 else {
            return nil
        }
        return IPadWindowViewportCalculator.mapWindowPointToRemoteFrame(
            point: locationInView,
            windowBounds: bounds,
            remoteFrameSize: remoteSize
        )
    }

    // MARK: - Multi-Touch Handling

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if isDirectKeyboardEnabled {
            let activeCount = event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? touches.count
            if activeCount == 1, touches.count == 1, let firstTouch = touches.first, touchPointerMap.isEmpty {
                singleTapCandidateTouchID = ObjectIdentifier(firstTouch)
                singleTapStartPoint = firstTouch.location(in: self)
                singleTapStartTime = CACurrentMediaTime()
                singleTapInvalidated = false
            } else {
                singleTapInvalidated = true
                singleTapCandidateTouchID = nil
            }
        }

        for touch in touches {
            let key = ObjectIdentifier(touch)
            let pid: UInt64
            if let existing = touchPointerMap[key] {
                pid = existing
            } else {
                pid = nextPointerId
                nextPointerId += 1
                if nextPointerId > 1_000_000 { nextPointerId = 1 }
                touchPointerMap[key] = pid
            }
            guard let remotePt = mappedRemotePoint(for: touch.location(in: self)) else { continue }
            session?.sendTouch(action: .down, pointerId: pid, remotePoint: remotePt, pressure: 1.0)
        }
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if isDirectKeyboardEnabled, let candidateID = singleTapCandidateTouchID, !singleTapInvalidated {
            for touch in touches where ObjectIdentifier(touch) == candidateID {
                let loc = touch.location(in: self)
                let dist = hypot(loc.x - singleTapStartPoint.x, loc.y - singleTapStartPoint.y)
                if dist >= 14.0 {
                    singleTapInvalidated = true
                }
            }
        }

        let now = CACurrentMediaTime()
        for touch in touches {
            let key = ObjectIdentifier(touch)
            guard let pid = touchPointerMap[key] else { continue }
            if let last = lastTouchMoveTimestamps[pid], (now - last) < minTouchMoveInterval {
                continue
            }
            guard let remotePt = mappedRemotePoint(for: touch.location(in: self)) else { continue }
            lastTouchMoveTimestamps[pid] = now
            session?.sendTouch(action: .move, pointerId: pid, remotePoint: remotePt, pressure: 1.0)
        }
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        var didCompleteShortSingleTap = false
        if isDirectKeyboardEnabled, let candidateID = singleTapCandidateTouchID {
            for touch in touches where ObjectIdentifier(touch) == candidateID {
                let loc = touch.location(in: self)
                let dist = hypot(loc.x - singleTapStartPoint.x, loc.y - singleTapStartPoint.y)
                let duration = CACurrentMediaTime() - singleTapStartTime
                if !singleTapInvalidated && dist < 14.0 && duration < 0.35 {
                    didCompleteShortSingleTap = true
                }
                singleTapCandidateTouchID = nil
                singleTapInvalidated = false
            }
        }

        for touch in touches {
            let key = ObjectIdentifier(touch)
            guard let pid = touchPointerMap.removeValue(forKey: key) else { continue }
            lastTouchMoveTimestamps.removeValue(forKey: pid)
            guard let remotePt = mappedRemotePoint(for: touch.location(in: self)) else { continue }
            session?.sendTouch(action: .up, pointerId: pid, remotePoint: remotePt, pressure: 0.0)
        }

        if didCompleteShortSingleTap {
            onDirectSingleTapEnded?()
        }
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        singleTapCandidateTouchID = nil
        singleTapInvalidated = true

        for touch in touches {
            let key = ObjectIdentifier(touch)
            guard let pid = touchPointerMap.removeValue(forKey: key) else { continue }
            lastTouchMoveTimestamps.removeValue(forKey: pid)
            guard let remotePt = mappedRemotePoint(for: touch.location(in: self)) else { continue }
            session?.sendTouch(action: .up, pointerId: pid, remotePoint: remotePt, pressure: 0.0)
        }
    }

    // MARK: - iPadOS Trackpad / Scroll Wheel

    @objc private func handleTrackpadScroll(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .changed else { return }
        let translation = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        guard let remotePt = mappedRemotePoint(for: gesture.location(in: self)) else { return }

        // Scale points to Android scroll ticks within [-16, 16]
        let hScroll = max(-16.0, min(16.0, Float(translation.x / 24.0)))
        let vScroll = max(-16.0, min(16.0, Float(translation.y / 24.0)))
        guard abs(hScroll) > 0.01 || abs(vScroll) > 0.01 else { return }
        session?.sendScroll(remotePoint: remotePt, hScroll: hScroll, vScroll: vScroll)
    }

    // MARK: - Hardware Keyboard Support (iPad Magic Keyboard / Bluetooth Keyboard)

    public override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }

            // Cmd+V pastes iPad clipboard into the Android virtual app
            if key.modifierFlags.contains(.command) && key.keyCode == .keyboardV {
                if let text = UIPasteboard.general.string, !text.isEmpty {
                    session?.pasteText(text)
                }
                handled = true
                continue
            }

            if let androidCode = Self.androidKeycode(for: key.keyCode) {
                session?.sendKeycode(androidCode, action: .down, metaState: 0)
                handled = true
            } else if !key.characters.isEmpty,
                      !key.modifierFlags.contains(.command),
                      !key.modifierFlags.contains(.control) {
                session?.sendText(key.characters)
                handled = true
            }
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }

    public override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }
            if let androidCode = Self.androidKeycode(for: key.keyCode) {
                session?.sendKeycode(androidCode, action: .up, metaState: 0)
                handled = true
            }
        }
        if !handled {
            super.pressesEnded(presses, with: event)
        }
    }

    private static func androidKeycode(for usage: UIKeyboardHIDUsage) -> Int32? {
        switch usage {
        case .keyboardReturnOrEnter, .keypadEnter:
            return AndroidKeycode.enter.rawValue
        case .keyboardDeleteOrBackspace:
            return AndroidKeycode.del.rawValue
        case .keyboardDeleteForward:
            return AndroidKeycode.forwardDel.rawValue
        case .keyboardTab:
            return AndroidKeycode.tab.rawValue
        case .keyboardEscape:
            return AndroidKeycode.back.rawValue
        case .keyboardUpArrow:
            return AndroidKeycode.dpadUp.rawValue
        case .keyboardDownArrow:
            return AndroidKeycode.dpadDown.rawValue
        case .keyboardLeftArrow:
            return AndroidKeycode.dpadLeft.rawValue
        case .keyboardRightArrow:
            return AndroidKeycode.dpadRight.rawValue
        default:
            return nil
        }
    }
}

// MARK: - SwiftUI Representable Bridge

struct NativeVirtualAppDisplayRepresentable: UIViewRepresentable {
    @ObservedObject var session: NativeVirtualAppSession
    var onResolveWindow: ((UIWindow?) -> Void)?
    var onResolveDisplayView: ((NativeVirtualAppDisplayUIView?) -> Void)?
    var onViewportBoundsChanged: ((CGSize, CGFloat) -> Void)?
    var onDirectKeyboardActiveChanged: ((Bool) -> Void)?
    var onDirectSingleTapEnded: (() -> Void)?

    func makeUIView(context: Context) -> NativeVirtualAppDisplayUIView {
        let view = NativeVirtualAppDisplayUIView()
        view.session = session
        view.isDirectKeyboardEnabled = true
        view.onViewportBoundsChanged = onViewportBoundsChanged
        view.onDirectKeyboardActiveChanged = onDirectKeyboardActiveChanged
        view.onDirectSingleTapEnded = onDirectSingleTapEnded
        session.onVideoSampleBuffer = { [weak view] sampleBuffer, flushFirst in
            view?.enqueueDecodedFrame(sampleBuffer, flushFirst: flushFirst)
        }
        session.onRequestLayerFlush = { [weak view] in
            view?.flushLayer()
        }
        onResolveDisplayView?(view)
        return view
    }

    func updateUIView(_ uiView: NativeVirtualAppDisplayUIView, context: Context) {
        uiView.session = session
        uiView.isDirectKeyboardEnabled = true
        uiView.onViewportBoundsChanged = onViewportBoundsChanged
        uiView.onDirectKeyboardActiveChanged = onDirectKeyboardActiveChanged
        uiView.onDirectSingleTapEnded = onDirectSingleTapEnded
        onResolveDisplayView?(uiView)
        if let win = uiView.window {
            onResolveWindow?(win)
        }
        uiView.reportViewportBoundsIfNeeded()
    }

    static func dismantleUIView(_ uiView: NativeVirtualAppDisplayUIView, coordinator: ()) {
        uiView.onViewportBoundsChanged = nil
        uiView.onDirectKeyboardActiveChanged = nil
        uiView.onDirectSingleTapEnded = nil
        uiView.teardownDirectKeyboard()
        uiView.flushLayer()
    }
}

struct NativeMainDisplayUnlockRepresentable: UIViewRepresentable {
    @ObservedObject var session: NativeMainDisplayUnlockSession

    func makeUIView(context: Context) -> NativeVirtualAppDisplayUIView {
        let view = NativeVirtualAppDisplayUIView()
        view.session = session
        session.onVideoSampleBuffer = { [weak view] sampleBuffer, flushFirst in
            view?.enqueueDecodedFrame(sampleBuffer, flushFirst: flushFirst)
        }
        session.onRequestLayerFlush = { [weak view] in
            view?.flushLayer()
        }
        return view
    }

    func updateUIView(_ uiView: NativeVirtualAppDisplayUIView, context: Context) {
        uiView.session = session
        if session.onVideoSampleBuffer == nil {
            session.onVideoSampleBuffer = { [weak uiView] sampleBuffer, flushFirst in
                uiView?.enqueueDecodedFrame(sampleBuffer, flushFirst: flushFirst)
            }
        }
        if session.onRequestLayerFlush == nil {
            session.onRequestLayerFlush = { [weak uiView] in
                uiView?.flushLayer()
            }
        }
    }

    static func dismantleUIView(_ uiView: NativeVirtualAppDisplayUIView, coordinator: ()) {
        uiView.flushLayer()
    }
}
