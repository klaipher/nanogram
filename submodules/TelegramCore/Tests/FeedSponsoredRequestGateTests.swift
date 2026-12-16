import Foundation
import SwiftSignalKit
import XCTest
@testable import TelegramCore

/// The News feeds' ads requests of one account go out one at a time (`FeedSponsoredRequestGate`): the second feed's
/// request waited for the first's answer, so the server does not answer it with a flood wait.
final class FeedSponsoredRequestGateTests: XCTestCase {
    private final class Job {
        var started = 0
        let pipe = ValuePipe<Int>()

        var signal: Signal<Int, NoError> {
            return Signal { [unowned self] subscriber in
                self.started += 1
                let disposable = self.pipe.signal().start(next: { value in
                    subscriber.putNext(value)
                    subscriber.putCompletion()
                })
                return disposable
            }
        }
    }

    func testTheSecondRequestStartsWhenTheFirstCompletes() {
        let gate = FeedSponsoredRequestGate()
        let first = Job()
        let second = Job()
        var answers: [Int] = []
        let a = gate.serialized(first.signal).start(next: { answers.append($0) })
        let b = gate.serialized(second.signal).start(next: { answers.append($0) })
        XCTAssertEqual(first.started, 1)
        XCTAssertEqual(second.started, 0)
        first.pipe.putNext(1)
        XCTAssertEqual(second.started, 1)
        second.pipe.putNext(2)
        XCTAssertEqual(answers, [1, 2])
        a.dispose()
        b.dispose()
    }

    func testAWaitingRequestDisposedNeverStarts() {
        let gate = FeedSponsoredRequestGate()
        let first = Job()
        let second = Job()
        let third = Job()
        let a = gate.serialized(first.signal).start()
        let b = gate.serialized(second.signal).start()
        let c = gate.serialized(third.signal).start()
        b.dispose()
        first.pipe.putNext(1)
        XCTAssertEqual(second.started, 0)
        XCTAssertEqual(third.started, 1)
        a.dispose()
        c.dispose()
    }

    func testARunningRequestDisposedLetsTheNextStart() {
        let gate = FeedSponsoredRequestGate()
        let first = Job()
        let second = Job()
        let a = gate.serialized(first.signal).start()
        let b = gate.serialized(second.signal).start()
        XCTAssertEqual(second.started, 0)
        a.dispose()
        XCTAssertEqual(second.started, 1)
        b.dispose()
    }

    func testAnIdleGateStartsAtOnce() {
        let gate = FeedSponsoredRequestGate()
        let first = Job()
        let a = gate.serialized(first.signal).start()
        first.pipe.putNext(1)
        let second = Job()
        let b = gate.serialized(second.signal).start()
        XCTAssertEqual(second.started, 1)
        a.dispose()
        b.dispose()
    }
}
