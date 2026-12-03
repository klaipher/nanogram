import Foundation

/// When a playing item's position text (the badge's remaining time, in whole seconds) next changes. The status is
/// rebuilt then and only then, and only while the badge shows a position (not a GIF's title, not a size), on screen.
enum PlayerPositionTextSchedule {
    /// How long after the second turns the wake comes, so the truncation it reads has moved.
    static let margin: Double = 0.005

    /// Seconds until the extrapolated position `timestamp + (now - generationTimestamp)` reaches its next whole second
    /// (the status truncates it: `Int32(...)`), plus `margin`. A position before the start waits for 1 s.
    static func delayUntilChange(timestamp: Double, generationTimestamp: Double, now: Double) -> Double {
        let position = timestamp + (now - generationTimestamp)
        let next = max(1.0, position.rounded(.down) + 1.0)
        return next - position + PlayerPositionTextSchedule.margin
    }
}
