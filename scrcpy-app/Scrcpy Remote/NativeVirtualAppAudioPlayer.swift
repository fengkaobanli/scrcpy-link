//
//  NativeVirtualAppAudioPlayer.swift
//  Scrcpy Remote
//
//  Device-scoped shared Android audio streaming engine for native multi-window virtual apps:
//  - `NativeVirtualAppAudioCoordinator` ensures at most ONE audio `scrcpy-server` v5.2
//    capture process runs per Android device (`serial`), eliminating REMOTE_SUBMIX contention
//    and double-playback echo across multiple virtual app windows on the same phone.
//  - Prefers Android 13+ `audio_source=playback` (honoring `audio_dup=true/false`) with
//    automatic transparent fallback to `audio_source=output` (`REMOTE_SUBMIX`).
//  - Fixes all low-level streaming bugs:
//      1. Clears `SO_RCVTIMEO` (`setReadTimeout(seconds: 0)`) on both audio and shell sockets
//         so silence periods never trigger spurious 3-second disconnects.
//      2. Places the 1-byte tunnel_forward dummy-byte read inside the `localabstract` retry loop.
//      3. Retains the trailing 15 lines of `scrcpy-server` stdout/stderr for real error reporting.
//      4. Uses exact scrcpy v5.2 packet flag masks (`1 << 62` config, `1 << 63` session).
//      5. Applies `AudioMixMode.current` options on `AVAudioSession`, handles route changes and
//         interruptions by rebuilding `AVAudioEngine`, and resets `AudioBufferQueueTracker` so
//         `queuedBufferCount` can never permanently deadlock.
//

import AVFoundation
import Foundation
import UIKit

// MARK: - 1. Audio State & Capture Source Strategy

public enum VirtualAppAudioState: Equatable {
    case muted
    case connecting
    case streaming
    case error(String)

    public var isActive: Bool {
        switch self {
        case .connecting, .streaming: return true
        default: return false
        }
    }

    public var errorMessage: String? {
        if case .error(let msg) = self { return msg }
        return nil
    }
}

public enum ScrcpyAudioCaptureSource: Equatable, Sendable {
    case playback(duplicateToPhone: Bool)
    case output

    public var serverAudioSourceName: String {
        switch self {
        case .playback: return "playback"
        case .output: return "output"
        }
    }

    public var isPlayback: Bool {
        if case .playback = self { return true }
        return false
    }
}

// MARK: - 2. Protocol Builder, Flag Parser & Error Classifier (Pure & Testable)

public enum ScrcpyRawAudioProtocol {
    public static let rawCodecID: UInt32 = 0x0072_6177 // "raw"
    public static let disabledCodecID: UInt32 = 0x0000_0000
    public static let errorCodecID: UInt32 = 0x0000_0001
    public static let sampleRate: Double = 48_000.0
    public static let channels: UInt32 = 2

    /// Exact scrcpy v4.0 / v5.2 `Streamer.java` frame meta bit masks.
    public static let flagSession: UInt64 = UInt64(1) << 63
    public static let flagConfig: UInt64 = UInt64(1) << 62
    public static let flagKeyFrame: UInt64 = UInt64(1) << 61

    /// Read timeout used during handshake vs continuous streaming (`0` = infinite blocking wait).
    public static let handshakeReadTimeoutSeconds: Double = 8.0
    public static let streamingReadTimeoutSeconds: Double = 0.0

    public static func isSessionPacket(ptsAndFlags: UInt64) -> Bool {
        (ptsAndFlags & flagSession) != 0
    }

    public static func isConfigPacket(ptsAndFlags: UInt64) -> Bool {
        (ptsAndFlags & flagConfig) != 0
    }

    /// Determines the ordered capture source fallback chain for an Android device.
    /// Android 13+ (or unknown version) tries `playback` first, then transparently falls back to `output`.
    public static func preferredCaptureSources(
        knownAndroidMajorVersion: Int?,
        duplicateToPhone: Bool
    ) -> [ScrcpyAudioCaptureSource] {
        if let major = knownAndroidMajorVersion, major < 13 {
            return [.output]
        }
        return [.playback(duplicateToPhone: duplicateToPhone), .output]
    }

    /// Builds the lightweight audio-only `scrcpy-server` v5.2 shell command.
    public static func buildAudioServerCommand(
        scid: UInt32,
        source: ScrcpyAudioCaptureSource = .output
    ) -> String {
        let scidHex = String(format: "%08x", scid & 0x7FFF_FFFF)
        var args = [
            "CLASSPATH=\(ScrcpyV4ServerLaunchConfig.deviceJarPath)",
            "app_process",
            "/",
            "com.genymobile.scrcpy.Server",
            ScrcpyV4ServerLaunchConfig.serverVersion,
            "scid=\(scidHex)",
            "log_level=info",
            "tunnel_forward=true",
            "video=false",
            "audio=true",
            "audio_codec=raw",
            "audio_source=\(source.serverAudioSourceName)",
            "control=false",
            "power_on=false",
            "cleanup=false",
            "send_dummy_byte=true",
            "send_device_meta=true",
            "send_stream_meta=true",
            "send_frame_meta=true"
        ]
        if case let .playback(duplicateToPhone) = source {
            args.append("audio_dup=\(duplicateToPhone ? "true" : "false")")
        }
        return args.joined(separator: " ")
    }

