import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// Nanogram: `SeedConfiguration.messagesReferencedFromOtherChats`, what a transaction made a message or a draft of one
/// chat name in another (TelegramCore's News feed cleanup keeps those posts, owner decision 2026-12-02, B2). Every store
/// path reaches it: an added message, a rewritten one, a chat's and a thread's interface state.
final class MessagesReferencedFromOtherChatsTests: XCTestCase {
    /// A `MessageAttribute` whose only content is the id it references (a reply).
    private final class OtherChatReplyAttribute: MessageAttribute {
        static let register: Void = {
            declareEncodable(OtherChatReplyAttribute.self, f: { OtherChatReplyAttribute(decoder: $0) })
        }()

        let targetId: MessageId

        init(targetId: MessageId) {
            self.targetId = targetId
        }

        init(decoder: PostboxDecoder) {
            self.targetId = MessageId(peerId: PeerId(decoder.decodeInt64ForKey("p", orElse: 0)), namespace: decoder.decodeInt32ForKey("n", orElse: 0), id: decoder.decodeInt32ForKey("i", orElse: 0))
        }

        func encode(_ encoder: PostboxEncoder) {
            encoder.encodeInt64(self.targetId.peerId.toInt64(), forKey: "p")
            encoder.encodeInt32(self.targetId.namespace, forKey: "n")
            encoder.encodeInt32(self.targetId.id, forKey: "i")
        }

        var associatedMessageIds: [MessageId] {
            return [self.targetId]
        }
    }

    /// What the hook was handed, one entry per call, and whether a write it made inside the transaction was kept.
    private final class Calls {
        private let lock = NSLock()
        private var values: [Set<MessageId>] = []

        func append(_ ids: Set<MessageId>) {
            self.lock.lock()
            self.values.append(ids)
            self.lock.unlock()
        }

        func take() -> [Set<MessageId>] {
            self.lock.lock()
            defer {
                self.lock.unlock()
            }
            let result = self.values
            self.values.removeAll()
            return result
        }
    }

    private static let hookWriteKey = ValueBoxKey("hook")

    private let chat: Int64 = 700
    private let otherChat: Int64 = 701
    private var calls: Calls?
    private var fixture: PostboxFixture?

    override func setUp() {
        super.setUp()
        let _ = OtherChatReplyAttribute.register
        let calls = Calls()
        self.calls = calls
        let seed = MessageHistoryTableFixture.makeSeedConfiguration(messagesReferencedFromOtherChats: { transaction, ids in
            calls.append(ids)
            // A write the hook makes commits with the transaction that named the messages.
            transaction.putItemCacheEntry(id: ItemCacheEntryId(collectionId: 1, key: MessagesReferencedFromOtherChatsTests.hookWriteKey), entry: CodableEntry(data: Data([UInt8(clamping: ids.count)])))
        })
        self.fixture = PostboxFixture(name: "MessagesReferencedFromOtherChatsTests", seedConfiguration: seed)
    }

    override func tearDown() {
        self.fixture?.close()
        self.fixture = nil
        self.calls = nil
        super.tearDown()
    }

    private func id(_ id: Int32, peer: Int64) -> MessageId {
        return MessageHistoryTableFixture.messageId(peer: peer, id: id)
    }

    private func message(_ id: MessageId, replyTo target: MessageId? = nil) -> StoreMessage {
        let attributes: [MessageAttribute] = target.flatMap { [OtherChatReplyAttribute(targetId: $0)] } ?? []
        return StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: 1000 + id.id, flags: [], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: nil, text: "m\(id.id)", attributes: attributes, media: [])
    }

    /// An added message that replies to a message of another chat names it, once per transaction; a reply within its own
    /// chat names nothing, and a transaction that names nothing does not call the hook.
    func testAnAddedReplyToAnotherChatIsNamed() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let calls = try XCTUnwrap(self.calls)
        let target = self.id(1, peer: self.otherChat)
        let local = self.id(1, peer: self.chat)
        fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([self.message(local), self.message(self.id(2, peer: self.chat), replyTo: local)], location: .Random)
        }
        XCTAssertEqual(calls.take(), [])

        fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([self.message(self.id(3, peer: self.chat), replyTo: target)], location: .Random)
            let _ = transaction.addMessages([self.message(self.id(4, peer: self.chat), replyTo: target), self.message(self.id(5, peer: self.chat), replyTo: local)], location: .Random)
        }
        XCTAssertEqual(calls.take(), [[target]])
        let written = fixture.transaction { transaction -> Data? in
            return transaction.retrieveItemCacheEntry(id: ItemCacheEntryId(collectionId: 1, key: MessagesReferencedFromOtherChatsTests.hookWriteKey))?.data
        }
        XCTAssertEqual(written ?? nil, Data([1]), "the hook's write did not commit with the transaction")
    }

    /// A message rewritten into a reply to another chat (an edit, a sent message taking its cloud id) names it.
    func testARewrittenMessageNamesItsNewReplyTarget() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let calls = try XCTUnwrap(self.calls)
        let target = self.id(1, peer: self.otherChat)
        let message = self.id(6, peer: self.chat)
        fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([self.message(message)], location: .Random)
        }
        XCTAssertEqual(calls.take(), [])
        fixture.transaction { transaction -> Void in
            transaction.updateMessage(message, update: { _ in
                return .update(self.message(message, replyTo: target))
            })
        }
        XCTAssertEqual(calls.take(), [[target]])
    }

    /// A chat's or a thread's draft that replies to a message of another chat names it; one replying within its chat
    /// names nothing.
    func testADraftReplyingToAnotherChatIsNamed() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let calls = try XCTUnwrap(self.calls)
        let chatId = MessageHistoryTableFixture.peerId(self.chat)
        let target = self.id(1, peer: self.otherChat)
        let threadTarget = self.id(2, peer: self.otherChat)
        func state(_ ids: [MessageId]) -> StoredPeerChatInterfaceState {
            return StoredPeerChatInterfaceState(overrideChatTimestamp: nil, historyScrollMessageIndex: nil, associatedMessageIds: ids, data: nil)
        }
        fixture.transaction { transaction -> Void in
            transaction.setPeerChatInterfaceState(chatId, state: state([self.id(1, peer: self.chat)]))
        }
        XCTAssertEqual(calls.take(), [])
        fixture.transaction { transaction -> Void in
            transaction.setPeerChatInterfaceState(chatId, state: state([target]))
            transaction.setPeerChatThreadInterfaceState(chatId, threadId: 9, state: state([threadTarget]))
        }
        XCTAssertEqual(calls.take(), [[target, threadTarget]])
    }
}
