import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// A read mark (or any other change of a chat's history that leaves its top message where it was) used to write the
/// chat's chat list row and its chat list index row again, unchanged. They are written only when what they hold
/// changes; a chat with no index row yet still gets one, as before (`chatListGetAllPeerIds` lists the chats that have one).
final class ChatListUnchangedRowWriteTests: XCTestCase {
    private var fixture: PostboxFixture?
    private let namespace = PostboxFixture.messageNamespace

    override func setUp() {
        super.setUp()
        self.fixture = PostboxFixture(name: "ChatListUnchangedRowWriteTests")
    }

    override func tearDown() {
        self.fixture?.close()
        self.fixture = nil
        super.tearDown()
    }

    private func peerId(_ i: Int64) -> PeerId {
        return MessageHistoryTableFixture.peerId(6000 + i)
    }

    private func message(peerId: PeerId, id: Int32, timestamp: Int32) -> StoreMessage {
        return MessageHistoryTableFixture.storeMessage(id: MessageId(peerId: peerId, namespace: self.namespace, id: id), timestamp: timestamp, text: "\(id)", flags: [.Incoming])
    }

    private var written: (chatList: Int, index: Int) {
        return (ChatListRowWriteCounters.chatListRows, ChatListRowWriteCounters.indexRows)
    }

    /// A chat in the main list with three messages and three of them unread.
    private func seedChat(_ peerId: PeerId) {
        guard let fixture = self.fixture else {
            XCTFail("Missing test fixture")
            return
        }
        fixture.transaction { transaction in
            transaction.updatePeersInternal([FixturePeer(id: peerId, title: "Chat")], update: { _, updated in updated })
            transaction.updatePeerChatListInclusion(peerId, inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
            let _ = transaction.addMessages((1 ... 3).map { self.message(peerId: peerId, id: $0, timestamp: 1000 + $0) }, location: .Random)
            transaction.resetIncomingReadStates([peerId: [self.namespace: .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 3, count: 3, markedUnread: false)]])
        }
    }

    func testAReadMarkThatLeavesTheChatInPlaceWritesNoChatListRow() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let peerId = self.peerId(1)
        self.seedChat(peerId)
        let before = self.written

        fixture.transaction { transaction in
            transaction.applyIncomingReadMaxId(MessageId(peerId: peerId, namespace: self.namespace, id: 2))
        }
        fixture.transaction { transaction in
            transaction.applyMarkUnread(peerId: peerId, namespace: self.namespace, value: true, interactive: false)
        }
        fixture.transaction { transaction in
            transaction.resetIncomingReadStates([peerId: [self.namespace: .idBased(maxIncomingReadId: 3, maxOutgoingReadId: 0, maxKnownId: 3, count: 0, markedUnread: false)]])
        }
        XCTAssertEqual(self.written.chatList, before.chatList, "the chat list row is unchanged")
        XCTAssertEqual(self.written.index, before.index, "the chat list index row is unchanged")

        let state = fixture.transaction { transaction in
            return transaction.getCombinedPeerReadState(peerId)
        }
        XCTAssertEqual(state??.count, 0, "the read marks themselves were stored")
    }

    func testANewMessageWritesBothRows() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let peerId = self.peerId(2)
        self.seedChat(peerId)
        let before = self.written

        fixture.transaction { transaction in
            let _ = transaction.addMessages([self.message(peerId: peerId, id: 4, timestamp: 2000)], location: .Random)
        }
        XCTAssertEqual(self.written.chatList, before.chatList + 1)
        XCTAssertEqual(self.written.index, before.index + 1)
        let index = fixture.transaction { transaction in
            return transaction.getPeerChatListIndex(peerId)
        }
        XCTAssertEqual(index??.1.messageIndex.id.id, 4)
    }

    /// The chat's place comes from a draft's newer timestamp, so a new timestamp of its top message keeps the place
    /// but changes the message the row points to: that row is written.
    func testATopMessageMovedUnderADraftIsWrittenThoughTheChatStaysInPlace() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let peerId = self.peerId(3)
        self.seedChat(peerId)
        fixture.transaction { transaction in
            transaction.setPeerChatInterfaceState(peerId, state: StoredPeerChatInterfaceState(overrideChatTimestamp: 5000, historyScrollMessageIndex: nil, associatedMessageIds: [], data: Data([1])))
        }
        let placeBefore = fixture.transaction { transaction in
            return transaction.getPeerChatListIndex(peerId)
        }
        let before = self.written

        fixture.transaction { transaction in
            transaction.updateMessage(MessageId(peerId: peerId, namespace: self.namespace, id: 3), update: { current in
                return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: 1500, flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags, localTags: current.localTags, forwardInfo: nil, authorId: nil, text: current.text, attributes: [], media: []))
            })
        }
        let placeAfter = fixture.transaction { transaction in
            return transaction.getPeerChatListIndex(peerId)
        }
        XCTAssertEqual(placeAfter??.1, placeBefore??.1, "the draft keeps the chat's place")
        XCTAssertEqual(self.written.chatList, before.chatList + 1, "the row now points at the moved message")

        // A list read from the table alone (caches dropped) shows the moved message.
        fixture.postbox.clearCaches()
        let view = self.firstValue(fixture.postbox.tailChatListView(groupId: .root, count: 10, summaryComponents: ChatListEntrySummaryComponents()))
        var timestamps: [Int32] = []
        for entry in view?.entries ?? [] {
            if case let .MessageEntry(data) = entry, data.index.messageIndex.id.peerId == peerId {
                timestamps = data.messages.map(\.timestamp)
            }
        }
        XCTAssertEqual(timestamps, [1500])
    }

    /// A chat that had no index row (never in the list) gets one on its first change, as before; the next unchanged
    /// change writes nothing.
    func testAChatWithoutAnIndexRowStillGetsOne() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let peerId = self.peerId(4)
        fixture.transaction { transaction in
            transaction.updatePeersInternal([FixturePeer(id: peerId, title: "Not in the list")], update: { _, updated in updated })
        }
        let listedBefore = fixture.transaction { transaction in
            return transaction.chatListGetAllPeerIds()
        }
        XCTAssertFalse(listedBefore?.contains(peerId) ?? true)

        let before = self.written
        fixture.transaction { transaction in
            transaction.resetIncomingReadStates([peerId: [self.namespace: .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 2, count: 2, markedUnread: false)]])
        }
        XCTAssertEqual(self.written.index, before.index + 1)
        let listed = fixture.transaction { transaction in
            return transaction.chatListGetAllPeerIds()
        }
        XCTAssertTrue(listed?.contains(peerId) ?? false)

        fixture.transaction { transaction in
            transaction.resetIncomingReadStates([peerId: [self.namespace: .idBased(maxIncomingReadId: 2, maxOutgoingReadId: 0, maxKnownId: 2, count: 0, markedUnread: false)]])
        }
        XCTAssertEqual(self.written.index, before.index + 1, "the row it has is unchanged")
    }

    private func firstValue(_ signal: Signal<(ChatListView, ViewUpdateType), NoError>) -> ChatListView? {
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var result: ChatListView?
        let disposable = signal.start(next: { value in
            lock.lock()
            if result == nil {
                result = value.0
                semaphore.signal()
            }
            lock.unlock()
        })
        if semaphore.wait(timeout: .now() + 10.0) == .timedOut {
            XCTFail("no view")
        }
        disposable.dispose()
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}
