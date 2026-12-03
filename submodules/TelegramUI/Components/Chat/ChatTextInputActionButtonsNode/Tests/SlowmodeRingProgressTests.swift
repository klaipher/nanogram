import XCTest
import QuartzCore
@testable import ChatTextInputActionButtonsNode

/// The slow-mode ring around the send button empties linearly until the deadline. It was redrawn by a 60 Hz timer for as
/// long as slow mode lasted (minutes to hours); now one Core Animation animation draws the same line (owner decision
/// 2026-12-02), so the app does not wake for it.
final class SlowmodeRingProgressTests: XCTestCase {
    /// What the 60 Hz timer set at time `now` (`updateSlowmodeProgress` before the change).
    private func timerStrokeEnd(now: Double, deadline: Int32, duration: Int32) -> Double {
        let timeout = max(0.0, Double(deadline) - now)
        return timeout / max(0.1, Double(duration))
    }

    func testTheAnimationDrawsWhatTheTimerDrewAtEveryMoment() {
        for (duration, deadlineOffset) in [(Int32(30), Int32(30)), (Int32(60), Int32(13)), (Int32(3600), Int32(2000)), (Int32(10), Int32(25))] {
            // A quarter of a second into the deadline's second.
            let now = 1_800_000_000.25
            let deadline: Int32 = 1_800_000_000 + deadlineOffset
            let progress = SlowmodeRingProgress(now: now, deadline: deadline, duration: duration)
            guard let animation = progress.makeAnimation() else {
                return XCTFail("a ring with time left animates")
            }
            XCTAssertEqual(animation.keyPath, "strokeEnd")
            XCTAssertEqual(animation.timingFunction, CAMediaTimingFunction(name: .linear))
            let from = (animation.fromValue as? NSNumber)?.doubleValue ?? -1.0
            let to = (animation.toValue as? NSNumber)?.doubleValue ?? -1.0
            XCTAssertEqual(to, 0.0)
            XCTAssertEqual(progress.modelStrokeEnd, 0.0, "it stays empty after the deadline, as the timer left it")
            // Linear from `from` to `to` over the animation's duration, against the timer's formula (to 1e-6: the
            // timestamps near 1.8e9 s carry ~2e-7 s of rounding).
            var t = 0.0
            while t <= animation.duration + 1.0 {
                let animated = t >= animation.duration ? to : from + (to - from) * (t / animation.duration)
                XCTAssertEqual(animated, self.timerStrokeEnd(now: now + t, deadline: deadline, duration: duration), accuracy: 1e-6, "duration \(duration), at +\(t) s")
                t += animation.duration / 97.0
            }
        }
    }

    func testAShortDurationIsCountedAsATenthOfASecond() {
        let progress = SlowmodeRingProgress(now: 100.0, deadline: 100, duration: 0)
        XCTAssertNil(progress.makeAnimation(), "nothing left")
        let running = SlowmodeRingProgress(now: 99.95, deadline: 100, duration: 0)
        XCTAssertEqual(running.fraction, 0.05 / 0.1, accuracy: 1e-6)
    }

    func testPastTheDeadlineTheRingIsEmptyAndStill() {
        let progress = SlowmodeRingProgress(now: 2000.0, deadline: 1990, duration: 30)
        XCTAssertEqual(progress.fraction, 0.0)
        XCTAssertEqual(progress.remaining, 0.0)
        XCTAssertNil(progress.makeAnimation())
    }
}
