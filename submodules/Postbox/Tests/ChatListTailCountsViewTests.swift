import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// `PostboxViewKey.chatListTailCounts`: what a tail chat list view would show, counted without rendering it. The screens
/// that only asked whether the main list is short kept a whole tail view, which renders and emits on every change of a
/// chat in it. The equivalence with a view made from scratch is in `ChatListFromScratchEquivalenceTests`.
final class ChatListTailCountsViewTests: XCTestCase {
    // Set in setUp, cleared in tearDown (one test class instance per test).
    // swiftlint:disable:next implicitly_unwrapped_optional
    private var fixture: PostboxFixture!
    private let namespace = PostboxFixture.messageNamespace

    override func setUp() {
        super.setUp()
        let _ = FixtureNotificationSettings.register
        self.fixture = PostboxFixture(name: "ChatListTailCountsViewTests")
    }

    override func tearDown() {
        self.fixture?.close()
        self.fixture = nil
        super.tearDown()
    }

    private func peerId(_ i: Int) -> PeerId {
        return MessageHistoryTableFixture.peerId(Int64(8000 + i))
    }

    private func addChats(_ range: Range<Int>, in process: Postbox? = nil) {
        self.fixture.transaction(in: process ?? self.fixture.postbox) { transaction in
            transaction.updatePeersInternal(range.map { FixturePeer(id: self.peerId($0), title: "c\($0)") }, update: { _, updated in updated })
            for i in range {
                transaction.updatePeerChatListInclusion(self.peerId(i), inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
                let _ = transaction.addMessages([MessageHistoryTableFixture.storeMessage(id: MessageId(peerId: self.peerId(i), namespace: self.namespace, id: 1), timestamp: Int32(clamping: 1000 + 10 * i), flags: [.Incoming])], location: .Random)
            }
        }
    }

    func testChangesOfChatsInTheListUpdateTheViewButNotTheCounts() {
        self.addChats(0 ..< 12)
        let tail = self.fixture.observe(self.fixture.postbox.tailChatListView(groupId: .root, count: 10, summaryComponents: ChatListEntrySummaryComponents()) |> map { $0.0 })
        let counts = self.fixture.observe(.chatListTailCounts(groupId: .root, count: 10), as: ChatListTailCountsView.self)
        tail.waitForValues(count: 1)
        counts.waitForValues(count: 1)
        XCTAssertEqual(counts.values.last?.entries, 9, "ten rows: the lowest is the view's earlier index")
        XCTAssertEqual(counts.values.last?.chats, 9)

        let top = self.peerId(11)
        self.fixture.transaction { transaction in
            transaction.resetIncomingReadStates([top: [self.namespace: .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 1, count: 1, markedUnread: false)]])
        }
        self.fixture.transaction { transaction in
            transaction.applyIncomingReadMaxId(MessageId(peerId: top, namespace: self.namespace, id: 1))
        }
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([MessageHistoryTableFixture.storeMessage(id: MessageId(peerId: self.peerId(5), namespace: self.namespace, id: 2), timestamp: 2000, flags: [.Incoming])], location: .Random)
        }
        self.fixture.transaction { transaction in
            transaction.updatePeersInternal([FixturePeer(id: top, title: "renamed")], update: { _, updated in updated })
            transaction.updateCurrentPeerNotificationSettings([top: FixtureNotificationSettings(isMuted: true)])
        }
        self.fixture.transaction { _ in }
        XCTAssertGreaterThanOrEqual(tail.values.count, 5, "the tail view renders and emits on each change")
        XCTAssertEqual(counts.values.count, 1, "no number changed")

