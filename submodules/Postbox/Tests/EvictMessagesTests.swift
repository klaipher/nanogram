import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// Nanogram: a local cache eviction (`Transaction.evictMessages`) and what the open views hold
/// (`Transaction.openViewReferences`), the two Postbox answers the stored feed post cleanup relies on (TelegramCore's
/// `FeedStoredPostsCleanup.swift`, owner decision 2026-12-02, B2).
final class EvictMessagesTests: XCTestCase {
    private let peer: Int64 = 910
    private let otherPeer: Int64 = 911
    private var fixture: PostboxFixture?

    override func setUp() {
        super.setUp()
        self.fixture = PostboxFixture(name: "EvictMessagesTests")
    }

    override func tearDown() {
        self.fixture?.close()
        self.fixture = nil
        super.tearDown()
    }

    private func id(_ id: Int32, peer: Int64? = nil) -> MessageId {
        return MessageHistoryTableFixture.messageId(peer: peer ?? self.peer, id: id)
    }

    private func store(_ ids: [MessageId], groupingKey: Int64? = nil) {
        guard let fixture = self.fixture else {
            XCTFail("Missing test fixture")
            return
        }
        let messages = ids.map { id -> StoreMessage in
            return StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: groupingKey, threadId: nil, timestamp: 1000 + id.id, flags: [], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: nil, text: "m\(id.id)", attributes: [], media: [])
        }
        fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(messages, location: .Random)
        }
    }

    /// An evicted message is gone, but a fetch may store it again: it is not recorded as deleted, unlike a deletion.
    func testAnEvictedMessageIsGoneButNotRecordedAsDeleted() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.store([self.id(1), self.id(2)])
        fixture.transaction { transaction -> Void in
            transaction.evictMessages([self.id(1)])
            transaction.deleteMessages([self.id(2)], forEachMedia: nil)
        }
        let result = fixture.transaction { transaction -> (Bool, Bool, Bool, Bool) in
            return (
                transaction.getMessage(self.id(1)) == nil,
                transaction.wasMessageDeletedRecently(self.id(1)),
                transaction.getMessage(self.id(2)) == nil,
                transaction.wasMessageDeletedRecently(self.id(2))
            )
        }
        XCTAssertEqual(result?.0, true, "the evicted message is still stored")
        XCTAssertEqual(result?.1, false, "an eviction was recorded as a deletion")
        XCTAssertEqual(result?.2, true)
        XCTAssertEqual(result?.3, true, "a deletion is recorded")
    }

    /// An eviction leaves an earlier deletion's record alone.
    func testAnEvictionKeepsAnEarlierDeletionsRecord() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.store([self.id(3)])
        fixture.transaction { transaction -> Void in
            transaction.deleteMessages([self.id(3)], forEachMedia: nil)
        }
        self.store([self.id(3)])
        fixture.transaction { transaction -> Void in
            transaction.evictMessages([self.id(3)])
        }
        let recorded = fixture.transaction { transaction -> Bool in
            return transaction.wasMessageDeletedRecently(self.id(3))
        }
        XCTAssertEqual(recorded, true)
    }

    private func references() -> PostboxOpenViewReferences? {
        guard let fixture = self.fixture else {
            XCTFail("Missing test fixture")
            return nil
        }
        return fixture.transaction { transaction -> PostboxOpenViewReferences in
            return transaction.openViewReferences()
        }
    }

    /// Views opened by message id hold their messages, a history view holds its chat, and a closed view holds nothing.
    func testOpenViewsHoldTheirMessagesAndChats() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.store([self.id(10), self.id(11), self.id(12)])
        self.store([self.id(20, peer: self.otherPeer), self.id(21, peer: self.otherPeer)], groupingKey: 5)
        XCTAssertEqual(self.references(), PostboxOpenViewReferences(peerIds: [], messageIds: []))

        let messages = fixture.observe(fixture.postbox.combinedView(keys: [.messages([self.id(10)])]))
        let single = fixture.observe(fixture.postbox.messageView(self.id(11)))
        let group = fixture.observe(fixture.postbox.combinedView(keys: [.messageGroup(id: self.id(20, peer: self.otherPeer))]))
        messages.waitForValues(count: 1)
        single.waitForValues(count: 1)
        group.waitForValues(count: 1)
        let history = fixture.observeHistory(peerId: MessageHistoryTableFixture.peerId(self.otherPeer), additionalData: [])
        history.waitForValues(count: 1)

        let open = self.references()
        XCTAssertEqual(open?.messageIds, [self.id(10), self.id(11), self.id(20, peer: self.otherPeer)])
        XCTAssertEqual(open?.peerIds, [MessageHistoryTableFixture.peerId(self.otherPeer)])

        let opened = DispatchSemaphore(value: 0)
        let closing = fixture.postbox.combinedView(keys: [.messages([self.id(12)])]).start(next: { _ in
            opened.signal()
        })
        XCTAssertEqual(opened.wait(timeout: .now() + 10.0), .success)
        let afterOpen = self.references()
        XCTAssertEqual(afterOpen?.messageIds.contains(self.id(12)), true)
        closing.dispose()
        let afterClose = self.references()
        XCTAssertEqual(afterClose?.messageIds.contains(self.id(12)), false)
    }

    /// A combined view's keys that read a chat hold it: a history view key (a chat's messages read through a combined
    /// view), a tag summary (a profile's media counts), a tag's info and a top message.
    func testCombinedViewChatKeysHoldTheirChats() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let history = MessageHistoryTableFixture.peerId(920)
        let summary = MessageHistoryTableFixture.peerId(921)
        let tagInfo = MessageHistoryTableFixture.peerId(922)
        let top = MessageHistoryTableFixture.peerId(923)
        let tag = MessageTags(rawValue: 1)
        let keys: [PostboxViewKey] = [
            .historyView(PostboxViewKey.HistoryView(peerId: history, threadId: nil, clipHoles: true, trackHoles: false, anchor: .upperBound, appendMessagesFromTheSameGroup: false, namespaces: .all, count: 10)),
            .historyTagSummaryView(tag: tag, peerId: summary, threadId: nil, namespace: MessageHistoryTableFixture.messageNamespace, customTag: nil),
            .historyTagInfo(peerId: tagInfo, tag: tag),
            .topChatMessage(peerIds: [top])
        ]
        let view = fixture.observe(fixture.postbox.combinedView(keys: keys))
        view.waitForValues(count: 1)
        XCTAssertEqual(self.references()?.peerIds, [history, summary, tagInfo, top])
    }
}
