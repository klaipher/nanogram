import XCTest
import AccountContext

// Owner decision 2026-12-02: a chat's translation and fact-check requests go out once per message at a time, and after
// an attempt that did not help the next waits 5 s, doubling to 5 min. They were sent again on every visible-range
// change at least a second apart, also while the first was still on its way and after every failure.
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
