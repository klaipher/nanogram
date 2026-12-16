import XCTest
import SwiftSignalKit
@testable import TelegramCore

final class InFlightReadSharerTests: XCTestCase {
    private struct TestError: Equatable, Error {
        let text: String
    }

    /// A request that stays open until the test answers it.
    private final class FakeRequest {
        private(set) var started = 0
        private(set) var disposed = 0
        private var subscribers: [Subscriber<Int, TestError>] = []

        var signal: Signal<Int, TestError> {
            return Signal { subscriber in
                self.started += 1
                self.subscribers.append(subscriber)
                return ActionDisposable {
                    self.disposed += 1
                }
            }
        }

        func answer(_ value: Int) {
            for subscriber in self.subscribers {
                subscriber.putNext(value)
                subscriber.putCompletion()
            }
            self.subscribers.removeAll()
        }

        func fail(_ error: TestError) {
            for subscriber in self.subscribers {
                subscriber.putError(error)
            }
            self.subscribers.removeAll()
        }
    }

    private final class Collector {
        var values: [Int] = []
        var errors: [TestError] = []
        var completed = 0
    }

    private func subscribe(_ sharer: InFlightReadSharer<String, Int, TestError>, _ request: FakeRequest, _ collector: Collector) -> Disposable {
        return sharer.signal(key: "k", fetch: request.signal).start(next: { collector.values.append($0) }, error: { collector.errors.append($0) }, completed: { collector.completed += 1 })
    }

    func testConcurrentSubscribersSendOneRequestAndBothGetTheValue() {
        let sharer = InFlightReadSharer<String, Int, TestError>()
        let request = FakeRequest()
        let a = Collector(), b = Collector()
        let da = self.subscribe(sharer, request, a)
        let db = self.subscribe(sharer, request, b)
        XCTAssertEqual(request.started, 1)
        request.answer(7)
        XCTAssertEqual(a.values, [7])
        XCTAssertEqual(b.values, [7])
        XCTAssertEqual(a.completed, 1)
        XCTAssertEqual(b.completed, 1)
        da.dispose()
        db.dispose()
    }

    func testSubscriberAfterCompletionSendsANewRequest() {
        let sharer = InFlightReadSharer<String, Int, TestError>()
        let request = FakeRequest()
        let a = Collector(), b = Collector()
        let da = self.subscribe(sharer, request, a)
        request.answer(1)
        let db = self.subscribe(sharer, request, b)
        XCTAssertEqual(request.started, 2, "the answer must not be remembered")
        request.answer(2)
        XCTAssertEqual(a.values, [1])
        XCTAssertEqual(b.values, [2])
        da.dispose()
        db.dispose()
    }

    func testDisposingOneSubscriberDoesNotCancelTheOthers() {
        let sharer = InFlightReadSharer<String, Int, TestError>()
        let request = FakeRequest()
        let a = Collector(), b = Collector()
        let da = self.subscribe(sharer, request, a)
        let db = self.subscribe(sharer, request, b)
        da.dispose()
        XCTAssertEqual(request.disposed, 0)
        request.answer(3)
        XCTAssertEqual(a.values, [])
        XCTAssertEqual(b.values, [3])
        db.dispose()
    }

    func testRequestIsCancelledWhenEverySubscriberDisposed() {
        let sharer = InFlightReadSharer<String, Int, TestError>()
        let request = FakeRequest()
        let da = self.subscribe(sharer, request, Collector())
        let db = self.subscribe(sharer, request, Collector())
        da.dispose()
        db.dispose()
        XCTAssertEqual(request.disposed, 1)
    }

    func testErrorReachesBothSubscribers() {
        let sharer = InFlightReadSharer<String, Int, TestError>()
        let request = FakeRequest()
        let a = Collector(), b = Collector()
        let da = self.subscribe(sharer, request, a)
        let db = self.subscribe(sharer, request, b)
        request.fail(TestError(text: "FLOOD_WAIT_10"))
        XCTAssertEqual(request.started, 1)
        XCTAssertEqual(a.errors, [TestError(text: "FLOOD_WAIT_10")])
        XCTAssertEqual(b.errors, [TestError(text: "FLOOD_WAIT_10")])
        XCTAssertEqual(a.values, [])
        // an error is not remembered either
        let c = Collector()
        let dc = self.subscribe(sharer, request, c)
        XCTAssertEqual(request.started, 2)
        da.dispose(); db.dispose(); dc.dispose()
    }

    func testDifferentKeysAreNotShared() {
        let sharer = InFlightReadSharer<String, Int, TestError>()
        let request = FakeRequest()
        let d1 = sharer.signal(key: "one", fetch: request.signal).start()
        let d2 = sharer.signal(key: "two", fetch: request.signal).start()
        XCTAssertEqual(request.started, 2)
        d1.dispose(); d2.dispose()
    }
}
