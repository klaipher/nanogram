import XCTest
@testable import ChatListV2Model

/// A page's update that changes nothing (same window, equal rows, equal extras) is dropped before the main thread
/// (`ChatListV2RepeatFilter`); anything else goes through, and the first update always does.
final class ChatListV2RepeatFilterTests: XCTestCase {
    private struct Extras: Equatable {
        var hasLater: Bool
        var isEmpty: Bool
    }

    private func makeFilter() -> ChatListV2RepeatFilter<String, Int, Extras> {
        return ChatListV2RepeatFilter(rowsEqual: { $0 == $1 })
    }

    private let extras = Extras(hasLater: false, isEmpty: false)

    func testTheFirstUpdateGoesThrough() {
        let filter = self.makeFilter()
        XCTAssertFalse(filter.isRepeat(request: "top", rows: [1, 2, 3], extras: self.extras))
    }

    func testAnEqualUpdateIsDropped() {
        let filter = self.makeFilter()
        XCTAssertFalse(filter.isRepeat(request: "top", rows: [1, 2, 3], extras: self.extras))
        XCTAssertTrue(filter.isRepeat(request: "top", rows: [1, 2, 3], extras: self.extras))
        XCTAssertTrue(filter.isRepeat(request: "top", rows: [1, 2, 3], extras: self.extras))
    }

    func testAChangedRowGoesThrough() {
        let filter = self.makeFilter()
        let _ = filter.isRepeat(request: "top", rows: [1, 2, 3], extras: self.extras)
        XCTAssertFalse(filter.isRepeat(request: "top", rows: [1, 9, 3], extras: self.extras))
        // And is the one compared against from now on.
        XCTAssertTrue(filter.isRepeat(request: "top", rows: [1, 9, 3], extras: self.extras))
        XCTAssertFalse(filter.isRepeat(request: "top", rows: [1, 2, 3], extras: self.extras))
    }

    func testARowAddedOrRemovedGoesThrough() {
        let filter = self.makeFilter()
        let _ = filter.isRepeat(request: "top", rows: [1, 2, 3], extras: self.extras)
        XCTAssertFalse(filter.isRepeat(request: "top", rows: [1, 2, 3, 4], extras: self.extras))
        XCTAssertFalse(filter.isRepeat(request: "top", rows: [1, 2], extras: self.extras))
    }

    func testAnotherRequestGoesThroughWithEqualRows() {
        // A new window's first view must arrive: it ends the request's wait and runs what waited for it (a scroll to the
        // top, a keyboard step's chat), even when a short list reads the same rows for it.
        let filter = self.makeFilter()
        let _ = filter.isRepeat(request: "top", rows: [1, 2, 3], extras: self.extras)
        XCTAssertFalse(filter.isRepeat(request: "around 2", rows: [1, 2, 3], extras: self.extras))
        XCTAssertTrue(filter.isRepeat(request: "around 2", rows: [1, 2, 3], extras: self.extras))
    }

    func testChangedExtrasGoThrough() {
        let filter = self.makeFilter()
        let _ = filter.isRepeat(request: "top", rows: [1, 2, 3], extras: self.extras)
        XCTAssertFalse(filter.isRepeat(request: "top", rows: [1, 2, 3], extras: Extras(hasLater: true, isEmpty: false)))
        XCTAssertFalse(filter.isRepeat(request: "top", rows: [1, 2, 3], extras: Extras(hasLater: true, isEmpty: true)))
    }

    func testTheRowComparisonIsTheCallersOwn() {
        // Rows are compared with the closure given (CoreList's `isEqual(to:)` for the page), not by identity.
        let filter = ChatListV2RepeatFilter<Int, (id: Int, text: String), Bool>(rowsEqual: { $0.id == $1.id && $0.text == $1.text })
        let _ = filter.isRepeat(request: 0, rows: [(1, "a")], extras: false)
        XCTAssertTrue(filter.isRepeat(request: 0, rows: [(1, "a")], extras: false))
        XCTAssertFalse(filter.isRepeat(request: 0, rows: [(1, "b")], extras: false))
    }
}
