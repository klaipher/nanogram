import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// What the views and the unread counters see of a message stored again exactly as stored
/// (`MessageHistoryTableIdenticalReStoreTests` covers the table): the history view renders nothing again, unless a
/// peer the message renders changed in the same transaction (a forward author, which the view's own peer update never
/// replaces); the unread counters still learn the message.
final class MessageHistoryViewIdenticalReStoreTests: XCTestCase {
    private var fixture: PostboxFixture!
    private let chat = FixturePeer(id: MessageHistoryTableFixture.peerId(700), title: "chat")
    private let forwardAuthor = FixturePeer(id: MessageHistoryTableFixture.peerId(701), title: "before")

    override func setUp() {
        super.setUp()
        self.fixture = PostboxFixture(name: "MessageHistoryViewIdenticalReStoreTests")
        self.fixture.transaction { transaction in
            transaction.updatePeersInternal([self.chat, self.forwardAuthor], update: { _, updated in updated })
            transaction.removeHole(peerId: self.chat.id, threadId: nil, namespace: PostboxFixture.messageNamespace, space: .everywhere, range: 1 ... (Int32.max - 1))
        }
    }

    override func tearDown() {
        self.fixture.close()
        self.fixture = nil
        super.tearDown()
    }

    private func forwarded(id: Int32 = 1) -> StoreMessage {
        let forward = StoreMessageForwardInfo(authorId: self.forwardAuthor.id, sourceId: nil, sourceMessageId: nil, date: 5, authorSignature: nil, psaType: nil, flags: [])
        return StoreMessage(id: .Id(MessageHistoryTableFixture.messageId(peer: 700, id: id)), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: 10 + id, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: forward, authorId: nil, text: "m\(id)", attributes: [], media: [])
    }

    private func forwardAuthorTitle(in view: MessageHistoryView) -> String? {
        return (view.entries.first(where: { $0.message.id.id == 1 })?.message.forwardInfo?.author as? FixturePeer)?.title
    }

    func testAnIdenticalStoreEmitsNothingToAHistoryView() {
        let history = self.fixture.observeHistory(peerId: self.chat.id, additionalData: [])
        let _ = history.waitForValues(count: 1)
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([self.forwarded()], location: .Random)
        }
        let afterFirst = history.waitForValues(count: 2)
        XCTAssertEqual(self.forwardAuthorTitle(in: afterFirst.last!), "before")

