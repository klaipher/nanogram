import XCTest
import HLSPlayback

final class HLSNativePlaybackMetricsTests: XCTestCase {
    func testSuspendedSourceWithNoStatusChange() {
        let metrics = HLSNativePlaybackMetrics()
        metrics.noteSource(level: 0, isPlaying: true, now: 0)
        metrics.noteStatus(level: 0, isBuffering: false, playRequested: true, clockEnabled: true, now: 0)
        // The public status stays .playing. Its zero-generation update can be deduplicated.
        metrics.noteSource(level: 0, isPlaying: false, now: 2)
        metrics.noteSource(level: 0, isPlaying: true, now: 202)
        metrics.noteSource(level: 1, isPlaying: true, now: 203)
        metrics.noteSource(level: 1, isPlaying: true, now: 205)
        XCTAssertEqual(metrics.stats.summary.playedTime, 5)
        XCTAssertEqual(metrics.stats.summary.secondsPerLevel, [0: 3, 1: 2])
        XCTAssertEqual(metrics.stats.summary.levelSwitches, 1)
    }

    func testZeroGenerationBeforeSourceAndResumeInReverseOrder() {
        let metrics = HLSNativePlaybackMetrics()
        metrics.noteSource(level: 1, isPlaying: true, now: 0)
        metrics.noteStatus(level: 1, isBuffering: false, playRequested: true, clockEnabled: true, now: 0)
        metrics.noteStatus(level: 1, isBuffering: false, playRequested: true, clockEnabled: false, now: 1)
        metrics.noteSource(level: 1, isPlaying: false, now: 2)
        metrics.noteSource(level: 1, isPlaying: true, now: 202)
        metrics.noteStatus(level: 1, isBuffering: false, playRequested: true, clockEnabled: true, now: 203)
        metrics.noteSource(level: 1, isPlaying: true, now: 204)
        XCTAssertEqual(metrics.stats.summary.playedTime, 2)
    }

    func testContinuingAudioOrPictureInPictureCountsDespiteLongGap() {
        let metrics = HLSNativePlaybackMetrics()
        metrics.noteStatus(level: 0, isBuffering: false, playRequested: true, clockEnabled: true, now: 0)
        metrics.noteSource(level: 0, isPlaying: true, now: 0)
        metrics.noteStatus(level: 0, isBuffering: false, playRequested: false, clockEnabled: false, now: 200)
        metrics.noteSource(level: 0, isPlaying: false, now: 202)
        XCTAssertEqual(metrics.stats.summary.playedTime, 200)
    }

    func testSuspendedBufferingDoesNotCountAsWaitingOrPlaying() {
        let metrics = HLSNativePlaybackMetrics()
        metrics.stats.noteFirstFrame(now: 0)
        metrics.noteSource(level: 1, isPlaying: true, now: 0)
        metrics.noteStatus(level: 1, isBuffering: true, playRequested: true, clockEnabled: true, now: 1)
        metrics.noteSource(level: 1, isPlaying: false, now: 2)
        metrics.noteStatus(level: 1, isBuffering: true, playRequested: true, clockEnabled: false, now: 2)
        metrics.noteStatus(level: 1, isBuffering: false, playRequested: true, clockEnabled: true, now: 202)
        metrics.noteSource(level: 1, isPlaying: true, now: 202)
        metrics.noteSource(level: 1, isPlaying: true, now: 205)
        XCTAssertEqual(metrics.stats.summary.stallTime, 1)
        XCTAssertEqual(metrics.stats.summary.stallCount, 1)
        XCTAssertEqual(metrics.stats.summary.playedTime, 3)
    }

    func testSourcePositionAfterSeekDoesNotClearPendingWait() {
        let metrics = HLSNativePlaybackMetrics()
        metrics.stats.noteFirstFrame(now: 0)
        metrics.noteSource(level: 1, isPlaying: true, now: 0)
        metrics.noteStatus(level: 1, isBuffering: false, playRequested: true, clockEnabled: true, now: 0)
        metrics.stats.noteSeek(now: 1)
        metrics.noteSource(level: 1, isPlaying: true, now: 1)
        metrics.noteStatus(level: 1, isBuffering: true, playRequested: true, clockEnabled: true, now: 1)
        metrics.noteStatus(level: 1, isBuffering: false, playRequested: true, clockEnabled: true, now: 3)
        XCTAssertEqual(metrics.stats.summary.stallCount, 0)
        XCTAssertEqual(metrics.stats.summary.seekWaitCount, 1)
        XCTAssertEqual(metrics.stats.summary.seekWaitTime, 2)
    }
}
