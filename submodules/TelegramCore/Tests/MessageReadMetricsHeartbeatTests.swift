import Foundation
import Postbox
import SwiftSignalKit
import XCTest
@testable import TelegramCore

/// The tracker wakes up only for the 5-minute cap (owner decision 2026-12-02): one timer armed for the earliest cap of a
/// read in view, not a 1 s heartbeat. Everything else (a post leaving, the user's input, the screen going away) is
/// accounted when it happens. Shared with the News feed, whose reads must come out the same.
final class MessageReadMetricsHeartbeatTests: XCTestCase {
    private let peer = PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(78))

    private func entry(_ id: Int32) -> MessageReadMetricsTracker.VisibleMessageEntry {
        let message = MessageId(peerId: self.peer, namespace: Namespaces.Message.Cloud, id: id)
        return .init(messageId: message, visibleTopPx: 0, visibleBottomPx: 400, postHeightPx: 400, viewportHeightPx: 800)
    }

    private func spin(_ seconds: Double) {
        let done = expectation(description: "waited")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            done.fulfill()
        }
        wait(for: [done], timeout: seconds + 10.0)
    }

    func testTheCapDeadlineIsTheEarliestStartPlusTheCap() {
        XCTAssertNil(MessageReadMetricsTracker.capDeadline(phaseStartTimes: [], maxPhaseDuration: 300.0))
        XCTAssertEqual(MessageReadMetricsTracker.capDeadline(phaseStartTimes: [12.0, 5.0, 40.0], maxPhaseDuration: 300.0), 305.0)
    }

    func testOneTimerForTheEarliestReadInView() {
        let tracker = MessageReadMetricsTracker(surface: .channel)
        XCTAssertNil(tracker.heartbeatDeadlineForTesting, "nothing in view: no timer")
        tracker.updateVisibleMessages([self.entry(1)])
        let first = tracker.heartbeatDeadlineForTesting
        XCTAssertNotNil(first)
        self.spin(0.05)
        tracker.updateVisibleMessages([self.entry(1), self.entry(2)])
        XCTAssertEqual(tracker.heartbeatDeadlineForTesting, first, "a later read does not move the timer")
        tracker.updateVisibleMessages([self.entry(2)])
        let second = tracker.heartbeatDeadlineForTesting
        XCTAssertNotNil(second, "the read still in view keeps a timer")
        XCTAssertGreaterThan(second ?? 0.0, first ?? 0.0, "the post that left no longer arms it")
        tracker.updateVisibleMessages([])
        XCTAssertNil(tracker.heartbeatDeadlineForTesting, "nothing tracked: no timer")
        let _ = tracker.endAllPhases()
    }

    func testTheCapEndsTheReadAndArmsTheNextOne() {
        let cap = 0.4
        let tracker = MessageReadMetricsTracker(surface: .feed, maxPhaseDuration: cap)
        var metrics: [TelegramMessageReadMetric] = []
        let subscription = tracker.completedMetrics.start(next: { metrics.append($0) })
        tracker.updateVisibleMessages([self.entry(1)])
        self.spin(cap + 0.25)
        XCTAssertEqual(metrics.count, 1, "the cap ended the first read")
        XCTAssertEqual(Double(metrics.first?.timeInViewMs ?? 0), cap * 1000.0, accuracy: 150.0)
        XCTAssertNotNil(tracker.heartbeatDeadlineForTesting, "an active user's post in view starts its next read, with its own cap")
        self.spin(cap)
        XCTAssertEqual(metrics.count, 2, "the next read reached its cap too")
        metrics += tracker.endAllPhases()
        XCTAssertNil(tracker.heartbeatDeadlineForTesting)
        subscription.dispose()
    }

    func testAnIdleScreenIsParkedAtTheCapWithNoTimer() {
        let cap = 0.4
        let tracker = MessageReadMetricsTracker(surface: .feed, maxPhaseDuration: cap, userActivityTimeout: 0.1)
        var metrics: [TelegramMessageReadMetric] = []
        let subscription = tracker.completedMetrics.start(next: { metrics.append($0) })
        tracker.updateVisibleMessages([self.entry(1)])
        self.spin(cap + 0.25)
        XCTAssertEqual(metrics.count, 1)
        XCTAssertNil(tracker.heartbeatDeadlineForTesting, "parked: nothing wakes the tracker until the next input")
        tracker.reportUserActivity()
        XCTAssertNotNil(tracker.heartbeatDeadlineForTesting, "the input starts a new read and its cap")
        metrics += tracker.endAllPhases()
        subscription.dispose()
    }
}
