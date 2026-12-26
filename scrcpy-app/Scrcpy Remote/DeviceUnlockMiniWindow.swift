//
//  DeviceUnlockMiniWindow.swift
//  Scrcpy Remote
//
//  Pre-launch Android lockscreen detection, SDL-free main-display (`display_id=0`)
//  unlock mini-window, and automatic dismiss-and-resume coordinator:
//  - `AndroidLockStateProbe`: Single-roundtrip lock-free `ADBPOSIXSocket` probe combining
//    `dumpsys window`, `dumpsys trust`, and `dumpsys power` (never touches `ADBClient.commandLock`).
//  - `NativeMainDisplayUnlockSession`: Lightweight SDL-free `display_id=0` mirror reusing
//    `scrcpy-server-v52`, `NativeHardwareVideoDecoder`, and `NativeVirtualAppDisplayUIView`.
//  - `DeviceUnlockCoordinator`: Per-serial deduplicating gate with 0.8s single-flight unlock
//    polling, 200ms encoder release grace window, and automatic continuation of queued launches.
//  - `DeviceUnlockMiniWindowView`: Compact portrait sheet / inline overlay with direct touch,
//    wake-and-swipe helper, ephemeral `SecureField` PIN/password fallback (for `FLAG_SECURE`
//    black screens on ColorOS / HyperOS / One UI), and a "Skip & Open Anyway" escape hatch.
//

import AVFoundation
import CoreMedia
import Foundation
import SwiftUI
import UIKit

// MARK: - 1. Lock-Free Android Lockscreen State Probe

public enum AndroidDeviceLockState: Equatable, Sendable {
    case unlocked
    case asleepNoLock
    case locked
    case unknown
}

public enum AndroidLockStateProbe {
    /// Single combined shell command querying lightweight window policy keyguard, trust lock, and power wakefulness.
    /// Uses `dumpsys window policy` (instead of full multi-MB `dumpsys window`) so HyperOS / Android 15–17
    /// responds in tens of milliseconds without hitting socket read timeouts.
    public static let combinedProbeShellCommand: String =
        "dumpsys window policy 2>/dev/null | grep -E 'mDreamingLockscreen=|isStatusBarKeyguard=|mShowingLockscreen=|mShowingKeyguard=|isKeyguardShowing=' | head -n 10; " +
        "echo '---TRUST---'; " +
        "dumpsys trust 2>/dev/null | grep -E 'deviceLocked=|mShowingKeyguard|locked=|user=0' | head -n 8; " +
        "echo '---POWER---'; " +
        "dumpsys power 2>/dev/null | grep -E 'mWakefulness=|Display Power: state=' | head -n 4"

    /// Pure parser tested across AOSP, ColorOS, HyperOS, OriginOS, and One UI Android 14–17 outputs.
    public static func parseLockState(fromCombinedOutput output: String) -> AndroidDeviceLockState {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unknown }

        var windowSection = ""
        var trustSection = ""
        var powerSection = ""

        if let trustRange = trimmed.range(of: "---TRUST---") {
            windowSection = String(trimmed[..<trustRange.lowerBound])
            let afterTrust = String(trimmed[trustRange.upperBound...])
            if let powerRange = afterTrust.range(of: "---POWER---") {
                trustSection = String(afterTrust[..<powerRange.lowerBound])
                powerSection = String(afterTrust[powerRange.upperBound...])
            } else {
                trustSection = afterTrust
            }
        } else {
            windowSection = trimmed
            trustSection = trimmed
            powerSection = trimmed
        }

        var sawExplicitLocked = false
        var sawExplicitUnlocked = false

        // 1. Parse WindowManager / Keyguard flags
        let windowLockKeys = [
            "mdreaminglockscreen=",
            "isstatusbarkeyguard=",
            "mshowinglockscreen=",
            "mshowingkeyguard=",
            "iskeyguardshowing="
        ]
        for rawLine in windowSection.components(separatedBy: .newlines) {
            let line = rawLine.lowercased()
            for key in windowLockKeys {
                guard let keyRange = line.range(of: key) else { continue }
                let value = String(line[keyRange.upperBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if value.hasPrefix("true") {
                    sawExplicitLocked = true
                } else if value.hasPrefix("false") {
                    sawExplicitUnlocked = true
                }
            }
        }

        // 2. Parse TrustManager lines (strictly scope multi-user lines to user 0)
        for rawLine in trustSection.components(separatedBy: .newlines) {
            let line = rawLine.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            // Skip non-primary user entries (e.g. "User 10" or "user=999") so a locked work/clone
            // profile never falsely triggers a full-device unlock prompt.
            if let userRange = line.range(of: #"user[=:\s]+(\d+)"#, options: .regularExpression) {
                let token = String(line[userRange])
                let digits = token.filter(\.isNumber)
                if !digits.isEmpty && digits != "0" {
                    continue
                }
            }

            if line.contains("devicelocked=1") || line.contains("devicelocked=true")
                || line.contains("mshowingkeyguard=true") {
                sawExplicitLocked = true
            } else if line.contains("devicelocked=0") || line.contains("devicelocked=false")
                || line.contains("mshowingkeyguard=false") {
                sawExplicitUnlocked = true
            }

            if let lockedRange = line.range(of: #"(?:^|[\s,(])locked=(true|false|1|0)"#, options: .regularExpression) {
                let match = String(line[lockedRange])
                if match.hasSuffix("=true") || match.hasSuffix("=1") {
                    sawExplicitLocked = true
                } else if match.hasSuffix("=false") || match.hasSuffix("=0") {
                    sawExplicitUnlocked = true
                }
            }
        }

        // 3. Parse PowerManager wakefulness / display state
        var isAwake: Bool? = nil
        for rawLine in powerSection.components(separatedBy: .newlines) {
            let line = rawLine.lowercased()
            if line.contains("mwakefulness=awake") {
                isAwake = true
            } else if line.contains("mwakefulness=asleep")
                || line.contains("mwakefulness=dozing")
                || line.contains("mwakefulness=dreaming") {
                isAwake = false
            } else if isAwake == nil {
                if line.contains("display power: state=on") {
                    isAwake = true
                } else if line.contains("display power: state=off") || line.contains("display power: state=doze") {
                    isAwake = false
                }
            }
        }

        if sawExplicitLocked {
            return .locked
        }
        if sawExplicitUnlocked {
            if isAwake == false {
                return .asleepNoLock
            }
            return .unlocked
        }
        return .unknown
    }

    /// Executes a single lock-free `ADBPOSIXSocket` shell probe (never touches `ADBClient.commandLock`).
    public static func probe(
        serial: String,
        listenPort: Int,
        timeoutSeconds: Double = 1.5
    ) -> AndroidDeviceLockState {
        guard !serial.isEmpty, listenPort > 0 else { return .unknown }
        guard let output = runLockFreeShell(
            serial: serial,
            listenPort: listenPort,
            command: combinedProbeShellCommand,
            timeoutSeconds: timeoutSeconds
        ) else {
            return .unknown
        }
        return parseLockState(fromCombinedOutput: output)
    }

    /// Sends `KEYCODE_WAKEUP` (224) over an isolated `ADBPOSIXSocket`.
    public static func wakeScreen(serial: String, listenPort: Int) {
        guard !serial.isEmpty, listenPort > 0 else { return }
        _ = runLockFreeShell(
            serial: serial,
            listenPort: listenPort,
            command: "input keyevent 224",
            timeoutSeconds: 1.5
        )
    }

    /// Sends `KEYCODE_WAKEUP` followed by an upward swipe to dismiss the lock curtain / summon the PIN bouncer.
    public static func wakeAndSwipeUp(
        serial: String,
        listenPort: Int,
        screenWidth: Int = 1080,
        screenHeight: Int = 2400
    ) {
        guard !serial.isEmpty, listenPort > 0 else { return }
        let w = max(360, screenWidth)
        let h = max(640, screenHeight)
        let midX = w / 2
        let startY = Int(Double(h) * 0.82)
        let endY = Int(Double(h) * 0.24)
        let cmd = "input keyevent 224; sleep 0.14; input swipe \(midX) \(startY) \(midX) \(endY) 240"
        _ = runLockFreeShell(
            serial: serial,
            listenPort: listenPort,
            command: cmd,
            timeoutSeconds: 2.0
        )
    }

    /// Fallback lock-free shell passcode submission (`input text` + `KEYCODE_ENTER`).
    /// Never logs or persists any character of `passcode`.
    public static func submitPasscodeViaShell(serial: String, listenPort: Int, passcode: String) {
        guard !serial.isEmpty, listenPort > 0, !passcode.isEmpty else { return }
        // Escape for Android `/system/bin/sh` single-quoted string and `input text` `%s` space syntax.
        let spaceEscaped = passcode.replacingOccurrences(of: " ", with: "%s")
        let singleQuoted = "'" + spaceEscaped.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let cmd = "input text \(singleQuoted) && input keyevent 66"
        _ = runLockFreeShell(
            serial: serial,
            listenPort: listenPort,
            command: cmd,
            timeoutSeconds: 2.0
        )
    }

    public static func runLockFreeShell(
        serial: String,
        listenPort: Int,
        command: String,
        timeoutSeconds: Double = 1.5
    ) -> String? {
        let clampedTimeout = max(0.2, timeoutSeconds)
        let deadline = CFAbsoluteTimeGetCurrent() + clampedTimeout
        guard let sock = try? ADBPOSIXSocket.connectLocalADB(port: listenPort, timeoutSeconds: clampedTimeout) else {
            return nil
        }
        defer { sock.close() }
        do {
            try sock.switchTransport(serial: serial)
            let beforeSendRemaining = deadline - CFAbsoluteTimeGetCurrent()
            guard beforeSendRemaining > 0.02 else { return nil }
            sock.setReadTimeout(seconds: beforeSendRemaining)
            try sock.sendADBRequest("shell:\(command)")
            var collected = Data()
            while true {
                let remaining = deadline - CFAbsoluteTimeGetCurrent()
                guard remaining > 0.02 else { break }
                sock.setReadTimeout(seconds: remaining)
                guard let chunk = sock.readChunk(maxBytes: 2048) else { break }
                collected.append(chunk)
                if collected.count > 16_384 { break }
            }
            return String(decoding: collected, as: UTF8.self)
        } catch {
            return nil
        }
    }
}

// MARK: - 2. Lightweight SDL-Free Main-Display (`display_id=0`) Unlock Mirror Session

@MainActor
public final class NativeMainDisplayUnlockSession: ObservableObject, NativeDisplayStreamInteractiveSession {
    public enum State: Equatable {
        case idle
        case connecting
        case streaming
        case failed(String)

