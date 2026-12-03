import Foundation

/// When a quiz's countdown (`PollBubbleTimerNode`) must redraw. In its last minute the ring and its sparks move every
/// frame; above that only the text changes: once a second (minutes and seconds), or once an hour above an hour. Upstream
/// ran a display link for the whole countdown, 60 wake-ups a second for a text that changes once a second at most
/// (owner decision 2026-12-02: it sleeps until the next change).
enum PollBubbleTimerSchedule {
    enum Next: Equatable {
        /// The deadline passed: nothing changes any more.
        case finished
        /// The ring runs: redraw every frame.
        case everyFrame
        /// Nothing visible changes for this many seconds.
        case after(Double)
    }

    /// How long after the change a one-shot wake comes, so the rounding it reads has already moved.
    static let margin: Double = 0.005

    /// Seconds shown at and below which the ring runs (`updateValues`' `timerInterval`).
    static let ringSeconds: Int = 60

    /// - Parameters:
    ///   - remaining: the seconds left until the deadline (+1 s, as the node counts), not limited by `timeout`.
    ///   - timeout: the quiz's period; the node shows at most this.
    static func next(remaining: Double, timeout: Int32) -> Next {
        let shown = min(Double(timeout), max(0.0, remaining))
        if shown <= .ulpOfOne {
            return .finished
        }
        // As `updateValues` rounds it.
        let value = Int(shown.rounded())
        if value <= PollBubbleTimerSchedule.ringSeconds {
            return .everyFrame
        }
        // The next value with another text: one second less, or above an hour the last second of the hour below
        // ("2h" down to 2 h, then "1h"), and "1h" lasts until 60:00.
        let target: Int
        if value > 3600 {
            let hours = value / 3600
            target = hours == 1 ? 3600 : hours * 3600 - 1
        } else {
            target = value - 1
        }
        // `rounded()` gives `target` once the time left is below target + 0.5.
        return .after(max(0.0, remaining - (Double(target) + 0.5)) + PollBubbleTimerSchedule.margin)
    }
}
