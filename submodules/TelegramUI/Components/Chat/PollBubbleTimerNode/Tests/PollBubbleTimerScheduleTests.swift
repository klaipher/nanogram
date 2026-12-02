import XCTest
@testable import PollBubbleTimerNode

/// A quiz's countdown wakes the app only when what it shows changes (owner decision 2026-12-02): every frame while the
/// ring and its sparks run (the last minute), and above that once per change of its text. It ran a 60 Hz display link
/// for its whole duration, on screen or not.
final class PollBubbleTimerScheduleTests: XCTestCase {
    private func next(_ remaining: Double, timeout: Int32 = 3600 * 5) -> PollBubbleTimerSchedule.Next {
        return PollBubbleTimerSchedule.next(remaining: remaining, timeout: timeout)
    }

    /// The text the node shows for a remaining time: whole seconds as `updateValues` rounds them, hours above an hour.
    private func text(_ remaining: Double, timeout: Int32 = 3600 * 5) -> String {
        let value = Int((min(Double(timeout), max(0.0, remaining))).rounded())
        if value > 3600 {
            return "\(value / 3600)h"
        }
        return "\(value / 60):\(value % 60)"
    }

    func testTheLastMinuteRunsEveryFrame() {
        XCTAssertEqual(self.next(60.4), .everyFrame, "60 s shown: the ring is on")
        XCTAssertEqual(self.next(30.0), .everyFrame)
        XCTAssertEqual(self.next(0.2), .everyFrame, "until the deadline, where it reports the timeout")
    }

    func testAnEndedTimerNeverWakes() {
        XCTAssertEqual(self.next(0.0), .finished)
        XCTAssertEqual(self.next(-3.0), .finished)
    }

    func testAboveAMinuteItWakesWhenTheSecondsChange() {
        guard case let .after(delay) = self.next(125.2) else {
            return XCTFail("a one-shot wake")
        }
        // 125 is shown until the remaining time drops below 124.5.
        XCTAssertEqual(delay, 0.7, accuracy: 0.01)
        XCTAssertEqual(self.next(61.0), .after(0.5 + PollBubbleTimerSchedule.margin), "61 becomes 60: the ring starts")
    }

    func testAboveAnHourItWakesWhenTheHoursChange() {
        guard case let .after(delay) = self.next(3.0 * 3600.0 - 10.0) else {
            return XCTFail("a one-shot wake")
        }
        // "2h" until 2 h - 1 s is shown.
        XCTAssertEqual(delay, 3600.0 - 10.0 + 0.5 + PollBubbleTimerSchedule.margin, accuracy: 0.001)
        guard case let .after(lastHour) = self.next(3600.0 + 200.0) else {
            return XCTFail("a one-shot wake")
        }
        // "1h" until 60:00 is shown.
        XCTAssertEqual(lastHour, 199.5 + PollBubbleTimerSchedule.margin, accuracy: 0.001)
    }

    /// Simulated over a whole countdown: the text read right after each wake is the one a 60 Hz link would show then,
    /// and between two wakes the text never changes.
    func testWakesExactlyWhenTheTextChanges() {
        for timeout: Int32 in [90, 600, 3600 * 3, 3600 * 24] {
            var remaining = Double(timeout) - 0.37
            var wakes = 0
            while true {
                let next = PollBubbleTimerSchedule.next(remaining: remaining, timeout: timeout)
                guard case let .after(delay) = next else {
                    XCTAssertEqual(next, .everyFrame, "ends in the ring")
                    XCTAssertLessThanOrEqual(Int(remaining.rounded()), 60)
                    break
                }
                XCTAssertGreaterThan(delay, 0.0)
                let shown = self.text(remaining, timeout: timeout)
                var t = 1.0 / 60.0
                while t < delay - PollBubbleTimerSchedule.margin - 1e-6 {
                    XCTAssertEqual(self.text(remaining - t, timeout: timeout), shown, "no change before the wake (timeout \(timeout), \(remaining - t) left)")
                    t += 1.0 / 60.0
                }
                remaining -= delay
                XCTAssertNotEqual(self.text(remaining, timeout: timeout), shown, "the wake shows the change (timeout \(timeout))")
                wakes += 1
                XCTAssertLessThan(wakes, 100_000)
            }
            let expected = timeout > 3600 ? Int(timeout) / 3600 + 3600 - 60 : Int(timeout) - 60
            XCTAssertLessThanOrEqual(wakes, expected + 1, "one wake per change of the text (timeout \(timeout))")
        }
    }

    func testARemainingTimeAboveTheTimeoutWaitsForItsDrop() {
        // The node shows min(timeout, remaining): 600 s shown until the remaining time drops below 599.5.
        guard case let .after(delay) = self.next(605.0, timeout: 600) else {
            return XCTFail("a one-shot wake")
        }
        XCTAssertEqual(delay, 5.5 + PollBubbleTimerSchedule.margin, accuracy: 0.001)
    }
}
