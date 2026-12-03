import XCTest
@testable import ChatListV2Model

/// The header follows only Edit/Done and the selection (`ChatListV2HeaderPageState`): typing and the rest of the page's
/// state re-rendered the whole screen at each change.
final class ChatListV2HeaderPageStateTests: XCTestCase {
    private typealias State = ChatListV2HeaderPageState<Int, Int64>

    func testTheSameEditingAndSelectionAreNoChange() {
        let lhs = State(editing: false, selectedChats: [], selectedThreads: [])
        let rhs = State(editing: false, selectedChats: [], selectedThreads: [])
        XCTAssertEqual(lhs, rhs)
    }

    func testEditingIsAChange() {
        XCTAssertNotEqual(State(editing: false, selectedChats: [], selectedThreads: []), State(editing: true, selectedChats: [], selectedThreads: []))
    }

    func testAnotherSelectionOfTheSameCountIsAChange() {
        // The title shows the count, the toolbar the chats: a swap of one chat for another still updates the header.
        XCTAssertNotEqual(State(editing: true, selectedChats: [1, 2], selectedThreads: []), State(editing: true, selectedChats: [1, 3], selectedThreads: []))
    }

    func testSelectedTopicsAreAChange() {
        XCTAssertNotEqual(State(editing: true, selectedChats: [], selectedThreads: [7]), State(editing: true, selectedChats: [], selectedThreads: []))
    }
}

/// The stories tooltip's notice is read at most once at a time and never again once it says the tip was shown
/// (`ChatListV2TipCheck`): every read used to open a live notice view that nothing closed.
final class ChatListV2TipCheckTests: XCTestCase {
    func testTheFirstCheckReads() {
        var check = ChatListV2TipCheck()
        XCTAssertTrue(check.needsCheck)
        XCTAssertTrue(check.begin())
    }

    func testNoSecondReadWhileOneIsOnItsWay() {
        var check = ChatListV2TipCheck()
        XCTAssertTrue(check.begin())
        XCTAssertFalse(check.begin())
        XCTAssertFalse(check.begin())
    }

    func testANoticeSayingShownSettlesIt() {
        var check = ChatListV2TipCheck()
        XCTAssertTrue(check.begin())
        check.finish(alreadyShown: true)
        XCTAssertFalse(check.needsCheck)
        XCTAssertFalse(check.begin())
    }

    func testANoticeSayingNotShownAllowsALaterCheck() {
        // The strip can be expanded or have no anchor yet: a later update may show the tip.
        var check = ChatListV2TipCheck()
        XCTAssertTrue(check.begin())
        check.finish(alreadyShown: false)
        XCTAssertTrue(check.needsCheck)
        XCTAssertTrue(check.begin())
    }

    func testShowingTheTipSettlesIt() {
        var check = ChatListV2TipCheck()
        XCTAssertTrue(check.begin())
        check.didShow()
        XCTAssertFalse(check.needsCheck)
        XCTAssertFalse(check.begin())
    }
}
