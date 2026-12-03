import Foundation
import QuartzCore

/// The slow-mode ring around the send button: the part of the period left, `(deadline - now) / duration`, emptying
/// linearly to the deadline (wall clock, as the deadline is). Drawn by one linear `strokeEnd` animation instead of a
/// 60 Hz timer (owner decision 2026-12-02): the same values at every moment, with no app wake-ups.
struct SlowmodeRingProgress {
    /// Seconds to the deadline, zero once it passed.
    let remaining: Double
    /// The ring's `strokeEnd` now (above 1 draws a full ring, as before).
    let fraction: Double

    init(now: Double, deadline: Int32, duration: Int32) {
        self.remaining = max(0.0, Double(deadline) - now)
        // As the timer computed it: a duration under 0.1 s counts as 0.1 s.
        self.fraction = self.remaining / max(0.1, Double(duration))
    }

    /// The model value under the animation: where it ends.
    var modelStrokeEnd: Double {
        return 0.0
    }

    /// From now to the deadline; nil when the ring is already empty. Kept on the layer when done (the model value is the
    /// same), so the app going to the background cannot remove it half way.
    func makeAnimation() -> CABasicAnimation? {
        guard self.remaining > 0.0 else {
            return nil
        }
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = NSNumber(value: self.fraction)
        animation.toValue = NSNumber(value: 0.0)
        animation.duration = self.remaining
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        animation.isRemovedOnCompletion = false
        animation.fillMode = .forwards
        return animation
    }
}
