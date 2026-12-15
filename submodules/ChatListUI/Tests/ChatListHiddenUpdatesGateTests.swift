import Foundation
import XCTest
import SwiftSignalKit
@testable import ChatListUI

/// r1215 CPU-2: a covered chat list keeps only the newest live update and applies it when shown; a visible list gets
/// every update at once, and the first value is never held back.
final class ChatListHiddenUpdatesGateTests: XCTestCase {
    private func run(_ body: (_ push: @escaping (Int) -> Void, _ setHidden: @escaping (Bool) -> Void, _ complete: @escaping () -> Void, _ received: () -> [Int]) -> Void) {
        let values = Atomic<[Int]>(value: [])
        var valueSubscriber: Subscriber<Int, NoError>?
        let hidden = ValuePromise<Bool>(false, ignoreRepeated: true)
        let signal = Signal<Int, NoError> { subscriber in
            valueSubscriber = subscriber
            return EmptyDisposable
        }
        let disposable = chatListDeferringWhileHidden(signal, isHidden: hidden.get()).start(next: { value in
            _ = values.modify { $0 + [value] }
        })
        body({ valueSubscriber?.putNext($0) }, { hidden.set($0) }, { valueSubscriber?.putCompletion() }, { values.with { $0 } })
        disposable.dispose()
    }

    func testVisibleListGetsEveryUpdate() {
        self.run { push, _, _, received in
            push(1); push(2); push(3)
            XCTAssertEqual(received(), [1, 2, 3])
        }
    }

    func testHiddenListKeepsOnlyTheNewestAndAppliesItWhenShown() {
        self.run { push, setHidden, _, received in
            push(1)
            setHidden(true)
            push(2); push(3); push(4)
            XCTAssertEqual(received(), [1])
            setHidden(false)
            XCTAssertEqual(received(), [1, 4])
            setHidden(true)
            setHidden(false)
            XCTAssertEqual(received(), [1, 4], "nothing new arrived, nothing is replayed")
            push(5)
            XCTAssertEqual(received(), [1, 4, 5])
        }
    }

    func testFirstValueIsNeverHeldBack() {
        self.run { push, setHidden, _, received in
            setHidden(true)
            push(1)
            XCTAssertEqual(received(), [1])
            push(2)
            XCTAssertEqual(received(), [1])
        }
    }

    func testCompletionFlushesTheHeldValue() {
        self.run { push, setHidden, complete, received in
            push(1)
            setHidden(true)
            push(2)
            complete()
            XCTAssertEqual(received(), [1, 2])
        }
    }
}