        public var isStreaming: Bool {
            if case .streaming = self { return true }
            return false
        }
    }

    @Published public private(set) var state: State = .idle
    @Published public private(set) var videoSize: CGSize = .zero

    public var onVideoSampleBuffer: ((CMSampleBuffer, Bool) -> Void)? {
        didSet { runtime.setSampleBufferHandler(onVideoSampleBuffer) }
    }
    public var onRequestLayerFlush: (() -> Void)?

    private final class RuntimeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = true
        private var generation: UInt64 = 0
        private var videoSize: CGSize = .zero
        private var controlSocket: ADBPOSIXSocket?
        private var onDecoded: ((CMSampleBuffer, Bool) -> Void)?

        func beginNewGeneration() -> UInt64 {
            lock.lock()
            stopped = false
            generation &+= 1
            let g = generation
            lock.unlock()
            return g
        }

        func markStopped() -> UInt64 {
            lock.lock()
            stopped = true
            generation &+= 1
            controlSocket = nil
            let g = generation
            lock.unlock()
            return g
        }

        func isActive(generation expected: UInt64) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return !stopped && generation == expected
        }

        func setVideoSize(_ size: CGSize) {
            lock.lock()
            videoSize = size
            lock.unlock()
        }

        func currentVideoSize() -> CGSize {
            lock.lock()
            defer { lock.unlock() }
            return videoSize
        }

        func setControlSocket(_ sock: ADBPOSIXSocket?) {
            lock.lock()
            controlSocket = sock
            lock.unlock()
        }

        func currentControlSocket() -> ADBPOSIXSocket? {
            lock.lock()
            defer { lock.unlock() }
            return controlSocket
        }

        func setSampleBufferHandler(_ handler: ((CMSampleBuffer, Bool) -> Void)?) {
            lock.lock()
            onDecoded = handler
            lock.unlock()
        }