    /// Returns true when a failed `playback` attempt should transparently fall back to `output`.
    public static func shouldFallbackFromPlaybackToOutput(
        codecID: UInt32?,
        serverLogs: [String]
    ) -> Bool {
        if let codecID, codecID == disabledCodecID || codecID == errorCodecID {
            return true
        }
        let joined = serverLogs.joined(separator: "\n").lowercased()
        let markers = [
            "audio playback capture source not supported",
            "could not capture audio playback",
            "registeraudiopolicy",
            "audiocaptureexception",
            "audio disabled",
            "securityexception",
            "unsupportedoperationexception",
            "illegalstateexception"
        ]
        if markers.contains(where: { joined.contains($0) }) {
            return true
        }
        return codecID == nil
    }

    /// Converts captured `scrcpy-server` logs and error codes into a clear localized user-facing error.
    public static func summarizeServerAudioError(
        codecID: UInt32?,
        serverLogs: [String],
        fallbackError: String
    ) -> String {
        let joined = serverLogs.joined(separator: "\n")
        let lower = joined.lowercased()

        if lower.contains("not supported before android 11") {
            return NSLocalizedString(
                "Android audio forwarding requires Android 11 or later.",
                comment: "Audio requires Android 11+"
            )
        }
        if lower.contains("device is unlocked") || lower.contains("started in the foreground") {
            return NSLocalizedString(
                "Unlock the Android device first before enabling multi-app audio.",
                comment: "Audio blocked by locked device"
            )
        }
        if lower.contains("registeraudiopolicy") || lower.contains("could not capture audio playback") {
            return NSLocalizedString(
                "Android denied audio capture (may be occupied by another mirroring session or blocked by ROM policy).",
                comment: "Audio capture denied by Android"
            )
        }
        if let errLine = serverLogs.last(where: {
            let l = $0.lowercased()
            return l.contains("error") || l.contains("exception") || l.contains("audio disabled")
        }) {
            return String(
                format: NSLocalizedString("Audio failed: %@", comment: "Audio failed with server detail"),
                errLine
            )
        }
        if let codecID, codecID == disabledCodecID || codecID == errorCodecID {
            return NSLocalizedString(
                "Android disabled audio capture (make sure the device is unlocked and not occupied by another audio stream).",
                comment: "Android disabled audio capture"
            )
        }
        return fallbackError.isEmpty
            ? NSLocalizedString("Unable to start multi-app audio stream.", comment: "Generic audio start error")
            : fallbackError
    }

    /// Converts 16-bit Little-Endian interleaved stereo PCM bytes into a non-interleaved
    /// Float32 `AVAudioPCMBuffer` ready for `AVAudioPlayerNode.scheduleBuffer`.
    public static func makeFloat32PCMBuffer(fromLE16Interleaved data: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let bytesPerStereoFrame = 4 // 2 channels * 2 bytes (Int16)
        let frameCount = data.count / bytesPerStereoFrame
        guard frameCount > 0 else { return nil }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        guard let chData = buffer.floatChannelData else { return nil }
        let left = chData[0]
        let right = chData[1]
        let scale: Float = 1.0 / 32768.0

        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<frameCount {
                let offset = i * 4
                let lRaw = Int16(bitPattern: UInt16(base[offset]) | (UInt16(base[offset + 1]) << 8))
                let rRaw = Int16(bitPattern: UInt16(base[offset + 2]) | (UInt16(base[offset + 3]) << 8))
                left[i] = Float(lRaw) * scale
                right[i] = Float(rRaw) * scale
            }
        }
        return buffer
    }
}

// MARK: - 3. Deadlock-Free PCM Buffer Queue Tracker (Testable)

public final class AudioBufferQueueTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var queuedCount: Int = 0
    public let maxQueuedBuffers: Int

    public init(maxQueuedBuffers: Int = 5) {
        self.maxQueuedBuffers = max(1, maxQueuedBuffers)
    }

    public var currentQueuedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return queuedCount
    }

    /// Atomically reserves a slot ONLY when the audio engine is actively running and below capacity.
    /// Prevents permanent deadlock if `AVAudioEngine` stops before scheduled completion callbacks fire.
    public func tryReserveSlot(engineRunning: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard engineRunning, queuedCount < maxQueuedBuffers else {
            return false
        }
        queuedCount += 1
        return true
    }

    public func markBufferCompleted() {
        lock.lock()
        queuedCount = max(0, queuedCount - 1)
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        queuedCount = 0
        lock.unlock()
    }
}

// MARK: - 4. Single-Device Raw PCM Audio Stream Player

public final class NativeVirtualAppAudioPlayer {
    public var onStateChanged: ((VirtualAppAudioState) -> Void)?

    private let stateLock = NSLock()
    private var isStopped = true
    private var generation: UInt64 = 0
    private var scid: UInt32?
    private var serverShellSocket: ADBPOSIXSocket?
    private var audioSocket: ADBPOSIXSocket?
    private var activeSerial: String = ""
    private var activeSource: ScrcpyAudioCaptureSource = .output

