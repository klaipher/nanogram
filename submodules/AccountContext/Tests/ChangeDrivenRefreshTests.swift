import XCTest
import SwiftSignalKit
import AccountContext

// The next unread channel / topic at the bottom of a chat was recomputed every second (a Postbox and an account-manager
// transaction) for as long as the chat existed. `changeDrivenRefresh` recomputes on a change, a slow heartbeat, and at
// most once per interval.
final class ChangeDrivenRefreshTests: XCTestCase {
    private final class Counter {
        var runs = 0
        var lastSeen: Int?
    }

    private func spin(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func start(changes: ValuePromise<Int>, counter: Counter, minimumInterval: Double, heartbeat: Double) -> Disposable {
        let current = Atomic<Int>(value: 0)
        let changeSignal = changes.get()
        |> map { value -> Void in
            let _ = current.swap(value)
            return Void()
        }
        return changeDrivenRefresh(changes: changeSignal, minimumInterval: minimumInterval, heartbeat: heartbeat, queue: Queue.mainQueue(), compute: { () -> Signal<Int, NoError> in
            return Signal { subscriber in
                counter.runs += 1
                subscriber.putNext(current.with { $0 })
                subscriber.putCompletion()
                return EmptyDisposable
            }
        }).start(next: { value in
            counter.lastSeen = value
        })
    }

    func testRunsOnceAtStartAndNotAgainWithoutAChange() {
        let changes = ValuePromise<Int>(0, ignoreRepeated: true)
        let counter = Counter()
        let disposable = self.start(changes: changes, counter: counter, minimumInterval: 0.1, heartbeat: 60.0)
        self.spin(0.6)
        XCTAssertEqual(counter.runs, 1, "the state was recomputed with nothing changed")
        changes.set(0)
        self.spin(0.3)
        XCTAssertEqual(counter.runs, 1, "a repeated value is not a change")
        disposable.dispose()
    }

    func testAChangeRunsAtOnceAfterAQuietInterval() {
        let changes = ValuePromise<Int>(0, ignoreRepeated: true)
        let counter = Counter()
        let disposable = self.start(changes: changes, counter: counter, minimumInterval: 0.2, heartbeat: 60.0)
        self.spin(0.4)
        changes.set(1)
        self.spin(0.05)
        XCTAssertEqual(counter.runs, 2)
        XCTAssertEqual(counter.lastSeen, 1)
        disposable.dispose()
    }

    func testABurstOfChangesCollapsesIntoOneRunWithTheLatestState() {
        let changes = ValuePromise<Int>(0, ignoreRepeated: true)
        let counter = Counter()
        let disposable = self.start(changes: changes, counter: counter, minimumInterval: 0.3, heartbeat: 60.0)
        // Inside the start's interval: every change waits for its end, and only the last one runs.
        for value in 1 ... 10 {
            changes.set(value)
        }
        self.spin(0.1)
        XCTAssertEqual(counter.runs, 1, "a change inside the interval ran at once")
        self.spin(0.6)
        XCTAssertEqual(counter.runs, 2, "the burst ran more than once")
        XCTAssertEqual(counter.lastSeen, 10)
        disposable.dispose()
    }

    func testTheHeartbeatRunsWithoutChanges() {
        let changes = ValuePromise<Int>(0, ignoreRepeated: true)
        let counter = Counter()
        let disposable = self.start(changes: changes, counter: counter, minimumInterval: 0.05, heartbeat: 0.3)
        self.spin(1.2)
        XCTAssertGreaterThanOrEqual(counter.runs, 3)
        XCTAssertLessThanOrEqual(counter.runs, 6)
        disposable.dispose()
    }

    func testNothingRunsAfterDispose() {
        let changes = ValuePromise<Int>(0, ignoreRepeated: true)
        let counter = Counter()
        let disposable = self.start(changes: changes, counter: counter, minimumInterval: 0.05, heartbeat: 0.2)
        self.spin(0.1)
        disposable.dispose()
        let runs = counter.runs
        changes.set(1)
        self.spin(0.5)
        XCTAssertEqual(counter.runs, runs)
    }
}