        func deliver(_ sample: CMSampleBuffer, flushFirst: Bool) {
            lock.lock()
            let handler = onDecoded
            lock.unlock()
            handler?(sample, flushFirst)
        }
    }

    private let runtime = RuntimeBox()
    private var activeSerial: String = ""
    private var scid: UInt32 = 0
    private var shellSocket: ADBPOSIXSocket?
    private var videoSocket: ADBPOSIXSocket?
    private var controlSocket: ADBPOSIXSocket?

    private let ioQueue = DispatchQueue(label: "com.scrcpy.remote.unlock.io", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.scrcpy.remote.unlock.video", qos: .userInteractive)
    private let ctrlQueue = DispatchQueue(label: "com.scrcpy.remote.unlock.ctrl", qos: .userInteractive)

    public init() {}

    deinit {
        let ownedSCID = scid
        let serial = activeSerial
        let sShell = shellSocket
        let sVideo = videoSocket
        let sCtrl = controlSocket
        if ownedSCID != 0 {
            let scidHex = NativeVirtualAppResourceAllocator.hexSCID(ownedSCID)
            NativeVirtualAppResourceAllocator.shared.releaseSCID(ownedSCID)
            if !serial.isEmpty {
                NativeVirtualAppSession.killRemoteServer(serial: serial, scidHex: scidHex)
            }
        }
        DispatchQueue.global(qos: .utility).async {
            sCtrl?.close()
            sVideo?.close()
            sShell?.close()
        }
    }

    public func start(serial: String) {
        stop()
        guard !serial.isEmpty else {
            state = .failed(NSLocalizedString("Device address is unavailable.", comment: "Unlock mirror missing serial"))
            return
        }

        let gen = runtime.beginNewGeneration()
        activeSerial = serial
        let allocatedSCID = NativeVirtualAppResourceAllocator.shared.allocateSCID()
        scid = allocatedSCID
        state = .connecting

        ioQueue.async { [weak self] in
            self?.runPipeline(serial: serial, scid: allocatedSCID, generation: gen)
        }
    }

    public func stop() {
        _ = runtime.markStopped()
        let ownedSCID = scid
        let serial = activeSerial
        let sShell = shellSocket
        let sVideo = videoSocket
        let sCtrl = controlSocket
        scid = 0
        shellSocket = nil
        videoSocket = nil
        controlSocket = nil
        state = .idle

        DispatchQueue.global(qos: .userInitiated).async {
            sCtrl?.close()
            sVideo?.close()
            sShell?.close()
        }

        if ownedSCID != 0 {
            let scidHex = NativeVirtualAppResourceAllocator.hexSCID(ownedSCID)
            NativeVirtualAppResourceAllocator.shared.releaseSCID(ownedSCID)
            if !serial.isEmpty {
                NativeVirtualAppSession.killRemoteServer(serial: serial, scidHex: scidHex)
            }
        }
    }

    // MARK: - NativeDisplayStreamInteractiveSession

    public func handleViewportSizeChanged(_ sizePoints: CGSize, scale: CGFloat) {
        // Main display resolution is dictated by the physical Android screen; never send RESIZE_DISPLAY.
    }

    nonisolated public func currentRemoteVideoSize() -> CGSize {
        runtime.currentVideoSize()
    }

    nonisolated private func sendControl(_ data: Data) {
        guard let sock = runtime.currentControlSocket() else { return }
        ctrlQueue.async {
            try? sock.writeAll(data)
        }
    }

    nonisolated public func sendTouch(
        action: AndroidMotionEventAction,
        pointerId: UInt64,
        remotePoint: CGPoint,
        pressure: Float
    ) {
        let size = runtime.currentVideoSize()
        guard size.width > 0, size.height > 0 else { return }
        let w = UInt16(max(1, min(Int(UInt16.max), Int(size.width.rounded()))))
        let h = UInt16(max(1, min(Int(UInt16.max), Int(size.height.rounded()))))
        let x = Int32(max(0, min(Int(w) - 1, Int(remotePoint.x.rounded()))))
        let y = Int32(max(0, min(Int(h) - 1, Int(remotePoint.y.rounded()))))
        let pkt = ScrcpyV4ControlMessageEncoder.injectTouch(
            action: action,
            pointerId: pointerId,
            x: x,
            y: y,
            screenWidth: w,
            screenHeight: h,
            pressure: action == .up || action == .cancel ? 0.0 : pressure
        )
        sendControl(pkt)
    }

    nonisolated public func sendScroll(remotePoint: CGPoint, hScroll: Float, vScroll: Float) {
        let size = runtime.currentVideoSize()
        guard size.width > 0, size.height > 0 else { return }
        let w = UInt16(max(1, min(Int(UInt16.max), Int(size.width.rounded()))))
        let h = UInt16(max(1, min(Int(UInt16.max), Int(size.height.rounded()))))
        let x = Int32(max(0, min(Int(w) - 1, Int(remotePoint.x.rounded()))))
        let y = Int32(max(0, min(Int(h) - 1, Int(remotePoint.y.rounded()))))
        let pkt = ScrcpyV4ControlMessageEncoder.injectScroll(
            x: x,
            y: y,
            screenWidth: w,
            screenHeight: h,
            hScroll: hScroll,
            vScroll: vScroll
        )
        sendControl(pkt)
    }

    public func sendKeycode(_ keycode: Int32, action: AndroidKeyEventAction, metaState: UInt32 = 0) {
        sendControl(ScrcpyV4ControlMessageEncoder.injectKeycode(
            action: action,
            keycode: keycode,
            repeatCount: 0,
            metaState: metaState
        ))
    }

    public func tapKeycode(_ keycode: Int32, holdMs: Int = 35) {
        sendKeycode(keycode, action: .down)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(holdMs)) { [weak self] in
            self?.sendKeycode(keycode, action: .up)
        }
    }

    public func sendText(_ text: String) {
        guard !text.isEmpty else { return }
        let isSimpleASCII = text.unicodeScalars.allSatisfy { $0.isASCII && $0.value >= 0x20 && $0.value <= 0x7E }
        if isSimpleASCII && text.utf8.count <= ScrcpyV4ControlMessageEncoder.maxInjectTextBytes {
            sendControl(ScrcpyV4ControlMessageEncoder.injectText(text))
        } else {
            pasteText(text)
        }
    }

    public func pasteText(_ text: String) {
        guard !text.isEmpty else { return }
        let seq = UInt64(Date().timeIntervalSince1970 * 1000)
        sendControl(ScrcpyV4ControlMessageEncoder.setClipboard(sequence: seq, text: text, paste: true))
    }

    nonisolated public func resetVideo() {
        sendControl(ScrcpyV4ControlMessageEncoder.resetVideo())
    }

    /// Wakes the phone and performs an upward swipe to reveal the PIN/pattern keypad.
    public func wakeAndSwipeUp() {
        let serial = activeSerial
        let listenPort = Int(ADBClient.shared().listenPort)
        let curSize = runtime.currentVideoSize()
        let w = curSize.width > 100 ? Int(curSize.width) : 1080
        let h = curSize.height > 100 ? Int(curSize.height) : 2400

        // Also inject a touch swipe via control channel if already streaming for ultra-low latency
        if runtime.currentControlSocket() != nil && curSize.width > 100 && curSize.height > 100 {
            let midX = curSize.width * 0.5
            let startY = curSize.height * 0.84
            let endY = curSize.height * 0.24
            let pid: UInt64 = 9991
            sendTouch(action: .down, pointerId: pid, remotePoint: CGPoint(x: midX, y: startY), pressure: 1.0)
            for step in 1...6 {
                let frac = CGFloat(step) / 6.0
                let y = startY + (endY - startY) * frac
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(step * 28)) { [weak self] in
                    self?.sendTouch(action: .move, pointerId: pid, remotePoint: CGPoint(x: midX, y: y), pressure: 1.0)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(210)) { [weak self] in
                self?.sendTouch(action: .up, pointerId: pid, remotePoint: CGPoint(x: midX, y: endY), pressure: 0.0)
            }
        }

        DispatchQueue.global(qos: .userInitiated).async {
            AndroidLockStateProbe.wakeAndSwipeUp(serial: serial, listenPort: listenPort, screenWidth: w, screenHeight: h)
        }
    }

    /// Submits a user-entered PIN / password to unlock the lockscreen bouncer without logging or storing it.
    public func submitPasscode(_ passcode: String) {
        guard !passcode.isEmpty else { return }
        let serial = activeSerial
        let listenPort = Int(ADBClient.shared().listenPort)
        let hasControl = (runtime.currentControlSocket() != nil)

        if hasControl {
            // Wake + ensure bouncer is open, then inject text + Enter over scrcpy control channel
            let isSimpleASCII = passcode.unicodeScalars.allSatisfy { $0.isASCII && $0.value >= 0x20 && $0.value <= 0x7E }
            if isSimpleASCII {
                sendControl(ScrcpyV4ControlMessageEncoder.injectText(passcode))
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120)) { [weak self] in
                    self?.tapKeycode(AndroidKeycode.enter.rawValue)
                }
                return
            }
        }

        DispatchQueue.global(qos: .userInitiated).async {
            AndroidLockStateProbe.submitPasscodeViaShell(serial: serial, listenPort: listenPort, passcode: passcode)
        }
    }

    // MARK: - Background Streaming Pipeline

    nonisolated private func runPipeline(serial: String, scid: UInt32, generation: UInt64) {
        guard runtime.isActive(generation: generation) else { return }

        let adb = ADBClient.shared()
        guard adb.ensureADBLaunched() else {
            fail(NSLocalizedString("Local ADB service failed to start.", comment: "ADB start error"), generation: generation)
            return
        }
        let listenPort = Int(adb.listenPort)
        guard listenPort > 0 else {
            fail(NSLocalizedString("Local ADB daemon port is unavailable.", comment: "ADB port error"), generation: generation)
            return
        }

        do {
            try NativeScrcpyServerDeployer.shared.ensureDeviceReadyAndServerDeployed(
                serial: serial,
                listenPort: listenPort
            )
        } catch {
            fail(error.localizedDescription, generation: generation)
            return
        }
        guard runtime.isActive(generation: generation) else { return }

        let config = ScrcpyV4ServerLaunchConfig.mainDisplayUnlockConfig(scid: scid)
        let shellCmd = config.buildShellCommand()
        let socketName = NativeVirtualAppResourceAllocator.socketName(forSCID: scid)

        let openedShell: ADBPOSIXSocket
        do {
            openedShell = try ADBPOSIXSocket.connectLocalADB(port: listenPort, timeoutSeconds: 5.0)
            try openedShell.switchTransport(serial: serial)
            try openedShell.sendADBRequest("shell:\(shellCmd)")
            openedShell.setReadTimeout(seconds: 0)
        } catch {
            fail(error.localizedDescription, generation: generation)
            return
        }

        Task { @MainActor [weak self] in
            guard let self, self.runtime.isActive(generation: generation) else {
                openedShell.close()
                return
            }
            self.shellSocket = openedShell
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            while let self, self.runtime.isActive(generation: generation) {
                guard openedShell.readChunk(maxBytes: 1024) != nil else { break }
            }
        }

        guard let openedVideo = connectAbstractSocket(
            generation: generation,
            listenPort: listenPort,
            serial: serial,
            socketName: socketName,
            expectDummyByte: true,
            maxAttempts: 65,
            delayMs: 80
        ) else {
            openedShell.close()
            fail(NSLocalizedString("Unable to preview phone screen for unlock.", comment: "Unlock mirror connect timeout"), generation: generation)
            return
        }

        guard let openedControl = connectAbstractSocket(
            generation: generation,
            listenPort: listenPort,
            serial: serial,
            socketName: socketName,
            expectDummyByte: false,
            maxAttempts: 20,
            delayMs: 50
        ) else {
            openedVideo.close()
            openedShell.close()
            fail(NSLocalizedString("Unable to open touch control for unlock.", comment: "Unlock mirror control error"), generation: generation)
            return
        }

        guard runtime.isActive(generation: generation) else {
            openedControl.close()
            openedVideo.close()
            openedShell.close()
            return
        }

        openedVideo.setTCPNoDelay(true)
        openedVideo.setReceiveBufferSize(256 * 1024)
        openedVideo.setReadTimeout(seconds: 0)
        openedControl.setTCPNoDelay(true)
        openedControl.setReadTimeout(seconds: 0)
        runtime.setControlSocket(openedControl)

        Task { @MainActor [weak self] in
            guard let self, self.runtime.isActive(generation: generation) else {
                openedControl.close()
                openedVideo.close()
                openedShell.close()
                return
            }
            self.videoSocket = openedVideo
            self.controlSocket = openedControl
        }

        // Drain incoming device messages on control socket
        DispatchQueue.global(qos: .utility).async { [weak self] in
            while let self, self.runtime.isActive(generation: generation) {
                guard openedControl.readChunk(maxBytes: 1024) != nil else { break }
            }
        }

        videoQueue.async { [weak self] in
            self?.runVideoLoop(
                generation: generation,
                videoSocket: openedVideo,
                controlSocket: openedControl,
                shellSocket: openedShell
            )
        }
    }

    nonisolated private func connectAbstractSocket(
        generation: UInt64,
        listenPort: Int,
        serial: String,
        socketName: String,
        expectDummyByte: Bool,
        maxAttempts: Int,
        delayMs: UInt32
    ) -> ADBPOSIXSocket? {
        for _ in 0..<maxAttempts {
            if !runtime.isActive(generation: generation) { return nil }
            if let sock = try? ADBPOSIXSocket.connectLocalADB(port: listenPort, timeoutSeconds: 2.0) {
                do {
                    try sock.switchTransport(serial: serial)
                    try sock.sendADBRequest("localabstract:\(socketName)")
                    if expectDummyByte {
                        _ = try sock.readExact(1)
                    }
                    return sock
                } catch {
                    sock.close()
                }
            }
            usleep(delayMs * 1000)
        }
        return nil
    }

    nonisolated private func runVideoLoop(
        generation: UInt64,
        videoSocket: ADBPOSIXSocket,
        controlSocket: ADBPOSIXSocket,
        shellSocket: ADBPOSIXSocket
    ) {
        defer {
            controlSocket.close()
            videoSocket.close()
            shellSocket.close()
        }
        do {
            _ = try videoSocket.readExact(ScrcpyV4StreamParser.deviceMetaLength)
            let codecData = try videoSocket.readExact(ScrcpyV4StreamParser.codecIdLength)
            guard let parsedCodec = ScrcpyV4StreamParser.parseCodecId(from: codecData) else {
                fail(NSLocalizedString("Invalid video codec header from device.", comment: "Codec header error"), generation: generation)
                return
            }
            let activeCodec: ScrcpyV4VideoCodec
            switch parsedCodec {
            case .h264: activeCodec = .h264
            case .h265: activeCodec = .h265
            default:
                fail(NSLocalizedString("Unsupported video codec from Android device.", comment: "Unsupported codec error"), generation: generation)
                return
            }

            var headerBuf = Data(count: ScrcpyV4StreamParser.packetHeaderLength)
            try videoSocket.readExact(into: &headerBuf, count: ScrcpyV4StreamParser.packetHeaderLength)
            guard case let .session(initW, initH, _) = ScrcpyV4StreamParser.parsePacketHeader(from: headerBuf) else {
                fail(NSLocalizedString("Unexpected stream framing.", comment: "Unlock mirror framing error"), generation: generation)
                return
            }

            let initSize = CGSize(width: CGFloat(initW), height: CGFloat(initH))
            runtime.setVideoSize(initSize)
            Task { @MainActor [weak self] in
                guard let self, self.runtime.isActive(generation: generation) else { return }
                self.videoSize = initSize
                self.state = .streaming
            }

            let assembler = NativeAnnexBVideoAssembler(codec: activeCodec)
            let decoder = NativeHardwareVideoDecoder()
            var payloadBuf = Data()
            var flushNext = true

            decoder.onDecodeErrorNeedsReset = { [weak self] in
                guard let self, self.runtime.isActive(generation: generation) else { return }
                self.resetVideo()
            }
            decoder.onDecodedSampleBuffer = { [weak self] sample in
                guard let self, self.runtime.isActive(generation: generation) else { return }
                let shouldFlush = flushNext
                flushNext = false
                self.runtime.deliver(sample, flushFirst: shouldFlush)
            }
            defer { decoder.invalidate() }

            while runtime.isActive(generation: generation) {
                try videoSocket.readExact(into: &headerBuf, count: ScrcpyV4StreamParser.packetHeaderLength)
                guard let header = ScrcpyV4StreamParser.parsePacketHeader(from: headerBuf) else { break }

                switch header {
                case .session(let newW, let newH, _):
                    assembler.resetForNewSession()
                    decoder.resetForNewSession()
                    flushNext = true
                    let newSize = CGSize(width: CGFloat(newW), height: CGFloat(newH))
                    runtime.setVideoSize(newSize)
                    Task { @MainActor [weak self] in
                        guard let self, self.runtime.isActive(generation: generation) else { return }
                        self.videoSize = newSize
                        self.onRequestLayerFlush?()
                    }
                case .media(let ptsUs, let isConfig, let isKeyFrame, let packetSize):
                    guard packetSize > 0 && packetSize <= 16 * 1024 * 1024 else { break }
                    try videoSocket.readExact(into: &payloadBuf, count: Int(packetSize))
                    let slice = payloadBuf.prefix(Int(packetSize))
                    if let compressed = assembler.ingestPacket(
                        Data(slice),
                        ptsUs: ptsUs,
                        isConfig: isConfig,
                        isKeyFrame: isKeyFrame
                    ), let fmt = assembler.formatDescription {
                        decoder.decode(compressedSampleBuffer: compressed, formatDescription: fmt, isKeyFrame: isKeyFrame)
                    }
                }
            }
        } catch {
            if runtime.isActive(generation: generation) {
                fail(error.localizedDescription, generation: generation)
            }
        }
    }

    nonisolated private func fail(_ message: String, generation: UInt64) {
        Task { @MainActor [weak self] in
            guard let self, self.runtime.isActive(generation: generation) else { return }
            self.state = .failed(message)
        }
    }
}

