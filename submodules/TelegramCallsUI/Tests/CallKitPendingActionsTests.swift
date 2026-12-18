import XCTest
@testable import TelegramCallsUI

final class CallKitPendingActionsTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    func testAnActionIsAppliedOnceToExactlyItsCall() {
        var pending = CallKitPendingActions()
        let call = UUID()
        pending.store(.answer, uuid: call, now: self.start)
        XCTAssertNil(pending.take(uuid: UUID(), now: self.start))
        XCTAssertEqual(pending.take(uuid: call, now: self.start.addingTimeInterval(1)), .answer)
        XCTAssertNil(pending.take(uuid: call, now: self.start.addingTimeInterval(1)))
    }

    func testAnActionExpiresAfterTenSeconds() {
        var pending = CallKitPendingActions()
        let call = UUID()
        pending.store(.answer, uuid: call, now: self.start)
        XCTAssertNil(pending.take(uuid: call, now: self.start.addingTimeInterval(10.5)))
        XCTAssertTrue(pending.isEmpty)
    }

    func testAnActionAtTheTimeoutBoundaryStillApplies() {
        var pending = CallKitPendingActions()
        let call = UUID()
        pending.store(.end, uuid: call, now: self.start)
        XCTAssertEqual(pending.take(uuid: call, now: self.start.addingTimeInterval(10)), .end)
    }

    func testEndOutlivesAnswerForTheSameCall() {
        var pending = CallKitPendingActions()
        let call = UUID()
        pending.store(.answer, uuid: call, now: self.start)
        pending.store(.end, uuid: call, now: self.start.addingTimeInterval(1))
        pending.store(.answer, uuid: call, now: self.start.addingTimeInterval(2))
        XCTAssertEqual(pending.take(uuid: call, now: self.start.addingTimeInterval(3)), .end)
    }

    func testCallsAreIndependent() {
        var pending = CallKitPendingActions()
        let first = UUID()
        let second = UUID()
        pending.store(.answer, uuid: first, now: self.start)
        pending.store(.end, uuid: second, now: self.start)
        XCTAssertEqual(pending.take(uuid: second, now: self.start), .end)
        XCTAssertEqual(pending.take(uuid: first, now: self.start), .answer)
    }

    func testBackgroundEndBeforeAccountStartupDoesNotReplayTheSameIncomingCall() {
        let uuid = UUID()
        var pending = CallKitPendingActions()
        var history = EndedIncomingHandoffs()
        pending.store(.end, uuid: uuid, now: self.start)
        history.record(uuid: uuid, now: self.start, incoming: true, fulfilled: true)
        let foreground = self.start.addingTimeInterval(74.429)
        XCTAssertNil(pending.take(uuid: uuid, now: foreground))
        XCTAssertTrue(history.isLate(uuid: uuid, now: foreground))
        XCTAssertTrue(history.isLate(uuid: uuid, now: foreground), "both push and network delivery can arrive late")
        XCTAssertFalse(history.isLate(uuid: UUID(), now: foreground), "another call to the same peer stays eligible")
    }

    func testFreshEndStillDrainsThroughTheNormalServerPath() {
        let uuid = UUID()
        var pending = CallKitPendingActions()
        var history = EndedIncomingHandoffs()
        pending.store(.end, uuid: uuid, now: self.start)
        history.record(uuid: uuid, now: self.start, incoming: true, fulfilled: true)
        let deadline = self.start.addingTimeInterval(CallKitPendingActions.timeout)
        XCTAssertFalse(history.isLate(uuid: uuid, now: deadline))
        XCTAssertEqual(pending.take(uuid: uuid, now: deadline), .end)
        XCTAssertTrue(history.isLate(uuid: uuid, now: deadline.addingTimeInterval(0.1)))
    }

    func testUnreportedOutgoingAndFailedEndsCannotBlockIncomingCalls() {
        var history = EndedIncomingHandoffs()
        for (incoming, fulfilled) in [(false, true), (true, false), (false, false)] {
            let uuid = UUID()
            history.record(uuid: uuid, now: self.start, incoming: incoming, fulfilled: fulfilled)
            XCTAssertFalse(history.isLate(uuid: uuid, now: self.start.addingTimeInterval(75)))
        }
    }

    func testRememberedEndExpiresAndDuplicateDoesNotExtendIt() {
        var history = EndedIncomingHandoffs()
        let uuid = UUID()
        history.record(uuid: uuid, now: self.start, incoming: true, fulfilled: true)
        history.record(uuid: uuid, now: self.start.addingTimeInterval(70), incoming: true, fulfilled: true)
        XCTAssertTrue(history.isLate(uuid: uuid, now: self.start.addingTimeInterval(75)))
        XCTAssertFalse(history.isLate(uuid: uuid, now: self.start.addingTimeInterval(EndedIncomingHandoffs.lifetime + 1)))
    }

    func testHistoryRetainsOnlyItsMostRecentBoundedWindow() {
        var history = EndedIncomingHandoffs()
        let ids = (0 ... EndedIncomingHandoffs.limit).map { _ in UUID() }
        for uuid in ids {
            history.record(uuid: uuid, now: self.start, incoming: true, fulfilled: true)
        }
        let later = self.start.addingTimeInterval(75)
        XCTAssertFalse(history.isLate(uuid: ids[0], now: later))
        XCTAssertTrue(history.isLate(uuid: ids[1], now: later))
    }
}
