import XCTest
import SwiftSignalKit
@testable import TelegramCore

/// A thread's history signal is combined with the thread's info view, which changes in the same transactions as the
/// history: each new message or read was emitted twice with the same history and rebuilt the chat twice. Only an
/// emission with a new history view is passed on.
final class ThreadHistoryEmissionTests: XCTestCase {
    private final class View {}

    func testTheSameViewAgainIsNotANewEmission() {
        let last = Atomic<View?>(value: nil)
        let first = View()
        XCTAssertTrue(isNewHistoryViewEmission(first, last: last))
        XCTAssertFalse(isNewHistoryViewEmission(first, last: last), "the thread info alone re-emitted the history")
        let second = View()
        XCTAssertTrue(isNewHistoryViewEmission(second, last: last))
        XCTAssertFalse(isNewHistoryViewEmission(second, last: last))
    }

    func testCombinedEmissionsPassOncePerHistoryView() {
        let history = ValuePipe<View>()
        let info = ValuePipe<Int>()
        let last = Atomic<View?>(value: nil)
        var emitted: [(View, Int)] = []
        let disposable = (combineLatest(history.signal(), info.signal())
        |> filter { view, _ in
            return isNewHistoryViewEmission(view, last: last)
        }).start(next: { view, value in
            emitted.append((view, value))
        })

        let first = View()
        history.putNext(first)
        info.putNext(1)
        XCTAssertEqual(emitted.count, 1, "the first history and info make one emission")

        // A new message: the history and the thread info both change.
        let second = View()
        history.putNext(second)
        info.putNext(2)
        XCTAssertEqual(emitted.count, 2)
        XCTAssertTrue(emitted[1].0 === second)

        // The info first, then the history.
        info.putNext(3)
        let third = View()
        history.putNext(third)
        XCTAssertEqual(emitted.count, 3)
        XCTAssertTrue(emitted[2].0 === third)
        XCTAssertEqual(emitted[2].1, 3)
        disposable.dispose()
    }
}