// MARK: - 3. Per-Device Deduplicating Pre-Launch Unlock Coordinator

private final class HardTimeoutContinuationBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resumeOnce(_ value: T) {
        lock.lock()
        guard !resumed, let cont = continuation else {
            lock.unlock()
            return
        }
        resumed = true
        continuation = nil
        lock.unlock()
        cont.resume(returning: value)
    }
}

@MainActor
public final class DeviceUnlockCoordinator: ObservableObject {
    public static let shared = DeviceUnlockCoordinator()

    public struct ActiveUnlockRequest: Identifiable, Equatable {
        public let id: UUID
        public let deviceKey: String
        public let serial: String
        public let deviceDisplayName: String
        public var pendingAppTitles: [String]

        public var primaryTargetAppTitle: String {
            pendingAppTitles.first ?? ""
        }
    }

    @Published public private(set) var activeSheetRequest: ActiveUnlockRequest? = nil
    @Published public private(set) var isCheckingLockState: Bool = false

    public typealias LockProbeClosure = @Sendable (String) async -> AndroidDeviceLockState
    public typealias WakeScreenClosure = @Sendable (String) async -> Void

    private struct PendingEntry {
        let appTitle: String
        let action: @MainActor () -> Void
    }

    public static let defaultHardTimeoutSeconds: TimeInterval = 3.0