    private let logLock = NSLock()
    private var serverLogRing: [String] = []
    private let maxServerLogLines = 15

    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var notificationObservers: [NSObjectProtocol] = []
    private let pcmFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: ScrcpyRawAudioProtocol.sampleRate,
        channels: ScrcpyRawAudioProtocol.channels,
        interleaved: false
    )!

    private let bufferTracker = AudioBufferQueueTracker(maxQueuedBuffers: 5)
    private let engineRebuildQueue = DispatchQueue(label: "com.scrcpy.remote.virtualapp.audio.engine", qos: .userInteractive)
    private let ioQueue = DispatchQueue(label: "com.scrcpy.remote.virtualapp.audio.io", qos: .userInteractive)
    private let teardownQueue = DispatchQueue(label: "com.scrcpy.remote.virtualapp.audio.teardown", qos: .utility)

    public init() {}

    deinit {
        stop(emitMuted: false)
    }

    public var currentCaptureSource: ScrcpyAudioCaptureSource {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeSource
    }

    public func start(
        serial: String,
        listenPort: Int,
        knownAndroidMajorVersion: Int? = nil,
        duplicateToPhone: Bool = false
    ) {
        stop(emitMuted: false)
        clearServerLogs()

        stateLock.lock()
        isStopped = false
        generation &+= 1
        let activeGen = generation
        activeSerial = serial
        stateLock.unlock()

        emit(.connecting)

        let candidates = ScrcpyRawAudioProtocol.preferredCaptureSources(
            knownAndroidMajorVersion: knownAndroidMajorVersion,
            duplicateToPhone: duplicateToPhone
        )

        ioQueue.async { [weak self] in
            self?.runAudioPipelineWithFallback(
                serial: serial,
                listenPort: listenPort,
                candidates: candidates,
                generation: activeGen
            )
        }
    }

    public func stop(emitMuted: Bool = true) {
        stateLock.lock()
        let wasStopped = isStopped
        isStopped = true
        generation &+= 1
        let sShell = serverShellSocket
        let sAudio = audioSocket
        let ownedSCID = scid
        let serial = activeSerial
        let node = playerNode
        let engine = audioEngine
        let observers = notificationObservers
        serverShellSocket = nil
        audioSocket = nil
        scid = nil
        playerNode = nil
        audioEngine = nil
        notificationObservers = []
        stateLock.unlock()

        bufferTracker.reset()

        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }

        // Close sockets and stop AVAudioEngine off the main thread to avoid UI stalls.
        teardownQueue.async {
            sAudio?.close()
            sShell?.close()
            node?.stop()
            engine?.stop()
        }

        if let ownedSCID {
            Self.releaseAndKillSCID(ownedSCID, serial: serial)
        }

        if emitMuted && !wasStopped {
            emit(.muted)
        }
    }

    private static func releaseAndKillSCID(_ ownedSCID: UInt32, serial: String) {
        NativeVirtualAppResourceAllocator.shared.releaseSCID(ownedSCID)
        guard !serial.isEmpty else { return }
        let scidHex = String(format: "%08x", ownedSCID & 0x7FFF_FFFF)
        let listenPort = Int(ADBClient.shared().listenPort)
        guard listenPort > 0 else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let killer = try? ADBPOSIXSocket.connectLocalADB(port: listenPort, timeoutSeconds: 2.0) else { return }
            defer { killer.close() }
            try? killer.switchTransport(serial: serial)
            try? killer.sendADBRequest("shell:pkill -f 'scid=\(scidHex)' >/dev/null 2>&1 || true")
            _ = killer.readChunk(maxBytes: 256)
        }
    }

    private func isCancelled(generation expected: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isStopped || generation != expected
    }

    private func emit(_ state: VirtualAppAudioState) {
        DispatchQueue.main.async { [weak self] in
            self?.onStateChanged?(state)
        }
    }

    private func clearServerLogs() {
        logLock.lock()
        serverLogRing.removeAll(keepingCapacity: true)
        logLock.unlock()
    }

    private func appendServerLog(_ line: String) {
        logLock.lock()
        serverLogRing.append(line)
        if serverLogRing.count > maxServerLogLines {
            serverLogRing.removeFirst(serverLogRing.count - maxServerLogLines)
        }
        logLock.unlock()
    }

    private func snapshotServerLogs() -> [String] {
        logLock.lock()
        defer { logLock.unlock() }
        return serverLogRing
    }

    // MARK: - AVAudioSession & AVAudioEngine Lifecycle (Route / Interruption Resilient)

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        let mixOptions = AudioMixMode.current.avAudioSessionCategoryOptions
        try session.setCategory(.playback, mode: .default, options: mixOptions)
        // Best-effort low-latency IO buffer; Bluetooth / AirPlay routes may reject 10ms.
        try? session.setPreferredIOBufferDuration(0.010)
        try session.setActive(true)
    }

    private func setupAudioEngine(generation: UInt64) throws {
        var setupError: Error?
        engineRebuildQueue.sync {
            guard !isCancelled(generation: generation) else { return }
            do {
                try configureAudioSession()

                let engine = AVAudioEngine()
                let node = AVAudioPlayerNode()
                engine.attach(node)
                engine.connect(node, to: engine.mainMixerNode, format: pcmFormat)
                try engine.start()
                node.play()

                bufferTracker.reset()

                let newObservers = registerAudioObservers(for: engine, generation: generation)

                stateLock.lock()
                let stillValid = (!isStopped && self.generation == generation)
                let oldNode = self.playerNode
                let oldEngine = self.audioEngine
                let oldObservers = self.notificationObservers
                if stillValid {
                    self.audioEngine = engine
                    self.playerNode = node
                    self.notificationObservers = newObservers
                }
                stateLock.unlock()

                for obs in oldObservers {
                    NotificationCenter.default.removeObserver(obs)
                }
                oldNode?.stop()
                oldEngine?.stop()

                if !stillValid {
                    for obs in newObservers {
                        NotificationCenter.default.removeObserver(obs)
                    }
                    node.stop()
                    engine.stop()
                }
            } catch {
                setupError = error
            }
        }
        if let setupError {
            throw setupError
        }
    }

    private func registerAudioObservers(for engine: AVAudioEngine, generation: UInt64) -> [NSObjectProtocol] {
        let nc = NotificationCenter.default
        var list: [NSObjectProtocol] = []

        list.append(nc.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleEngineRecovery(reason: "configurationChange", generation: generation)
        })

        list.append(nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] note in
            guard let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            if type == .began {
                self?.bufferTracker.reset()
            } else if type == .ended {
                self?.scheduleEngineRecovery(reason: "interruptionEnded", generation: generation)
            }
        })

        list.append(nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] note in
            guard let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else { return }
            switch reason {
            case .newDeviceAvailable, .oldDeviceUnavailable, .categoryChange, .override, .routeConfigurationChange:
                self?.scheduleEngineRecovery(reason: "routeChange(\(reason.rawValue))", generation: generation)
            default:
                break
            }
        })

        list.append(nc.addObserver(
            forName: Notification.Name(kNotificationAudioMixModeChanged),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleEngineRecovery(reason: "mixModeChanged", generation: generation)
        })

        return list
    }

    private func scheduleEngineRecovery(reason: String, generation: UInt64) {
        engineRebuildQueue.async { [weak self] in
            guard let self, !self.isCancelled(generation: generation) else { return }
            NSLog("🔊 [NativeVirtualAppAudio] Recovering AVAudioEngine (reason=%@)", reason)
            self.bufferTracker.reset()
            do {
                try self.configureAudioSession()
                self.stateLock.lock()
                let currentEngine = self.audioEngine
                let currentNode = self.playerNode
                self.stateLock.unlock()

                if let currentEngine, let currentNode, currentEngine.isRunning {
                    if !currentNode.isPlaying {
                        currentNode.play()
                    }
                    return
                }

                // Rebuild cleanly after hardware route change / interruption
                let newEngine = AVAudioEngine()
                let newNode = AVAudioPlayerNode()
                newEngine.attach(newNode)
                newEngine.connect(newNode, to: newEngine.mainMixerNode, format: self.pcmFormat)
                try newEngine.start()
                newNode.play()

                let newObservers = self.registerAudioObservers(for: newEngine, generation: generation)

                self.stateLock.lock()
                let stillValid = (!self.isStopped && self.generation == generation)
                let oldNode = self.playerNode
                let oldEngine = self.audioEngine
                let oldObservers = self.notificationObservers
                if stillValid {
                    self.audioEngine = newEngine
                    self.playerNode = newNode
                    self.notificationObservers = newObservers
                }
                self.stateLock.unlock()

                for obs in oldObservers {
                    NotificationCenter.default.removeObserver(obs)
                }
                oldNode?.stop()
                oldEngine?.stop()

                if !stillValid {
                    for obs in newObservers {
                        NotificationCenter.default.removeObserver(obs)
                    }
                    newNode.stop()
                    newEngine.stop()
                }
            } catch {
                NSLog("⚠️ [NativeVirtualAppAudio] Engine recovery failed (%@): %@", reason, error.localizedDescription)
            }
        }
    }

    // MARK: - Connection Pipeline & Automatic Playback -> Output Fallback

    private enum AttemptFailure: Error {
        case codecDisabled(UInt32)
        case unexpectedCodec(UInt32)
        case connectTimeout
        case streamError(Error)
    }

    private func runAudioPipelineWithFallback(
        serial: String,
        listenPort: Int,
        candidates: [ScrcpyAudioCaptureSource],
        generation: UInt64
    ) {
        do {
            try NativeScrcpyServerDeployer.shared.ensureDeviceReadyAndServerDeployed(
                serial: serial,
                listenPort: listenPort
            )
        } catch {
            if !isCancelled(generation: generation) {
                let msg = error.localizedDescription
                NSLog("❌ [NativeVirtualAppAudio] Deploy failed for %@: %@", serial, msg)
                emit(.error(msg))
                stop(emitMuted: false)
            }
            return
        }

        for (index, source) in candidates.enumerated() {
            guard !isCancelled(generation: generation) else { return }
            let hasNextFallback = (index + 1) < candidates.count
            clearServerLogs()

            do {
                try runSingleAudioAttempt(
                    serial: serial,
                    listenPort: listenPort,
                    source: source,
                    generation: generation
                )
                return
            } catch let failure as AttemptFailure {
                guard !isCancelled(generation: generation) else { return }
                let logs = snapshotServerLogs()
                let failedCodecID: UInt32? = {
                    if case let .codecDisabled(cid) = failure { return cid }
                    return nil
                }()

                if source.isPlayback && hasNextFallback &&
                    ScrcpyRawAudioProtocol.shouldFallbackFromPlaybackToOutput(codecID: failedCodecID, serverLogs: logs) {
                    NSLog("⚠️ [NativeVirtualAppAudio] playback capture unavailable on %@ (logs=%@); transparently falling back to audio_source=output",
                          serial, logs.last ?? "none")
                    continue
                }

                let fallbackDesc: String = {
                    switch failure {
                    case .connectTimeout:
                        return NSLocalizedString("Unable to connect Android audio stream.", comment: "Virtual audio connect error")
                    case .codecDisabled:
                        return NSLocalizedString("Android disabled audio capture.", comment: "Android disabled audio capture")
                    case .unexpectedCodec(let cid):
                        return "Unexpected audio codec id: 0x\(String(format: "%08x", cid))"
                    case .streamError(let underlying):
                        return underlying.localizedDescription
                    }
                }()
                let summary = ScrcpyRawAudioProtocol.summarizeServerAudioError(
                    codecID: failedCodecID,
                    serverLogs: logs,
                    fallbackError: fallbackDesc
                )
                NSLog("❌ [NativeVirtualAppAudio] Audio stream failed for %@ (source=%@): %@ | serverLogs=%@",
                      serial, source.serverAudioSourceName, summary, logs.joined(separator: " | "))
                emit(.error(summary))
                stop(emitMuted: false)
                return
            } catch {
                guard !isCancelled(generation: generation) else { return }
                let logs = snapshotServerLogs()
                let summary = ScrcpyRawAudioProtocol.summarizeServerAudioError(
                    codecID: nil,
                    serverLogs: logs,
                    fallbackError: error.localizedDescription
                )
                NSLog("❌ [NativeVirtualAppAudio] Unexpected audio error for %@: %@", serial, summary)
                emit(.error(summary))
                stop(emitMuted: false)
                return
            }
        }
    }

    private func runSingleAudioAttempt(
        serial: String,
        listenPort: Int,
        source: ScrcpyAudioCaptureSource,
        generation: UInt64
    ) throws {
        let allocatedSCID = NativeVirtualAppResourceAllocator.shared.allocateSCID()
        stateLock.lock()
        if isStopped || self.generation != generation {
            stateLock.unlock()
            NativeVirtualAppResourceAllocator.shared.releaseSCID(allocatedSCID)
            return
        }
        scid = allocatedSCID
        activeSource = source
        stateLock.unlock()

        var openedShellSock: ADBPOSIXSocket? = nil
        var openedAudioSock: ADBPOSIXSocket? = nil
        var cleanedUp = false

        func cleanupAttemptSocketsAndSCID() {
            guard !cleanedUp else { return }
            cleanedUp = true
            stateLock.lock()
            let shouldRelease = (self.scid == allocatedSCID)
            if shouldRelease { self.scid = nil }
            if self.serverShellSocket === openedShellSock { self.serverShellSocket = nil }
            if self.audioSocket === openedAudioSock { self.audioSocket = nil }
            stateLock.unlock()

            openedAudioSock?.close()
            openedShellSock?.close()
            if shouldRelease {
                Self.releaseAndKillSCID(allocatedSCID, serial: serial)
            }
        }
        defer { cleanupAttemptSocketsAndSCID() }

        let scidHex = String(format: "%08x", allocatedSCID & 0x7FFF_FFFF)
        let cmd = ScrcpyRawAudioProtocol.buildAudioServerCommand(scid: allocatedSCID, source: source)

        let shellSock: ADBPOSIXSocket
        do {
            shellSock = try ADBPOSIXSocket.connectLocalADB(port: listenPort, timeoutSeconds: 8.0)
            try shellSock.switchTransport(serial: serial)
            try shellSock.sendADBRequest("shell:\(cmd)")
            // CRITICAL: Clear SO_RCVTIMEO so stdout reader never exits after 8s of quiet logs.
            shellSock.setReadTimeout(seconds: ScrcpyRawAudioProtocol.streamingReadTimeoutSeconds)
        } catch {
            throw AttemptFailure.streamError(error)
        }
        openedShellSock = shellSock

        stateLock.lock()
        let shellAccepted = (!isStopped && self.generation == generation)
        if shellAccepted {
            serverShellSocket = shellSock
        }
        stateLock.unlock()
        if !shellAccepted { return }

        // Continuously drain and capture trailing scrcpy-server stdout/stderr lines
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var remainder = ""
            while let self, !self.isCancelled(generation: generation) {
                guard let chunk = shellSock.readChunk(maxBytes: 1024) else { break }
                let text = String(decoding: chunk, as: UTF8.self)
                let combined = remainder + text
                let parts = combined.components(separatedBy: "\n")
                remainder = parts.last ?? ""
                for line in parts.dropLast() {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        self.appendServerLog(trimmed)
                    }
                }
            }
        }

        // Connect to `localabstract:scrcpy_<scid>` AND read the 1-byte dummy byte INSIDE the retry loop
        // (matching `NativeVirtualAppSession.connectAbstractSocketWithRetry`).
        let abstractName = "localabstract:scrcpy_\(scidHex)"
        var connectedAudioSock: ADBPOSIXSocket? = nil
        for _ in 0..<55 {
            if isCancelled(generation: generation) { return }
            if let candidate = try? ADBPOSIXSocket.connectLocalADB(port: listenPort, timeoutSeconds: 2.5) {
                do {
                    try candidate.switchTransport(serial: serial)
                    try candidate.sendADBRequest(abstractName)
                    _ = try candidate.readExact(1) // tunnel_forward dummy byte
                    connectedAudioSock = candidate
                    break
                } catch {
                    candidate.close()
                }
            }
            usleep(85_000)
        }

        guard let aSock = connectedAudioSock else {
            throw AttemptFailure.connectTimeout
        }
        openedAudioSock = aSock

        stateLock.lock()
        let audioAccepted = (!isStopped && self.generation == generation)
        if audioAccepted {
            audioSocket = aSock
        }
        stateLock.unlock()
        if !audioAccepted { return }

        // Bounded timeout for handshake (64B device meta + 4B audio codec ID)
        aSock.setTCPNoDelay(true)
        aSock.setReadTimeout(seconds: ScrcpyRawAudioProtocol.handshakeReadTimeoutSeconds)

        let codecID: UInt32
        do {
            _ = try aSock.readExact(64)
            let codecData = try aSock.readExact(4)
            codecID = codecData.withUnsafeBytes { ptr -> UInt32 in
                let b = ptr.bindMemory(to: UInt8.self)
                return (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
            }
        } catch {
            throw AttemptFailure.streamError(error)
        }

        if codecID == ScrcpyRawAudioProtocol.disabledCodecID || codecID == ScrcpyRawAudioProtocol.errorCodecID {
            // Brief grace wait so the server's final stderr explanation flushes into `serverLogRing`
            usleep(120_000)
            throw AttemptFailure.codecDisabled(codecID)
        }
        guard codecID == ScrcpyRawAudioProtocol.rawCodecID else {
            throw AttemptFailure.unexpectedCodec(codecID)
        }

        // CRITICAL FIX: Clear SO_RCVTIMEO to 0 (infinite blocking read) before entering the media loop
        // so Android silence / paused playback (>3s without audio packets) NEVER kills the audio stream!
        aSock.setReadTimeout(seconds: ScrcpyRawAudioProtocol.streamingReadTimeoutSeconds)
        aSock.setReceiveBufferSize(256 * 1024)

        do {
            try setupAudioEngine(generation: generation)
        } catch {
            throw AttemptFailure.streamError(error)
        }
        if isCancelled(generation: generation) { return }

        NSLog("🔊 [NativeVirtualAppAudio] Streaming started for %@ (source=%@)", serial, source.serverAudioSourceName)
        emit(.streaming)

        var headerBuf = Data(count: 12)
        var payloadBuf = Data()

        // Continuous 12-byte frame header + raw PCM payload loop
        while !isCancelled(generation: generation) {
            do {
                try aSock.readExact(into: &headerBuf, count: 12)
            } catch {
                throw AttemptFailure.streamError(error)
            }

            let ptsAndFlags = headerBuf.withUnsafeBytes { ptr -> UInt64 in
                let b = ptr.bindMemory(to: UInt8.self)
                var v: UInt64 = 0
                for i in 0..<8 { v = (v << 8) | UInt64(b[i]) }
                return v
            }
            let packetSize = headerBuf.withUnsafeBytes { ptr -> UInt32 in
                let b = ptr.bindMemory(to: UInt8.self)
                return (UInt32(b[8]) << 24) | (UInt32(b[9]) << 16) | (UInt32(b[10]) << 8) | UInt32(b[11])
            }

            // Session meta header has MSB=1 and carries NO trailing payload.
            if ScrcpyRawAudioProtocol.isSessionPacket(ptsAndFlags: ptsAndFlags) {
                continue
            }

            guard packetSize > 0 && packetSize <= 512 * 1024 else {
                if packetSize == 0 { continue }
                break
            }

            do {
                try aSock.readExact(into: &payloadBuf, count: Int(packetSize))
            } catch {
                throw AttemptFailure.streamError(error)
            }

            // Exact v5.2 config packet check (`1 << 62`, NOT `1 << 63`).
            if ScrcpyRawAudioProtocol.isConfigPacket(ptsAndFlags: ptsAndFlags) {
                continue
            }

            schedulePCM(Data(payloadBuf.prefix(Int(packetSize))), generation: generation)
        }
    }

    private func schedulePCM(_ data: Data, generation: UInt64) {
        stateLock.lock()
        let node = playerNode
        let engine = audioEngine
        stateLock.unlock()

        guard let node, let engine else { return }

        if !engine.isRunning {
            scheduleEngineRecovery(reason: "engineStoppedDuringSchedule", generation: generation)
            return
        }
        if !node.isPlaying {
            node.play()
        }

        // Only reserve a slot when `engine.isRunning` is true so completion callbacks are guaranteed.
        guard bufferTracker.tryReserveSlot(engineRunning: engine.isRunning) else {
            return
        }

        guard let buffer = ScrcpyRawAudioProtocol.makeFloat32PCMBuffer(fromLE16Interleaved: data, format: pcmFormat) else {
            bufferTracker.markBufferCompleted()
            return
        }

        node.scheduleBuffer(buffer) { [weak self] in
            self?.bufferTracker.markBufferCompleted()
        }
    }
}

