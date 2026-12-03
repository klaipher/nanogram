import XCTest
@testable import ChatMessageInteractiveMediaNode

/// A playing inline video's badge counts its remaining time down in whole seconds, so its status is rebuilt once per
/// second, when that number changes (owner decision 2026-12-02). It was a 0.5 s repeating timer per playing item, GIFs
/// (whose badge shows no time) included.
final class PlayerPositionTextScheduleTests: XCTestCase {
    func testWakesWhenTheWholeSecondChanges() {
        // Position 3.25 s at media time 100, playing: 4 s is reached 0.75 s later.
        let delay = PlayerPositionTextSchedule.delayUntilChange(timestamp: 3.25, generationTimestamp: 100.0, now: 100.0)
        XCTAssertEqual(delay, 0.75 + PlayerPositionTextSchedule.margin, accuracy: 1e-9)
        // Half a second on, 0.25 s remain.
        let later = PlayerPositionTextSchedule.delayUntilChange(timestamp: 3.25, generationTimestamp: 100.0, now: 100.5)
        XCTAssertEqual(later, 0.25 + PlayerPositionTextSchedule.margin, accuracy: 1e-9)
    }

    func testOnTheSecondItWaitsAWholeSecond() {
        let delay = PlayerPositionTextSchedule.delayUntilChange(timestamp: 7.0, generationTimestamp: 50.0, now: 50.0)
        XCTAssertEqual(delay, 1.0 + PlayerPositionTextSchedule.margin, accuracy: 1e-9)
    }

    func testAPositionBeforeTheStartWaitsForTheFirstSecond() {
        let delay = PlayerPositionTextSchedule.delayUntilChange(timestamp: -0.4, generationTimestamp: 10.0, now: 10.0)
        XCTAssertEqual(delay, 1.4 + PlayerPositionTextSchedule.margin, accuracy: 1e-9)
    }

    /// The whole second the status reads after each wake (truncated, as `updateStatus` converts it) is the next one.
    func testEachWakeReadsTheNextSecond() {
        var now = 1000.0
        let timestamp = 0.37
        let generation = 1000.0
        // Truncated toward zero, as the status's Int32 conversion does.
        func second(_ position: Double) -> Double {
            return position.rounded(.towardZero)
        }
        var previous = second(timestamp)
        for _ in 0 ..< 30 {
            let delay = PlayerPositionTextSchedule.delayUntilChange(timestamp: timestamp, generationTimestamp: generation, now: now)
            XCTAssertGreaterThan(delay, 0.0)
            XCTAssertLessThanOrEqual(delay, 1.0 + PlayerPositionTextSchedule.margin)
            // Just before the wake the second has not changed yet.
            XCTAssertEqual(second(timestamp + (now + delay - 2.0 * PlayerPositionTextSchedule.margin - generation)), previous)
            now += delay
            let shown = second(timestamp + (now - generation))
            XCTAssertEqual(shown, previous + 1.0)
            previous = shown
        }
    }
}