    private var pendingQueues: [String: [PendingEntry]] = [:]
    private var activeRequestsByDevice: [String: ActiveUnlockRequest] = [:]
    private var inFlightLockCheckCount: Int = 0
    private let prefs: MultiWindowPreferencesStore
    private let probeLockState: LockProbeClosure
    private let wakeScreen: WakeScreenClosure
    private let encoderReleaseGraceNanoseconds: UInt64
    private let probeHardTimeoutSeconds: TimeInterval

    public init(
        prefs: MultiWindowPreferencesStore = .shared,
        probeLockState: @escaping LockProbeClosure = DeviceUnlockCoordinator.defaultProbeLockState,
        wakeScreen: @escaping WakeScreenClosure = DeviceUnlockCoordinator.defaultWakeScreen,
        encoderReleaseGraceNanoseconds: UInt64 = 200_000_000,
        probeHardTimeoutSeconds: TimeInterval = DeviceUnlockCoordinator.defaultHardTimeoutSeconds
    ) {
        self.prefs = prefs
        self.probeLockState = probeLockState
        self.wakeScreen = wakeScreen
        self.encoderReleaseGraceNanoseconds = encoderReleaseGraceNanoseconds
        self.probeHardTimeoutSeconds = max(0.1, probeHardTimeoutSeconds)
    }

