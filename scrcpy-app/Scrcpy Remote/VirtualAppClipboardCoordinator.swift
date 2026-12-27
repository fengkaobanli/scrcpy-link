//
//  VirtualAppClipboardCoordinator.swift
//  Scrcpy Remote
//
//  Process-wide clipboard echo suppression & multi-window inbound deduplication:
//  - Suppresses clipboard echoes bounced back from sibling virtual display servers
//    within 1.2s after iOS sends `SET_CLIPBOARD(paste: true)` for direct CJK/Unicode input,
//    protecting the local iPad/iPhone clipboard from being overwritten by typed text.
//  - Deduplicates concurrent `DEVICE_MSG_TYPE_CLIPBOARD` notifications sent by multiple
//    open `scrcpy-server-v52` windows so a single Android copy writes `UIPasteboard` once.
//

import Foundation

public final class VirtualAppClipboardCoordinator: @unchecked Sendable {
    public static let shared = VirtualAppClipboardCoordinator()

    public static let defaultEchoSuppressionWindow: TimeInterval = 1.2
    public static let defaultInboundDedupWindow: TimeInterval = 1.5

    private let lock = NSLock()
    private let echoSuppressionWindow: TimeInterval
    private let inboundDedupWindow: TimeInterval
    private let nowProvider: () -> TimeInterval

    private var recentDirectPastes: [(text: String, timestamp: TimeInterval)] = []
    private var lastInboundApplied: (text: String, timestamp: TimeInterval)?

    public init(
        echoSuppressionWindow: TimeInterval = VirtualAppClipboardCoordinator.defaultEchoSuppressionWindow,
        inboundDedupWindow: TimeInterval = VirtualAppClipboardCoordinator.defaultInboundDedupWindow,
        nowProvider: @escaping () -> TimeInterval = { CFAbsoluteTimeGetCurrent() }
    ) {
        self.echoSuppressionWindow = max(0.1, echoSuppressionWindow)
        self.inboundDedupWindow = max(0.1, inboundDedupWindow)
        self.nowProvider = nowProvider
    }

    /// Registers a direct-input `SET_CLIPBOARD(paste: true)` payload before sending to Android
    /// so echoes from sibling virtual windows within `echoSuppressionWindow` are dropped.
    public func recordDirectPasteEcho(text: String) {
        guard !text.isEmpty else { return }
        let now = nowProvider()
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredLocked(now: now)
        recentDirectPastes.append((text: text, timestamp: now))
        if recentDirectPastes.count > 24 {
            recentDirectPastes.removeFirst(recentDirectPastes.count - 24)
        }
    }

    /// Returns `true` iff an inbound `DEVICE_MSG_TYPE_CLIPBOARD` text should be written to
    /// `UIPasteboard.general.string`. Returns `false` if it is a direct-paste echo or a
    /// duplicate broadcast from another open virtual window.
    public func shouldApplyInboundAndroidClipboard(text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let now = nowProvider()
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredLocked(now: now)

        if recentDirectPastes.contains(where: { $0.text == text && (now - $0.timestamp) <= echoSuppressionWindow }) {
            return false
        }

        if let last = lastInboundApplied,
           last.text == text,
           (now - last.timestamp) <= inboundDedupWindow {
            return false
        }

        lastInboundApplied = (text: text, timestamp: now)
        return true
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        recentDirectPastes.removeAll()
        lastInboundApplied = nil
    }

    private func pruneExpiredLocked(now: TimeInterval) {
        recentDirectPastes.removeAll { (now - $0.timestamp) > echoSuppressionWindow }
        if let last = lastInboundApplied, (now - last.timestamp) > inboundDedupWindow {
            lastInboundApplied = nil
        }
    }
}