        // The list shrinks below the window: every row is an entry.
        self.fixture.transaction { transaction in
            for i in 0 ..< 5 {
                transaction.updatePeerChatListInclusion(self.peerId(i), inclusion: .notIncluded)
            }
        }
        let values = counts.waitForValues(count: 2)
        XCTAssertEqual(values.last?.entries, 7)
        XCTAssertEqual(values.last?.chats, 7)
    }

    func testAHoleStopsTheCountAsItStopsTheView() {
        self.addChats(0 ..< 6)
        let counts = self.fixture.observe(.chatListTailCounts(groupId: .root, count: 10), as: ChatListTailCountsView.self)
        XCTAssertEqual(counts.waitForValues(count: 1).last?.chats, 6)

        // A hole below the three newest chats: the view shows the hole and those three.
        let hole = ChatListHole(index: MessageIndex(id: MessageId(peerId: self.peerId(0), namespace: 0, id: 1), timestamp: 1025))
        self.fixture.transaction { transaction in
            transaction.addChatListHole(groupId: .root, hole: hole)
        }
        let values = counts.waitForValues(count: 2)
        XCTAssertEqual(values.last?.entries, 4)
        XCTAssertEqual(values.last?.chats, 3)

        self.fixture.transaction { transaction in
            transaction.replaceChatListHole(groupId: .root, index: hole.index, hole: nil)
        }
        XCTAssertEqual(counts.waitForValues(count: 3).last?.chats, 6)
    }

    /// Another process (the share extension, sending to a contact the account has no chat with) adds a root chat. The
    /// app notices the write at the start of its next transaction and refreshes its chat list views; the tail views the
    /// counts replaced were among them, so the counts must follow too (they live in a combined view, which that refresh
    /// left alone, so they kept the old count until a later transaction of the app changed the main list).
    func testTheCountsFollowAChatAnotherProcessAdds() {
        self.addChats(0 ..< 4)
        let tail = self.fixture.observe(self.fixture.postbox.tailChatListView(groupId: .root, count: 10, summaryComponents: ChatListEntrySummaryComponents()) |> map { $0.0.entries.count })
        let counts = self.fixture.observe(.chatListTailCounts(groupId: .root, count: 10), as: ChatListTailCountsView.self)
        XCTAssertEqual(tail.waitForValues(count: 1).last, 4)
        XCTAssertEqual(counts.waitForValues(count: 1).last?.chats, 4)

        guard let shareExtension = self.fixture.openAnotherProcess() else {
            XCTFail("no value box")
            return
        }
        self.addChats(4 ..< 5, in: shareExtension)
        // The app's next transaction, which changes nothing itself.
        self.fixture.transaction { _ in }
        XCTAssertEqual(tail.waitForValues(count: 2).last, 5, "the tail view is refreshed")
        XCTAssertEqual(counts.values.last?.chats, 5, "the counts show what the tail view shows")
        XCTAssertEqual(counts.values.last?.entries, 5)
    }

    /// A hole another process removes stops being named for the hole managers once the app notices the write, as a chat
    /// list view's is.
    func testTheNamedHoleFollowsAnotherProcess() {
        self.addChats(0 ..< 6)
        let hole = ChatListHole(index: MessageIndex(id: MessageId(peerId: self.peerId(0), namespace: 0, id: 1), timestamp: 1025))
        self.fixture.transaction { transaction in
            transaction.addChatListHole(groupId: .root, hole: hole)
        }
        let holes = self.fixture.observe(self.fixture.postbox.chatListHolesView() |> map { $0.entries })
        XCTAssertEqual(holes.waitForValues(count: 1).last, [])
        let counts = self.fixture.observe(.chatListTailCounts(groupId: .root, count: 10), as: ChatListTailCountsView.self)
        XCTAssertEqual(counts.waitForValues(count: 1).last?.chats, 3)
        XCTAssertEqual(holes.waitForValues(count: 2).last, [ChatListHolesEntry(groupId: .root, hole: hole)])

        guard let otherProcess = self.fixture.openAnotherProcess() else {
            XCTFail("no value box")
            return
        }
        self.fixture.transaction(in: otherProcess) { transaction in
            transaction.replaceChatListHole(groupId: .root, index: hole.index, hole: nil)
        }
        self.fixture.transaction { _ in }
        XCTAssertEqual(counts.waitForValues(count: 2).last?.chats, 6)
        XCTAssertEqual(holes.waitForValues(count: 3).last, [])
    }

    /// The contacts and downloads checks' tail views named their window's hole for the hole managers to fill; the
    /// counts view does too, while it is open.
    func testTheWindowsHoleIsNamedWhileTheCountsAreOpen() {
        self.addChats(0 ..< 6)
        let hole = ChatListHole(index: MessageIndex(id: MessageId(peerId: self.peerId(0), namespace: 0, id: 1), timestamp: 1025))
        self.fixture.transaction { transaction in
            transaction.addChatListHole(groupId: .root, hole: hole)
        }
        let holes = self.fixture.observe(self.fixture.postbox.chatListHolesView() |> map { $0.entries })
        XCTAssertEqual(holes.waitForValues(count: 1).last, [])

        let disposable = self.fixture.postbox.combinedView(keys: [.chatListTailCounts(groupId: .root, count: 10)]).start()
        XCTAssertEqual(holes.waitForValues(count: 2).last, [ChatListHolesEntry(groupId: .root, hole: hole)])
        disposable.dispose()
        XCTAssertEqual(holes.waitForValues(count: 3).last, [])
    }
}
