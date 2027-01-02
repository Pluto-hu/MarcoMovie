// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// A seek target or a frame cached before going to the background is not proof
/// of progress. Only a second decoder sample near the requested location counts.
public struct PlaybackTransition: Sendable {
    public enum Action: Equatable, Sendable { case none, redraw, reopen }
    public private(set) var targetMs: Int64?
    private var baseline: Int64?
    private var started: TimeInterval?
    private var retried = false
    private var isSeek = false
    private var decoderSeeking = false
    private var pendingRequestID: UInt64?

    public init() {}

    public mutating func begin(at positionMs: Int64, seeking: Bool, requestID: UInt64? = nil) {
        targetMs = max(0, positionMs)
        pendingRequestID = requestID
        isSeek = seeking
        decoderSeeking = false
        suspend()
    }

    public mutating func suspend() {
        baseline = nil
        started = nil
        retried = false
    }

    /// A prior command can still deliver its final timestamp after a newer
    /// gesture. Do not persist that timestamp or use it as the recovery offset.
    public func acceptsCompletion(durationMs: Int64) -> Bool {
        guard let targetMs, isSeek, durationMs > 0 else { return true }
        return durationMs - targetMs <= 2_000
    }

    public func accepts(_ positionMs: Int64) -> Bool {
        guard let targetMs, isSeek else { return true }
        return positionMs >= 0 && abs(positionMs - targetMs) <= 2_000
    }

    /// Only a seek followed by a restart from the current decoder confirms
    /// a landing outside the normal tolerance (e.g. long GOP or HLS).
    public mutating func decoderDidSeek(requestID: UInt64) {
        // MPV_EVENT_SEEK is untagged. An old seek/restart pair may arrive
        // after a new gesture, so only trust the matching command reply.
        guard isSeek, requestID == pendingRequestID else { return }
        decoderSeeking = true
    }

    @discardableResult
    public mutating func decoderDidRestart(at positionMs: Int64) -> Bool {
        guard decoderSeeking, isSeek, positionMs >= 0 else { return false }
        targetMs = positionMs
        return admit(positionMs)
    }

    public mutating func admit(_ positionMs: Int64) -> Bool {
        guard accepts(positionMs) else { return false }
        if isSeek {
            baseline = positionMs
            isSeek = false
            decoderSeeking = false
        }
        return true
    }

    public mutating func check(now: TimeInterval, eligible: Bool,
                               positionMs: Int64, outputReady: Bool) -> Action {
        guard targetMs != nil else { return .none }
        guard eligible else { suspend(); return .none }
        let elapsed = now - (started ?? now)
        if started == nil { started = now }
        // A controller publishes a seek target immediately. Never let this
        // optimistic value unlock stale timestamps or prove forward progress.
        if outputReady && positionMs >= 0 && !isSeek {
            if let base = baseline, (60...6_000).contains(positionMs - base) {
                self = PlaybackTransition()
                return .none
            }
            baseline = positionMs
        }
        if elapsed >= 5 {
            self = PlaybackTransition()
            return .reopen
        }
        if elapsed >= 1 && !retried {
            retried = true
            return .redraw
        }
        return .none
    }
}