    /// Runs `operation` with a strict wall-clock hard timeout that immediately resumes with `fallback`
    /// even if `operation` blocks inside a non-cancellable C/GCD call.
    public static func withHardTimeout<T: Sendable>(
        seconds: TimeInterval,
        fallback: T,
        operation: @escaping @Sendable () async -> T
    ) async -> T {
        let clampedSeconds = max(0.05, seconds)
        return await withCheckedContinuation { continuation in
            let box = HardTimeoutContinuationBox(continuation)
            let timerItem = DispatchWorkItem {
                box.resumeOnce(fallback)
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(
                deadline: .now() + clampedSeconds,
                execute: timerItem
            )
            Task {
                let result = await operation()
                timerItem.cancel()
                box.resumeOnce(result)
            }
        }
    }

    public static func normalizedDeviceKey(forSerial serial: String) -> String {
        serial.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Resolves the live ADB serial for a saved session / payload without blocking the main thread.
    public static func resolveEffectiveSerial(
        sessionID: UUID,
        host: String,
        port: String,
        deviceDisplayName: String,
        useTailscale: Bool
    ) async -> String {
        var effectiveSerial = DeviceEndpointAddress.formatSerial(host: host, port: port)
        let lookupModel: ScrcpySessionModel = {
            if let saved = SessionManager.shared.getSession(id: sessionID) {
                return saved
            }
            let temp = ScrcpySessionModel(host: "adb://\(host)", port: port, sessionName: deviceDisplayName)
            temp.id = sessionID
            temp.useTailscale = useTailscale
            return temp
        }()
        if let resolved = await DeviceEndpointResolver.shared.resolveBestADBTarget(for: lookupModel) {
            effectiveSerial = resolved.serial
        } else if useTailscale,
                  let netInfo = await SessionNetworking.shared.getConnectionInfo(for: lookupModel) {
            effectiveSerial = DeviceEndpointAddress.formatSerial(host: netInfo.host, port: netInfo.port)
        }
        return effectiveSerial
    }

    public static func defaultProbeLockState(serial: String) async -> AndroidDeviceLockState {
        let trimmedSerial = serial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSerial.isEmpty else { return .unknown }
        let startedAt = CFAbsoluteTimeGetCurrent()

        let launchInfo: (launched: Bool, listenPort: Int, hitTransport: Bool) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let adb = ADBClient.shared()
                guard adb.ensureADBLaunched() else {
                    continuation.resume(returning: (false, 0, false))
                    return
                }
                let listenPort = Int(adb.listenPort)
                guard listenPort > 0 else {
                    continuation.resume(returning: (false, 0, false))
                    return
                }
                var reachable = false
                if let probeSock = try? ADBPOSIXSocket.connectLocalADB(port: listenPort, timeoutSeconds: 1.0) {
                    defer { probeSock.close() }
                    reachable = (try? probeSock.switchTransport(serial: trimmedSerial)) != nil
                }
                continuation.resume(returning: (true, listenPort, reachable))
            }
        }

        guard launchInfo.launched, launchInfo.listenPort > 0 else {
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0
            NSLog("🔒 [LockProbe] serial=%@ hitTransport=false state=unknown(adbNotReady) elapsedMs=%.0f", trimmedSerial, elapsedMs)
            return .unknown
        }

        if !launchInfo.hitTransport {
            // Lock-free TCP pre-probe before touching ADB connect so an unreachable/stale IP
            // never blocks `ADBClient.commandLock`.
            if let parsed = DeviceEndpointAddress.parseEndpointString(trimmedSerial) {
                let lowerHost = parsed.host.lowercased()
                let isLoopback = lowerHost == "127.0.0.1" || lowerHost == "localhost" || lowerHost == "::1" || lowerHost.hasPrefix("127.")
                if !isLoopback {
                    let rtt = await DeviceEndpointResolver.probeTCPReachabilityAsync(
                        host: parsed.host,
                        port: parsed.port,
                        timeoutSeconds: 1.0
                    )
                    guard rtt != nil else {
                        let elapsedMs = (CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0
                        NSLog("🔒 [LockProbe] serial=%@ hitTransport=false state=unknown(tcpUnreachable) elapsedMs=%.0f", trimmedSerial, elapsedMs)
                        return .unknown
                    }
                }
            }

            let connectOutcome = await DeviceEndpointResolver.connectAndVerifyADB(serial: trimmedSerial, timeout: 2.0)
            guard case .connected = connectOutcome else {
                let elapsedMs = (CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0
                NSLog("🔒 [LockProbe] serial=%@ hitTransport=false state=unknown(connectFailed) elapsedMs=%.0f", trimmedSerial, elapsedMs)
                return .unknown
            }
        }

        let listenPort = launchInfo.listenPort
        let state: AndroidDeviceLockState = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = AndroidLockStateProbe.probe(serial: trimmedSerial, listenPort: listenPort, timeoutSeconds: 1.5)
                continuation.resume(returning: result)
            }
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0
        NSLog(
            "🔒 [LockProbe] serial=%@ hitTransport=%@ state=%@ elapsedMs=%.0f",
            trimmedSerial,
            launchInfo.hitTransport ? "true" : "false",
            String(describing: state),
            elapsedMs
        )
        return state
    }

    public static func defaultWakeScreen(serial: String) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let listenPort = Int(ADBClient.shared().listenPort)
                if listenPort > 0 {
                    AndroidLockStateProbe.wakeScreen(serial: serial, listenPort: listenPort)
                }
                continuation.resume()
            }
        }
    }

    /// Evaluates whether a device is locked (handling `.asleepNoLock` silent wakeup + 180ms re-check),
    /// guarded by a strict wall-clock hard timeout (default 3.0s) that fails open (`.unknown`).
    public func evaluateLockStateWithSilentWake(serial: String) async -> AndroidDeviceLockState {
        let probeFn = self.probeLockState
        let wakeFn = self.wakeScreen
        let timeoutSec = self.probeHardTimeoutSeconds
        let startedAt = CFAbsoluteTimeGetCurrent()

        let sentinel: AndroidDeviceLockState? = await Self.withHardTimeout(
            seconds: timeoutSec,
            fallback: nil
        ) {
            let initial = await probeFn(serial)
            switch initial {
            case .unlocked, .unknown, .locked:
                return initial
            case .asleepNoLock:
                await wakeFn(serial)
                try? await Task.sleep(nanoseconds: 180_000_000)
                let rechecked = await probeFn(serial)
                return rechecked == .locked ? .locked : .unlocked
            }
        }

        if let resolved = sentinel {
            return resolved
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0
        NSLog("⏱️ [LockProbe] Hard timeout (%.1fs) for serial=%@ elapsedMs=%.0f; fail-open (.unknown)", timeoutSec, serial, elapsedMs)
        return .unknown
    }

    /// Launcher-level pre-launch gate: deduplicates concurrent launches per `serial`.
    public func requestLaunch(
        serial: String,
        deviceDisplayName: String,
        appTitle: String,
        skipCheck: Bool = false,
        proceed: @escaping @MainActor () -> Void
    ) {
        guard prefs.checkDeviceUnlockBeforeLaunch, !skipCheck else {
            proceed()
            return
        }

        let key = Self.normalizedDeviceKey(forSerial: serial)
        guard !key.isEmpty else {
            proceed()
            return
        }

        // Deduplicate: if an unlock mini-window is ALREADY active for this device, queue this launch!
        if var existing = activeRequestsByDevice[key] {
            pendingQueues[key, default: []].append(PendingEntry(appTitle: appTitle, action: proceed))
            if !appTitle.isEmpty && !existing.pendingAppTitles.contains(appTitle) {
                existing.pendingAppTitles.append(appTitle)
                activeRequestsByDevice[key] = existing
                if activeSheetRequest?.deviceKey == key {
                    activeSheetRequest = existing
                }
            }
            return
        }

        inFlightLockCheckCount += 1
        isCheckingLockState = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let lockState: AndroidDeviceLockState
            do {
                defer {
                    self.inFlightLockCheckCount = max(0, self.inFlightLockCheckCount - 1)
                    self.isCheckingLockState = self.inFlightLockCheckCount > 0
                }
                lockState = await self.evaluateLockStateWithSilentWake(serial: serial)
            }

            guard lockState == .locked else {
                proceed()
                return
            }

            // Re-check deduplication after async probe
            if var existing = self.activeRequestsByDevice[key] {
                self.pendingQueues[key, default: []].append(PendingEntry(appTitle: appTitle, action: proceed))
                if !appTitle.isEmpty && !existing.pendingAppTitles.contains(appTitle) {
                    existing.pendingAppTitles.append(appTitle)
                    self.activeRequestsByDevice[key] = existing
                    if self.activeSheetRequest?.deviceKey == key {
                        self.activeSheetRequest = existing
                    }
                }
                return
            }

            self.pendingQueues[key] = [PendingEntry(appTitle: appTitle, action: proceed)]
            let req = ActiveUnlockRequest(
                id: UUID(),
                deviceKey: key,
                serial: serial,
                deviceDisplayName: deviceDisplayName,
                pendingAppTitles: appTitle.isEmpty ? [] : [appTitle]
            )
            self.activeRequestsByDevice[key] = req
            self.activeSheetRequest = req
        }
    }

    public func pendingLaunchCount(forSerial serial: String) -> Int {
        let key = Self.normalizedDeviceKey(forSerial: serial)
        return pendingQueues[key]?.count ?? 0
    }

    /// Called by `DeviceUnlockMiniWindowView` once unlocked (after stopping the main-display mirror).
    /// Waits 200ms so Android frees the hardware encoder slot, then executes all queued launches.
    public func completeUnlock(forDeviceKey deviceKey: String) {
        drainAndResume(forDeviceKey: deviceKey)
    }

    /// Called when the user taps "Skip & Open Anyway" inside the unlock mini-window.
    public func skipAndProceed(forDeviceKey deviceKey: String) {
        drainAndResume(forDeviceKey: deviceKey)
    }

    public func cancelUnlock(forDeviceKey deviceKey: String) {
        pendingQueues.removeValue(forKey: deviceKey)
        activeRequestsByDevice.removeValue(forKey: deviceKey)
        if activeSheetRequest?.deviceKey == deviceKey {
            activeSheetRequest = activeRequestsByDevice.values.first
        }
    }

    private func drainAndResume(forDeviceKey deviceKey: String) {
        let queued = pendingQueues.removeValue(forKey: deviceKey) ?? []
        activeRequestsByDevice.removeValue(forKey: deviceKey)
        if activeSheetRequest?.deviceKey == deviceKey {
            activeSheetRequest = activeRequestsByDevice.values.first
        }
        guard !queued.isEmpty else { return }

        let graceNs = encoderReleaseGraceNanoseconds
        Task { @MainActor in
            if graceNs > 0 {
                try? await Task.sleep(nanoseconds: graceNs)
            }
            for entry in queued {
                entry.action()
            }
        }
    }
}

// MARK: - 4. Compact Unlock Mini-Window View (Sheet & Inline Overlay)

public struct DeviceUnlockMiniWindowView: View {
    public let serial: String
    public let deviceDisplayName: String
    public let targetAppTitle: String
    public let isInlineOverlay: Bool
    public let onUnlocked: () -> Void
    public let onSkipAndProceed: () -> Void
    public let onCancel: () -> Void

    @StateObject private var unlockSession = NativeMainDisplayUnlockSession()
    @Environment(\.scenePhase) private var scenePhase

    @State private var showPasscodeBar: Bool = false
    @State private var passcodeDraft: String = ""
    @State private var pulseActive: Bool = false
    @State private var hasSettled: Bool = false
    @State private var pollTask: Task<Void, Never>? = nil
    @State private var isSingleFlightPolling: Bool = false
    @State private var statusBanner: String? = nil

    public init(
        serial: String,
        deviceDisplayName: String,
        targetAppTitle: String,
        isInlineOverlay: Bool = false,
        onUnlocked: @escaping () -> Void,
        onSkipAndProceed: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.serial = serial
        self.deviceDisplayName = deviceDisplayName
        self.targetAppTitle = targetAppTitle
        self.isInlineOverlay = isInlineOverlay
        self.onUnlocked = onUnlocked
        self.onSkipAndProceed = onSkipAndProceed
        self.onCancel = onCancel
    }

    private var aspectRatio: CGFloat {
        let s = unlockSession.videoSize
        if s.width > 0, s.height > 0 {
            return max(0.35, min(1.8, s.width / s.height))
        }
        return 9.0 / 19.5
    }