        // The identical store, then a different message as the marker: the view emits once, for the marker only.
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([self.forwarded()], location: .Random)
        }
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([self.forwarded(id: 2)], location: .Random)
        }
        let values = history.waitForValues(count: 3)
        XCTAssertEqual(values.count, 3, "the identical store emitted nothing; the marker emitted once")
        XCTAssertEqual(values.last?.entries.count, 2)
    }

    func testAStoreAfterTheForwardAuthorChangedRendersTheNewAuthor() {
        let history = self.fixture.observeHistory(peerId: self.chat.id, additionalData: [])
        let _ = history.waitForValues(count: 1)
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([self.forwarded()], location: .Random)
        }
        let _ = history.waitForValues(count: 2)

        self.fixture.transaction { transaction in
            transaction.updatePeersInternal([FixturePeer(id: self.forwardAuthor.id, title: "after")], update: { _, updated in updated })
            let _ = transaction.addMessages([self.forwarded()], location: .Random)
        }
        let values = history.waitForValues(count: 3)
        XCTAssertEqual(self.forwardAuthorTitle(in: values.last!), "after", "the view does not replace a forward author itself: the store must render it again")
    }

    /// The peer is updated after the store in the same transaction (a fill stores its page, then its peers): the message
    /// was skipped as identical when it was stored, so the commit renders it again.
    func testAPeerUpdatedAfterTheIdenticalStoreRendersTheNewAuthor() {
        let history = self.fixture.observeHistory(peerId: self.chat.id, additionalData: [])
        let _ = history.waitForValues(count: 1)
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([self.forwarded()], location: .Random)
        }
        let _ = history.waitForValues(count: 2)

        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([self.forwarded()], location: .Random)
            transaction.updatePeersInternal([FixturePeer(id: self.forwardAuthor.id, title: "after")], update: { _, updated in updated })
        }
        let values = history.waitForValues(count: 3)
        XCTAssertEqual(self.forwardAuthorTitle(in: values.last!), "after", "the peer was updated after the store: the commit must render the message again")
        XCTAssertEqual(values.last?.entries.count, 1)
    }

    /// A peer the message does not name, updated after the store, renders nothing again.
    func testAnUnrelatedPeerUpdatedAfterTheIdenticalStoreEmitsNothingForTheMessage() {
        let other = FixturePeer(id: MessageHistoryTableFixture.peerId(702), title: "other")
        self.fixture.transaction { transaction in
            transaction.updatePeersInternal([other], update: { _, updated in updated })
            let _ = transaction.addMessages([self.forwarded()], location: .Random)
        }
        let history = self.fixture.observeHistory(peerId: self.chat.id, additionalData: [])
        let _ = history.waitForValues(count: 1)
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([self.forwarded()], location: .Random)
            transaction.updatePeersInternal([FixturePeer(id: other.id, title: "other2")], update: { _, updated in updated })
        }
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([self.forwarded(id: 2)], location: .Random)
        }
        let values = history.waitForValues(count: 2)
        XCTAssertEqual(values.count, 2, "the identical store of a message that names no updated peer emitted nothing; the marker emitted once")
        XCTAssertEqual(values.last?.entries.count, 2)
        XCTAssertEqual(self.forwardAuthorTitle(in: values.last!), "before")
    }

    /// A loading view (a hole around the anchor): an identical store and the hole's removal in one transaction. The
    /// store adds no operations, the hole removal does, and the view must leave loading (NR-4: no empty operations entry
    /// may keep the view out of the transaction's other operations).
    func testAnIdenticalStoreWithRemoveHoleInOneTransactionLeavesLoading() {
        let holey = FixturePeer(id: MessageHistoryTableFixture.peerId(703), title: "holey")
        let message = StoreMessage(id: .Id(MessageHistoryTableFixture.messageId(peer: 703, id: 1)), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: 11, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: nil, text: "m1", attributes: [], media: [])
        self.fixture.transaction { transaction in
            transaction.updatePeersInternal([holey], update: { _, updated in updated })
            let _ = transaction.addMessages([message], location: .Random)
        }
        let history = self.fixture.observeHistory(peerId: holey.id, additionalData: [])
        let first = history.waitForValues(count: 1)
        XCTAssertEqual(first.last?.isLoading, true, "the peer's whole history is a hole")

        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([message], location: .Random)
            transaction.removeHole(peerId: holey.id, threadId: nil, namespace: PostboxFixture.messageNamespace, space: .everywhere, range: 1 ... (Int32.max - 1))
        }
        let values = history.waitForValues(count: 2)
        XCTAssertEqual(values.last?.isLoading, false)
        XCTAssertEqual(values.last?.entries.count, 1)
    }

    /// The unread counters still learn a member they did not know when the message is stored again identically.
    func testTheCountersStillLearnAnIdenticallyStoredMessage() {
        let peerId = self.chat.id
        let key = MessageCounterKey(peerId: peerId, threadId: nil, kind: .mention)
        let member = StoreMessage(id: .Id(MessageHistoryTableFixture.messageId(peer: 700, id: 120)), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: 120, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: nil, text: "", attributes: [], media: [FixtureMedia(id: MediaId(namespace: 7, id: 1), label: "counter:mention")])
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([member], location: .Random)
            transaction.resetMessageCounter(key, holeUpperBound: 200, count: 2, confirmed: true, answerMessageIds: [])
        }
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([member], location: .Random)
        }
        let stats = self.fixture.transaction { transaction in
            return transaction.getMessageCounterStats(key)
        }
        // The message lies in the reset's hole (the key forgot it at the reset), so the second store teaches it: a known
        // member now, the count as the server gave it, and not confirmed (the server's count may or may not hold it).
        XCTAssertEqual(stats ?? nil, MessageCounterStats(count: 2, knownMembers: 1, lowest: 120, confirmed: false))
    }

    /// A transaction whose stores were all identical is an empty transaction: nothing for the views, no commit.
    func testAnIdenticalStoreLeavesAnEmptyTransaction() {
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([self.forwarded()], location: .Random)
        }
        let before = self.fixture.writeTransactionCount()
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([self.forwarded()], location: .Random)
        }
        XCTAssertEqual(self.fixture.writeTransactionCount(), before)
    }
}