// MARK: - 5. Device-Scoped Shared Audio Coordinator (1 Stream Per Android Device)

@MainActor
public final class NativeVirtualAppAudioCoordinator: ObservableObject {
    public static let shared = NativeVirtualAppAudioCoordinator()

    private final class AtomicActiveCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count: Int = 0
        func set(_ value: Int) {
            lock.lock()
            count = value
            lock.unlock()
        }
        func hasAny() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return count > 0
        }
    }

    private nonisolated static let atomicActiveStreams = AtomicActiveCounter()

    /// Thread-safe check used by `BackgroundKeepAliveManager` so stopping silent keep-alive
    /// never deactivates `AVAudioSession` while any multi-app shared audio stream is playing.
    nonisolated public static var hasAnyActiveAudioStreamAtomic: Bool {
        atomicActiveStreams.hasAny()
    }

    public typealias PlayerFactory = () -> NativeVirtualAppAudioPlayer

    private final class DeviceChannel {
        let deviceKey: String
        var activeSerial: String
        var knownAndroidMajorVersion: Int?
        var state: VirtualAppAudioState = .muted
        var attachedWindows: [UUID: (VirtualAppAudioState) -> Void] = [:]
        var userExplicitlyMuted: Bool = false
        var activeDuplicateToPhone: Bool = false
        var player: NativeVirtualAppAudioPlayer?
        weak var lastToastWindow: UIWindow?

        init(deviceKey: String, serial: String, knownAndroidMajorVersion: Int?) {
            self.deviceKey = deviceKey
            self.activeSerial = serial
            self.knownAndroidMajorVersion = knownAndroidMajorVersion
        }
    }

    private var channels: [String: DeviceChannel] = [:]
    private var windowToDeviceKey: [UUID: String] = [:]
    private let playerFactory: PlayerFactory
    private let listenPortProvider: () -> Int
    private let mainScreenOccupancyChecker: @MainActor (String) -> Bool

    public init(
        playerFactory: @escaping PlayerFactory = { NativeVirtualAppAudioPlayer() },
        listenPortProvider: @escaping () -> Int = { Int(ADBClient.shared().listenPort) },
        mainScreenOccupancyChecker: @escaping @MainActor (String) -> Bool = { serial in
            NativeVirtualAppAudioCoordinator.defaultIsMainScreenAudioOccupying(serial: serial)
        }
    ) {
        self.playerFactory = playerFactory
        self.listenPortProvider = listenPortProvider
        self.mainScreenOccupancyChecker = mainScreenOccupancyChecker
    }

    public static func normalizedDeviceKey(forSerial serial: String) -> String {
        serial.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Checks whether the legacy SDL3 main-screen mirroring session is actively occupying audio
    /// for the same Android device (`serial` / host).
    public static func defaultIsMainScreenAudioOccupying(serial: String) -> Bool {
        let manager = SessionConnectionManager.shared
        guard manager.connectionStatus.isActive,
              let session = manager.currentSession,
              session.deviceType == .adb,
              session.adbOptions.enableAudio else {
            return false
        }
        let targetNorm = normalizedDeviceKey(forSerial: serial)
        guard !targetNorm.isEmpty else { return false }

        let targetHost = extractHost(fromSerial: targetNorm)
        var activeCandidates: [String] = []
        if let actualH = manager.actualHost, let actualP = manager.actualPort, !actualH.isEmpty, !actualP.isEmpty {
            activeCandidates.append(normalizedDeviceKey(forSerial: "\(actualH):\(actualP)"))
        }
        activeCandidates.append(normalizedDeviceKey(forSerial: "\(session.hostReal):\(session.port)"))

        if activeCandidates.contains(targetNorm) {
            return true
        }
        if !targetHost.isEmpty {
            return activeCandidates.contains { extractHost(fromSerial: $0) == targetHost }
        }
        return false
    }

    private static func extractHost(fromSerial serial: String) -> String {
        if let idx = serial.lastIndex(of: ":") {
            return String(serial[..<idx])
        }
        return serial
    }

    // MARK: - Window Registration & Shared State Synchronization

    public func attachWindow(
        windowID: UUID,
        serial: String,
        knownAndroidMajorVersion: Int? = nil,
        onStateChanged: @escaping (VirtualAppAudioState) -> Void
    ) {
        let key = Self.normalizedDeviceKey(forSerial: serial)
        guard !key.isEmpty else { return }

        if let prevKey = windowToDeviceKey[windowID], prevKey != key {
            detachWindow(windowID: windowID)
        }

        let channel = channels[key] ?? {
            let created = DeviceChannel(
                deviceKey: key,
                serial: serial,
                knownAndroidMajorVersion: knownAndroidMajorVersion
            )
            channels[key] = created
            return created
        }()
        channel.activeSerial = serial
        if let knownAndroidMajorVersion {
            channel.knownAndroidMajorVersion = knownAndroidMajorVersion
        }
        channel.attachedWindows[windowID] = onStateChanged
        windowToDeviceKey[windowID] = key

        // Immediately sync the newly attached window with the device's current shared audio state
        onStateChanged(channel.state)
    }

    public func detachWindow(windowID: UUID) {
        guard let key = windowToDeviceKey.removeValue(forKey: windowID),
              let channel = channels[key] else {
            return
        }
        channel.attachedWindows.removeValue(forKey: windowID)

        if channel.attachedWindows.isEmpty {
            channel.player?.stop(emitMuted: false)
            channel.player = nil
            channel.state = .muted
            channels.removeValue(forKey: key)
            refreshAtomicActiveCounter()
        }
    }

    public func currentState(forSerial serial: String) -> VirtualAppAudioState {
        let key = Self.normalizedDeviceKey(forSerial: serial)
        return channels[key]?.state ?? .muted
    }

    public func attachedWindowCount(forSerial serial: String) -> Int {
        let key = Self.normalizedDeviceKey(forSerial: serial)
        return channels[key]?.attachedWindows.count ?? 0
    }

    public var activeChannelCount: Int {
        channels.values.filter { $0.state.isActive }.count
    }

    // MARK: - Auto-Start & User Toggle

    /// Called once a virtual app window reaches `.streaming`. Automatically enables shared device
    /// audio when `autoEnableMultiWindowAudio` is on, unless the user explicitly muted this device.
    public func autoStartIfEligible(
        forWindowID windowID: UUID,
        serial: String,
        knownAndroidMajorVersion: Int? = nil,
        inWindow window: UIWindow?,
        prefs: MultiWindowPreferencesStore = .shared
    ) {
        guard prefs.autoEnableMultiWindowAudio else { return }
        let key = Self.normalizedDeviceKey(forSerial: serial)
        guard !key.isEmpty else { return }

        guard let channel = channels[key] else { return }
        if let knownAndroidMajorVersion {
            channel.knownAndroidMajorVersion = knownAndroidMajorVersion
        }
        channel.activeSerial = serial
        channel.lastToastWindow = window

        // Respect explicit manual mute and never spawn duplicate streams when already active.
        if channel.userExplicitlyMuted || channel.state.isActive {
            return
        }

        if mainScreenOccupancyChecker(serial) {
            NSLog("ℹ️ [AudioCoordinator] Skipping auto-start on %@ because main-screen mirroring audio is active.", serial)
            return
        }

        startChannelAudio(channel, duplicateToPhone: prefs.multiWindowAudioDuplicateToPhone, showStartToast: false, toastWindow: window)
    }

    public func toggleAudio(
        forWindowID windowID: UUID,
        serial: String,
        knownAndroidMajorVersion: Int? = nil,
        inWindow window: UIWindow?,
        prefs: MultiWindowPreferencesStore = .shared
    ) {
        let key = Self.normalizedDeviceKey(forSerial: serial)
        guard !key.isEmpty else { return }

        let channel = channels[key] ?? {
            let created = DeviceChannel(
                deviceKey: key,
                serial: serial,
                knownAndroidMajorVersion: knownAndroidMajorVersion
            )
            channels[key] = created
            return created
        }()
        channel.activeSerial = serial
        if let knownAndroidMajorVersion {
            channel.knownAndroidMajorVersion = knownAndroidMajorVersion
        }
        channel.lastToastWindow = window

        if channel.state.isActive {
            channel.userExplicitlyMuted = true
            channel.player?.stop(emitMuted: false)
            updateChannelState(channel, to: .muted, toastWindow: nil)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            RemoteScreenshotController.showToast(
                message: NSLocalizedString("Device audio muted", comment: "Shared device audio muted toast"),
                systemImage: "speaker.slash.fill",
                tint: .systemGray,
                in: window
            )
            return
        }

        if mainScreenOccupancyChecker(serial) {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            RemoteScreenshotController.showToast(
                message: NSLocalizedString(
                    "Main-screen mirroring is currently playing audio for this device. Mute or close main screen first.",
                    comment: "Main screen audio conflict toast"
                ),
                systemImage: "exclamationmark.triangle.fill",
                tint: .systemOrange,
                in: window
            )
            return
        }

        channel.userExplicitlyMuted = false
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        startChannelAudio(channel, duplicateToPhone: prefs.multiWindowAudioDuplicateToPhone, showStartToast: true, toastWindow: window)
    }

    /// Hot-restarts any currently streaming multi-app device audio when the user flips
    /// "Keep Audio Playing on Phone (Android 13+)" in Settings.
    public func handleDuplicateToPhonePreferenceChanged(_ enabled: Bool) {
        for channel in channels.values where channel.state.isActive && channel.activeDuplicateToPhone != enabled {
            NSLog("🔊 [AudioCoordinator] Hot-restarting audio for %@ (audio_dup=%@)", channel.activeSerial, enabled ? "true" : "false")
            startChannelAudio(channel, duplicateToPhone: enabled, showStartToast: false, toastWindow: channel.lastToastWindow)
        }
    }

    public func stopAll() {
        for channel in channels.values {
            channel.player?.stop(emitMuted: false)
            channel.player = nil
            updateChannelState(channel, to: .muted, toastWindow: nil)
        }
        channels.removeAll()
        windowToDeviceKey.removeAll()
        refreshAtomicActiveCounter()
    }

    // MARK: - Internal Helpers

    private func startChannelAudio(
        _ channel: DeviceChannel,
        duplicateToPhone: Bool,
        showStartToast: Bool,
        toastWindow: UIWindow?
    ) {
        let listenPort = listenPortProvider()
        guard listenPort > 0 else {
            let msg = NSLocalizedString("Local ADB daemon port is unavailable.", comment: "ADB port error")
            updateChannelState(channel, to: .error(msg), toastWindow: toastWindow)
            return
        }

        let player: NativeVirtualAppAudioPlayer
        if let existing = channel.player {
            player = existing
        } else {
            player = playerFactory()
            channel.player = player
        }

        let deviceKey = channel.deviceKey
        player.onStateChanged = { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self, let liveChannel = self.channels[deviceKey] else { return }
                self.updateChannelState(liveChannel, to: newState, toastWindow: liveChannel.lastToastWindow)
            }
        }

        channel.activeDuplicateToPhone = duplicateToPhone
        updateChannelState(channel, to: .connecting, toastWindow: nil)

        if showStartToast {
            RemoteScreenshotController.showToast(
                message: NSLocalizedString("Starting device audio...", comment: "Shared device audio starting toast"),
                systemImage: "speaker.wave.2.fill",
                tint: .systemBlue,
                in: toastWindow
            )
        }

        player.start(
            serial: channel.activeSerial,
            listenPort: listenPort,
            knownAndroidMajorVersion: channel.knownAndroidMajorVersion,
            duplicateToPhone: duplicateToPhone
        )
    }

    private func updateChannelState(
        _ channel: DeviceChannel,
        to newState: VirtualAppAudioState,
        toastWindow: UIWindow?
    ) {
        let previous = channel.state
        channel.state = newState
        refreshAtomicActiveCounter()

        for (windowID, callback) in channel.attachedWindows {
            callback(newState)
            NativeVirtualAppWindowTracker.shared.updateWindow(
                windowInstanceID: windowID,
                isAudioActive: newState.isActive
            )
        }

        if case let .error(message) = newState, previous != newState {
            NSLog("❌ [AudioCoordinator] Audio error on %@: %@", channel.activeSerial, message)
            RemoteScreenshotController.showToast(
                message: message,
                systemImage: "speaker.slash.fill",
                tint: .systemOrange,
                in: toastWindow
            )
        }
    }

    private func refreshAtomicActiveCounter() {
        let activeCount = channels.values.filter { $0.state.isActive }.count
        Self.atomicActiveStreams.set(activeCount)
    }
}