    public var body: some View {
        VStack(spacing: 12) {
            headerBar

            mirrorPreviewArea

            privacyNoticeBar

            if showPasscodeBar {
                passcodeInputBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            bottomActionBar
        }
        .padding(16)
        .frame(maxWidth: isInlineOverlay ? 440 : .infinity, maxHeight: isInlineOverlay ? 760 : .infinity)
        .background(
            RoundedRectangle(cornerRadius: isInlineOverlay ? 24 : 0, style: .continuous)
                .fill(Color(white: 0.08))
                .ignoresSafeArea(edges: isInlineOverlay ? [] : .all)
        )
        .overlay(
            RoundedRectangle(cornerRadius: isInlineOverlay ? 24 : 0, style: .continuous)
                .strokeBorder(Color.white.opacity(isInlineOverlay ? 0.14 : 0), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .environment(\.colorScheme, .dark)
        .onAppear {
            hasSettled = false
            unlockSession.start(serial: serial)
            startLockPolling()
            withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                pulseActive = true
            }
        }
        .onDisappear {
            stopEverything()
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .background {
                pollTask?.cancel()
                pollTask = nil
            } else if newPhase == .active && !hasSettled {
                startLockPolling()
            }
        }
    }

    // MARK: - Subviews

    private var headerBar: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.orange.opacity(0.22))
                    .frame(width: 34, height: 34)
                Image(systemName: "lock.open.display")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.orange)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(NSLocalizedString("Please Unlock Device", comment: "Unlock mini-window title"))
                        .font(.headline)
                        .foregroundColor(.white)
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                        .opacity(pulseActive ? 1.0 : 0.32)
                }

                let subtitle: String = {
                    if !targetAppTitle.isEmpty {
                        return String(
                            format: NSLocalizedString("Will automatically open %@ once unlocked", comment: "Unlock subtitle with target app"),
                            targetAppTitle
                        )
                    }
                    if !deviceDisplayName.isEmpty {
                        return deviceDisplayName
                    }
                    return serial
                }()
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.72))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                ScrcpyHaptics.lightImpact()
                finish(action: .cancel)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(NSLocalizedString("Cancel", comment: "Cancel button")))
        }
    }

    private var mirrorPreviewArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.black)
                .allowsHitTesting(false)

            NativeMainDisplayUnlockRepresentable(session: unlockSession)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

            switch unlockSession.state {
            case .idle, .connecting:
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                    Text(NSLocalizedString("Connecting phone screen...", comment: "Unlock mirror connecting status"))
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.8))
                }
                .padding(16)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .allowsHitTesting(false)

            case .failed(let msg):
                VStack(spacing: 10) {
                    Image(systemName: "iphone.slash")
                        .font(.title2)
                        .foregroundColor(.orange)
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                    Button {
                        unlockSession.start(serial: serial)
                    } label: {
                        Label(NSLocalizedString("Retry", comment: "Retry button"), systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(18)

            case .streaming:
                EmptyView()
            }

            if let statusBanner {
                VStack {
                    Text(statusBanner)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.7), in: Capsule())
                        .padding(.top, 10)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .frame(maxWidth: .infinity, minHeight: 100, maxHeight: .infinity)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private var privacyNoticeBar: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "eye.slash.fill")
                .font(.caption2)
                .foregroundColor(.secondary)
                .padding(.top, 2)
            Text(NSLocalizedString("If the screen turns black on the PIN/password page (Android FLAG_SECURE), enter your PIN below or unlock with fingerprint/face on the phone.", comment: "FLAG_SECURE black screen hint"))
                .font(.caption2)
                .foregroundColor(.white.opacity(0.68))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var passcodeInputBar: some View {
        HStack(spacing: 8) {
            SecureField(
                NSLocalizedString("Enter PIN or password...", comment: "Blind unlock passcode placeholder"),
                text: $passcodeDraft
            )
            .textFieldStyle(.roundedBorder)
            .submitLabel(.send)
            .onSubmit {
                submitDraftPasscode()
            }

            Button {
                submitDraftPasscode()
            } label: {
                Text(NSLocalizedString("Send", comment: "Send button"))
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .disabled(passcodeDraft.isEmpty)
        }
    }

    private var bottomActionBar: some View {
        HStack(spacing: 8) {
            Button {
                ScrcpyHaptics.lightImpact()
                unlockSession.wakeAndSwipeUp()
                flashStatus(NSLocalizedString("Swiped up on phone...", comment: "Wake and swipe feedback"))
            } label: {
                Label(
                    NSLocalizedString("Wake & Swipe", comment: "Wake and swipe up button"),
                    systemImage: "hand.draw.fill"
                )
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .tint(.cyan)

            Button {
                ScrcpyHaptics.selectionChanged()
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    showPasscodeBar.toggle()
                }
            } label: {
                Label(
                    NSLocalizedString("PIN / Pass", comment: "Toggle PIN input button"),
                    systemImage: "key.fill"
                )
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .tint(showPasscodeBar ? .orange : .white)

            Spacer(minLength: 2)

            Button {
                ScrcpyHaptics.mediumImpact()
                finish(action: .skip)
            } label: {
                Text(NSLocalizedString("Skip & Open", comment: "Skip lock check and open anyway"))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .tint(.secondary)
        }
    }

    // MARK: - Actions & 0.8s Single-Flight Polling

    private enum FinishAction {
        case unlocked
        case skip
        case cancel
    }

    private func submitDraftPasscode() {
        let secret = passcodeDraft
        passcodeDraft = "" // Immediately clear from memory/UI; never log or persist
        guard !secret.isEmpty else { return }
        ScrcpyHaptics.mediumImpact()
        unlockSession.submitPasscode(secret)
        flashStatus(NSLocalizedString("PIN sent, checking unlock...", comment: "PIN sent feedback"))
    }

    private func flashStatus(_ text: String) {
        statusBanner = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if statusBanner == text {
                statusBanner = nil
            }
        }
    }

    private func startLockPolling() {
        pollTask?.cancel()
        let targetSerial = serial
        pollTask = Task { @MainActor [weak unlockSession] in
            while !Task.isCancelled && !hasSettled {
                try? await Task.sleep(nanoseconds: 800_000_000) // 0.8s polling cadence
                if Task.isCancelled || hasSettled { break }
                if isSingleFlightPolling { continue }

                isSingleFlightPolling = true
                let state: AndroidDeviceLockState = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async {
                        let listenPort = Int(ADBClient.shared().listenPort)
                        let result = AndroidLockStateProbe.probe(
                            serial: targetSerial,
                            listenPort: listenPort,
                            timeoutSeconds: 1.4
                        )
                        continuation.resume(returning: result)
                    }
                }
                isSingleFlightPolling = false

                if Task.isCancelled || hasSettled { break }
                if state == .unlocked {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    unlockSession?.stop()
                    finish(action: .unlocked)
                    return
                }
            }
        }
    }

    private func stopEverything() {
        passcodeDraft = ""
        pollTask?.cancel()
        pollTask = nil
        unlockSession.stop()
    }

    private func finish(action: FinishAction) {
        guard !hasSettled else { return }
        hasSettled = true
        stopEverything()
        switch action {
        case .unlocked:
            onUnlocked()
        case .skip:
            onSkipAndProceed()
        case .cancel:
            onCancel()
        }
    }
}

// MARK: - 5. Non-Draggable Centered Modal Presentation (Detached from UISheetPresentationController)

/// Policy & UIKit configuration guaranteeing that the unlock mini-window NEVER runs inside a
/// `UISheetPresentationController` (whose internal `_UISheetInteraction` pan gesture causes the
/// floating card on iPadOS/iOS to rubber-band/drag with the finger and cancel touches on the
/// mirrored Android screen, even when `.interactiveDismissDisabled(true)` is set).
@MainActor
public enum DeviceUnlockModalPresentationPolicy {
    public static func configureNonDraggableModalController(_ controller: UIViewController) {
        controller.modalPresentationStyle = .overFullScreen
        controller.modalTransitionStyle = .crossDissolve
        controller.isModalInPresentation = true
        controller.view.backgroundColor = .clear
    }
}

/// Fixed centered modal card over a dimmed backdrop with zero pan/drag gestures so direct touch
/// swipes, pattern unlocks, and taps reach `NativeVirtualAppDisplayUIView` without moving the card.
public struct DeviceUnlockModalOverlayContainerView: View {
    public let serial: String
    public let deviceDisplayName: String
    public let targetAppTitle: String
    public let onUnlocked: () -> Void
    public let onSkipAndProceed: () -> Void
    public let onCancel: () -> Void

    public init(
        serial: String,
        deviceDisplayName: String,
        targetAppTitle: String,
        onUnlocked: @escaping () -> Void,
        onSkipAndProceed: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.serial = serial
        self.deviceDisplayName = deviceDisplayName
        self.targetAppTitle = targetAppTitle
        self.onUnlocked = onUnlocked
        self.onSkipAndProceed = onSkipAndProceed
        self.onCancel = onCancel
    }

    public var body: some View {
        ZStack {
            Color.black.opacity(0.68)
                .ignoresSafeArea()
                .contentShape(Rectangle())

            DeviceUnlockMiniWindowView(
                serial: serial,
                deviceDisplayName: deviceDisplayName,
                targetAppTitle: targetAppTitle,
                isInlineOverlay: true,
                onUnlocked: onUnlocked,
                onSkipAndProceed: onSkipAndProceed,
                onCancel: onCancel
            )
            .padding(16)
        }
    }
}

/// Presents the unlock mini-window in a dedicated `.overFullScreen` `UIHostingController`
/// directly on top of the active scene's view controller hierarchy, completely bypassing
/// `UISheetPresentationController` and avoiding conflicts with SwiftUI's `.fullScreenCover`.
struct NonDraggableUnlockModalPresenter<Content: View>: UIViewControllerRepresentable {
    let request: DeviceUnlockCoordinator.ActiveUnlockRequest?
    let onPresentStateChanged: (Bool) -> Void
    let onDismissCompleted: () -> Void
    let content: (DeviceUnlockCoordinator.ActiveUnlockRequest) -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onPresentStateChanged: onPresentStateChanged,
            onDismissCompleted: onDismissCompleted,
            content: content
        )
    }

    func makeUIViewController(context: Context) -> HostViewController {
        let host = HostViewController()
        host.onReadyToSync = { [weak coordinator = context.coordinator] in
            coordinator?.syncPresentation()
        }
        context.coordinator.hostController = host
        context.coordinator.latestRequest = request
        return host
    }

    func updateUIViewController(_ uiViewController: HostViewController, context: Context) {
        context.coordinator.hostController = uiViewController
        context.coordinator.onPresentStateChanged = onPresentStateChanged
        context.coordinator.onDismissCompleted = onDismissCompleted
        context.coordinator.content = content
        context.coordinator.latestRequest = request
        context.coordinator.syncPresentation()
    }

    static func dismantleUIViewController(_ uiViewController: HostViewController, coordinator: Coordinator) {
        coordinator.teardownImmediately()
    }

    final class HostViewController: UIViewController {
        var onReadyToSync: (() -> Void)?

        override func loadView() {
            let passthrough = UIView()
            passthrough.backgroundColor = .clear
            passthrough.isUserInteractionEnabled = false
            view = passthrough
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onReadyToSync?()
        }
    }

    @MainActor
    final class Coordinator {
        weak var hostController: HostViewController?
        var presentedController: UIHostingController<Content>?
        var presentedRequestID: UUID?
        var latestRequest: DeviceUnlockCoordinator.ActiveUnlockRequest?
        var isTransitioning: Bool = false
        var retryAttempts: Int = 0
        var onPresentStateChanged: (Bool) -> Void
        var onDismissCompleted: () -> Void
        var content: (DeviceUnlockCoordinator.ActiveUnlockRequest) -> Content

        init(
            onPresentStateChanged: @escaping (Bool) -> Void,
            onDismissCompleted: @escaping () -> Void,
            content: @escaping (DeviceUnlockCoordinator.ActiveUnlockRequest) -> Content
        ) {
            self.onPresentStateChanged = onPresentStateChanged
            self.onDismissCompleted = onDismissCompleted
            self.content = content
        }

        private func notifyPresentState(_ presented: Bool) {
            let callback = onPresentStateChanged
            DispatchQueue.main.async {
                callback(presented)
            }
        }

        private func notifyDismissCompleted() {
            let callback = onDismissCompleted
            DispatchQueue.main.async {
                callback()
            }
        }

        private func topPresenter(from host: UIViewController) -> UIViewController? {
            guard let window = host.viewIfLoaded?.window else { return nil }
            var current: UIViewController? = window.rootViewController ?? host
            while let next = current?.presentedViewController {
                if next === presentedController {
                    break
                }
                if next.isBeingDismissed {
                    return nil
                }
                current = next
            }
            if current?.isBeingDismissed == true || current?.isBeingPresented == true {
                return nil
            }
            return current
        }

        func syncPresentation() {
            guard !isTransitioning else { return }

            if let req = latestRequest {
                if let existing = presentedController, existing.presentingViewController != nil {
                    existing.rootView = content(req)
                    presentedRequestID = req.id
                    retryAttempts = 0
                    return
                }

                // Clear stale reference if it was dismissed externally
                if presentedController != nil {
                    presentedController = nil
                    presentedRequestID = nil
                }

                guard let host = hostController,
                      let presenter = topPresenter(from: host) else {
                    // Retry briefly if a preceding transition is still settling
                    if hostController?.viewIfLoaded?.window != nil, retryAttempts < 15 {
                        retryAttempts += 1
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                            self?.syncPresentation()
                        }
                    }
                    return
                }

                retryAttempts = 0
                let modal = UIHostingController(rootView: content(req))
                DeviceUnlockModalPresentationPolicy.configureNonDraggableModalController(modal)
                presentedController = modal
                presentedRequestID = req.id
                isTransitioning = true
                notifyPresentState(true)

                DispatchQueue.main.async { [weak self, weak presenter, weak modal] in
                    guard let self else { return }
                    guard let presenter, let modal, self.presentedController === modal else {
                        self.isTransitioning = false
                        self.syncPresentation()
                        return
                    }
                    guard self.latestRequest != nil else {
                        self.presentedController = nil
                        self.presentedRequestID = nil
                        self.isTransitioning = false
                        self.notifyPresentState(false)
                        self.notifyDismissCompleted()
                        return
                    }
                    presenter.present(modal, animated: true) { [weak self] in
                        guard let self else { return }
                        self.isTransitioning = false
                        self.syncPresentation()
                    }
                }
            } else {
                retryAttempts = 0
                guard let existing = presentedController else { return }
                guard existing.presentingViewController != nil else {
                    presentedController = nil
                    presentedRequestID = nil
                    notifyPresentState(false)
                    notifyDismissCompleted()
                    return
                }

                isTransitioning = true
                DispatchQueue.main.async { [weak self, weak existing] in
                    guard let self else { return }
                    guard let existing, existing.presentingViewController != nil else {
                        self.presentedController = nil
                        self.presentedRequestID = nil
                        self.isTransitioning = false
                        self.notifyPresentState(false)
                        self.notifyDismissCompleted()
                        self.syncPresentation()
                        return
                    }
                    existing.dismiss(animated: true) { [weak self] in
                        guard let self else { return }
                        self.presentedController = nil
                        self.presentedRequestID = nil
                        self.isTransitioning = false
                        self.notifyPresentState(false)
                        self.notifyDismissCompleted()
                        self.syncPresentation()
                    }
                }
            }
        }

        func teardownImmediately() {
            latestRequest = nil
            isTransitioning = false
            retryAttempts = 0
            if let existing = presentedController, existing.presentingViewController != nil {
                existing.dismiss(animated: false)
            }
            presentedController = nil
            presentedRequestID = nil
            notifyPresentState(false)
        }
    }
}
