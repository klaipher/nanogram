import XCTest
import AccountContext

// Owner decision 2026-12-02: a chat's translation and fact-check requests go out once per message at a time, and after
// an attempt that did not help the next waits 5 s, doubling to 5 min. They were sent again on every visible-range
// change at least a second apart, also while the first was still on its way and after every failure. An attempt that
// helped leaves no wait (review 2026-12-03).
final class PerKeyRequestBackoffTests: XCTestCase {
    private typealias Backoff = PerKeyRequestBackoff<Int>

    func testAKeyInFlightIsNotRequestedAgain() {
        var backoff = Backoff(initialDelay: 5.0, maximumDelay: 300.0)
        XCTAssertEqual(backoff.begin([1, 2], now: 0.0), [1, 2])
        XCTAssertEqual(backoff.begin([1, 2, 3], now: 1.0), [3], "a message in flight was requested again")
        XCTAssertEqual(backoff.begin([1], now: 1000.0), [], "a message in flight was requested again, however late")
        XCTAssertTrue(backoff.isInFlight(1))
    }

    func testAKeyIsTakenOncePerCall() {
        var backoff = Backoff(initialDelay: 5.0, maximumDelay: 300.0)
        XCTAssertEqual(backoff.begin([1, 1, 2, 1], now: 0.0), [1, 2])
    }

    func testNoImmediateRetryAfterAnAttempt() {
        var backoff = Backoff(initialDelay: 5.0, maximumDelay: 300.0)
        let _ = backoff.begin([1], now: 0.0)
        backoff.finish([1], now: 2.0)
        XCTAssertFalse(backoff.isInFlight(1))
        XCTAssertEqual(backoff.begin([1], now: 2.0), [], "retried at once")
        XCTAssertEqual(backoff.begin([1], now: 6.9), [])
        XCTAssertEqual(backoff.begin([1], now: 7.0), [1])
    }

    func testTheWaitDoublesUpToTheMaximum() {
        var backoff = Backoff(initialDelay: 5.0, maximumDelay: 300.0)
        var now = 0.0
        var waits: [Double] = []
        for _ in 0 ..< 9 {
            XCTAssertEqual(backoff.begin([1], now: now), [1])
            backoff.finish([1], now: now)
            guard let retryTime = backoff.retryTime(for: 1) else {
                XCTFail("no wait after an attempt")
                return
            }
            XCTAssertEqual(backoff.begin([1], now: retryTime - 0.5), [], "retried before its wait ended")
            waits.append(retryTime - now)
            now = retryTime
        }
        XCTAssertEqual(waits, [5, 10, 20, 40, 80, 160, 300, 300, 300])
    }

    // Review 2026-12-03: an answer that helped counted like one that did not, so a message asked again later (its
    // translation dropped by an edit, the language switched away and back) waited 5 s, then 10, ... up to 5 min.
    func testAnAttemptThatHelpedLeavesNoWait() {
        var backoff = Backoff(initialDelay: 5.0, maximumDelay: 300.0)
        var now = 0.0
        for _ in 0 ..< 6 {
            XCTAssertEqual(backoff.begin([1], now: now), [1], "a key whose earlier answers helped had to wait")
            backoff.finish([1], helped: [1], now: now + 1.0)
            XCTAssertFalse(backoff.isInFlight(1))
            XCTAssertNil(backoff.retryTime(for: 1), "an answer that helped left a wait")
            now += 2.0
        }
        // After answers that helped, one that did not waits the first delay, not a doubled one.
        XCTAssertEqual(backoff.begin([1], now: now), [1])
        backoff.finish([1], now: now)
        XCTAssertEqual(backoff.retryTime(for: 1), now + 5.0)
    }

    func testAnAttemptThatHelpedClearsEarlierFailures() {
        var backoff = Backoff(initialDelay: 5.0, maximumDelay: 300.0)
        var now = 0.0
        for _ in 0 ..< 3 {
            XCTAssertEqual(backoff.begin([1], now: now), [1])
            backoff.finish([1], now: now)
            guard let retryTime = backoff.retryTime(for: 1) else {
                XCTFail("no wait after an attempt that did not help")
                return
            }
            now = retryTime
        }
        XCTAssertEqual(backoff.begin([1], now: now), [1])
        backoff.finish([1], helped: [1], now: now)
        XCTAssertEqual(backoff.begin([1], now: now), [1], "the failures before an answer that helped still held the key back")
        backoff.finish([1], now: now)
        XCTAssertEqual(backoff.retryTime(for: 1), now + 5.0, "the count went on from the failures before the answer that helped")
    }

    func testOnlyTheKeysThatHelpedAreForgotten() {
        var backoff = Backoff(initialDelay: 5.0, maximumDelay: 300.0)
        XCTAssertEqual(backoff.begin([1, 2], now: 0.0), [1, 2])
        backoff.finish([1, 2], helped: [1], now: 0.0)
        XCTAssertEqual(backoff.begin([1, 2], now: 0.0), [1])
        XCTAssertEqual(backoff.retryTime(for: 2), 5.0)
    }

    func testAHelpedKeyThatWasNotInFlightChangesNothing() {
        var backoff = Backoff(initialDelay: 5.0, maximumDelay: 300.0)
        let _ = backoff.begin([1], now: 0.0)
        backoff.finish([1], now: 0.0)
        backoff.finish([1], helped: [1], now: 0.0)
        XCTAssertEqual(backoff.begin([1], now: 1.0), [], "a stray finish cleared the wait of a key it had not begun")
    }

    func testOtherKeysAreIndependent() {
        var backoff = Backoff(initialDelay: 5.0, maximumDelay: 300.0)
        let _ = backoff.begin([1], now: 0.0)
        backoff.finish([1], now: 0.0)
        XCTAssertEqual(backoff.begin([1, 2], now: 1.0), [2])
    }

    func testFinishingAKeyNotInFlightChangesNothing() {
        var backoff = Backoff(initialDelay: 5.0, maximumDelay: 300.0)
        backoff.finish([1], now: 0.0)
        XCTAssertEqual(backoff.begin([1], now: 0.0), [1])
    }

    func testTheClockGoingBackAllowsTheRequest() {
        var backoff = Backoff(initialDelay: 5.0, maximumDelay: 300.0)
        let _ = backoff.begin([1], now: 100.0)
        backoff.finish([1], now: 100.0)
        XCTAssertEqual(backoff.begin([1], now: 50.0), [1])
    }

    func testOldRecordsArePruned() {
        var backoff = Backoff(initialDelay: 5.0, maximumDelay: 300.0)
        for key in 0 ..< 600 {
            let _ = backoff.begin([key], now: 0.0)
            backoff.finish([key], now: 0.0)
        }
        XCTAssertLessThanOrEqual(backoff.recordCount, 600)
        let _ = backoff.begin([10_000], now: 10_000.0)
        backoff.finish([10_000], now: 10_000.0)
        XCTAssertEqual(backoff.recordCount, 1, "records long past their wait were kept")
    }
}
