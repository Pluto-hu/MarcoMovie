// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only

import XCTest
@testable import MarcoIOSCore

final class PlaybackTransitionTests: XCTestCase {
    func testLaterBackwardSeekRejectsStaleTicksAndNeedsRealProgress() {
        var state = PlaybackTransition()
        state.begin(at: 100_000, seeking: true)
        state.begin(at: 20_000, seeking: true)
        XCTAssertFalse(state.accepts(100_000))
        XCTAssertTrue(state.accepts(19_800))
        XCTAssertEqual(state.check(now: 0, eligible: true, positionMs: 100_000, outputReady: true), .none)
        XCTAssertEqual(state.check(now: 1, eligible: true, positionMs: 20_000, outputReady: true), .redraw)
        XCTAssertFalse(state.admit(100_100))
        XCTAssertTrue(state.admit(20_000))
        XCTAssertEqual(state.check(now: 2, eligible: true, positionMs: 20_150, outputReady: true), .none)
        XCTAssertNil(state.targetMs)
    }

    func testSeekCompletionAcceptsDistantKeyframeOnlyAfterCurrentSeek() {
        var state = PlaybackTransition()
        state.begin(at: 90_000, seeking: true, requestID: 1)
        state.decoderDidSeek(requestID: 1)
        state.begin(at: 20_000, seeking: true, requestID: 2)
        XCTAssertFalse(state.decoderDidRestart(at: 90_000))
        state.decoderDidSeek(requestID: 1)
        XCTAssertFalse(state.decoderDidRestart(at: 90_000))
        XCTAssertEqual(state.targetMs, 20_000)
        XCTAssertFalse(state.admit(90_000))
        XCTAssertFalse(state.admit(15_000))
        state.decoderDidSeek(requestID: 2)
        state.decoderDidRestart(at: 15_000)
        XCTAssertEqual(state.targetMs, 15_000)
        XCTAssertTrue(state.admit(15_100))
        XCTAssertEqual(state.check(now: 1, eligible: true, positionMs: 15_100, outputReady: true), .none)
        XCTAssertNil(state.targetMs)
    }

    func testEndOfPreviousPositionDoesNotSkipEpisodeDuringBackwardSeek() {
        var state = PlaybackTransition()
        state.begin(at: 25_000, seeking: true, requestID: 3)
        XCTAssertFalse(state.acceptsCompletion(durationMs: 300_000))
        XCTAssertTrue(state.admit(25_200))
        XCTAssertTrue(state.acceptsCompletion(durationMs: 300_000))
        state.begin(at: 299_500, seeking: true, requestID: 4)
        XCTAssertTrue(state.acceptsCompletion(durationMs: 300_000))
    }

    func testOptimisticSeekWithoutDecoderSamplesStillTimesOut() {
        var state = PlaybackTransition()
        state.begin(at: 42_000, seeking: true)
        XCTAssertEqual(state.check(now: 0, eligible: true, positionMs: 42_000, outputReady: true), .none)
        XCTAssertEqual(state.check(now: 1, eligible: true, positionMs: 42_200, outputReady: true), .redraw)
        XCTAssertEqual(state.check(now: 5, eligible: true, positionMs: 43_000, outputReady: true), .reopen)
    }

    func testPauseAndPipDoNotConsumeTimeoutAndFrozenFrameRecoversOnce() {
        var state = PlaybackTransition()
        state.begin(at: 33_000, seeking: false)
        XCTAssertEqual(state.check(now: 1, eligible: true, positionMs: 33_000, outputReady: true), .none)
        XCTAssertEqual(state.check(now: 9, eligible: false, positionMs: 33_000, outputReady: true), .none)
        XCTAssertEqual(state.check(now: 200, eligible: true, positionMs: 33_000, outputReady: true), .none)
        XCTAssertEqual(state.check(now: 201, eligible: true, positionMs: 33_000, outputReady: true), .redraw)
        XCTAssertEqual(state.check(now: 202, eligible: true, positionMs: 33_000, outputReady: true), .none)
        XCTAssertEqual(state.check(now: 205, eligible: true, positionMs: 33_000, outputReady: true), .reopen)
        XCTAssertEqual(state.check(now: 211, eligible: true, positionMs: 33_000, outputReady: true), .none)
    }

    func testMovingAudioClockWithoutVideoDoesNotPass() {
        var state = PlaybackTransition()
        state.begin(at: 10_000, seeking: false)
        XCTAssertEqual(state.check(now: 0, eligible: true, positionMs: 10_000, outputReady: false), .none)
        XCTAssertEqual(state.check(now: 2, eligible: true, positionMs: 12_000, outputReady: false), .redraw)
        XCTAssertEqual(state.check(now: 5, eligible: true, positionMs: 15_000, outputReady: false), .reopen)
    }
}
