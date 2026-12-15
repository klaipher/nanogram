import Foundation
import XCTest
@testable import Postbox

/// A message stored again exactly as it is stored (a history fill over messages already there) is no change: no
/// Remove/Insert for the views, no new stable version. Anything that differs is stored as before.
final class MessageHistoryTableIdenticalReStoreTests: XCTestCase {
    private final class NoteAttribute: MessageAttribute {
        static let register: Void = {
            declareEncodable(NoteAttribute.self, f: { NoteAttribute(decoder: $0) })
        }()

        let note: String

        init(note: String) {
            self.note = note
        }

        init(decoder: PostboxDecoder) {
            self.note = decoder.decodeStringForKey("n", orElse: "")
        }

        func encode(_ encoder: PostboxEncoder) {
            encoder.encodeString(self.note, forKey: "n")
        }
    }

    private final class CrossChatReplyAttribute: MessageAttribute {
        static let register: Void = {
            declareEncodable(CrossChatReplyAttribute.self, f: { CrossChatReplyAttribute(decoder: $0) })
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

    private var fixture: MessageHistoryTableFixture!
    private let peer: Int64 = 300

    override func setUp() {
        super.setUp()
        let _ = NoteAttribute.register
        let _ = CrossChatReplyAttribute.register
        self.fixture = MessageHistoryTableFixture(name: "MessageHistoryTableIdenticalReStoreTests")
    }

    override func tearDown() {
        self.fixture.close()
        self.fixture = nil
        super.tearDown()
    }

    private var id: MessageId {
        return MessageHistoryTableFixture.messageId(peer: self.peer, id: 5)
    }

    private func make(text: String = "hello", timestamp: Int32 = 1000, flags: StoreMessageFlags = [.Incoming], tags: MessageTags = [], authorId: PeerId? = nil, forward: StoreMessageForwardInfo? = nil, attributes: [MessageAttribute] = [NoteAttribute(note: "a")], media: [Media] = [FixtureMedia(id: MediaId(namespace: 0, id: 9), label: "photo")]) -> StoreMessage {
        return StoreMessage(id: .Id(self.id), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: timestamp, flags: flags, tags: tags, globalTags: [], localTags: [], forwardInfo: forward, authorId: authorId, text: text, attributes: attributes, media: media)
    }

    private func stableVersion() -> UInt32? {
        return self.fixture.transaction { table, _ -> UInt32? in
            guard let index = table.messageHistoryIndexTable.getIndex(self.id) else {
                return nil
            }
            return table.getMessage(index)?.stableVersion
        }
    }

    private func isEmpty(_ operations: MessageHistoryTableFixture.Operations) -> Bool {
        return (operations.operationsByPeerId[MessageHistoryTableFixture.peerId(self.peer)] ?? []).isEmpty
    }

    func testIdenticalReStoreEmitsNothingAndKeepsTheStableVersion() {
        self.fixture.addMessages([self.make()])
        let before = self.stableVersion()
        XCTAssertNotNil(before)

        let operations = self.fixture.addMessages([self.make()])

        XCTAssertTrue(self.isEmpty(operations), "an identical store must emit no operation")
        XCTAssertEqual(self.stableVersion(), before)
    }

    func testIdenticalReStoreWithForwardInfoAndAuthorEmitsNothing() {
        let forward = StoreMessageForwardInfo(authorId: MessageHistoryTableFixture.peerId(7), sourceId: nil, sourceMessageId: nil, date: 5, authorSignature: "sig", psaType: nil, flags: [])
        self.fixture.addMessages([self.make(authorId: MessageHistoryTableFixture.peerId(8), forward: forward)])
        let operations = self.fixture.addMessages([self.make(authorId: MessageHistoryTableFixture.peerId(8), forward: forward)])
        XCTAssertTrue(self.isEmpty(operations))
    }

    private func assertChangeIsStored(_ changed: StoreMessage, file: StaticString = #file, line: UInt = #line) {
        self.fixture.addMessages([self.make()])
        let before = self.stableVersion()
        let operations = self.fixture.addMessages([changed])
        XCTAssertFalse(self.isEmpty(operations), "a changed message must still be stored with operations", file: file, line: line)
        XCTAssertEqual(self.stableVersion(), (before ?? 0) + 1, "a changed message gets a new stable version", file: file, line: line)
    }

    func testAChangedTextIsStored() {
        self.assertChangeIsStored(self.make(text: "edited"))
    }

    func testChangedFlagsAreStored() {
        self.assertChangeIsStored(self.make(flags: []))
    }

    func testChangedTagsAreStored() {
        self.assertChangeIsStored(self.make(tags: MessageTags(rawValue: 1 << 3)))
    }

    func testAChangedAttributeIsStored() {
        self.assertChangeIsStored(self.make(attributes: [NoteAttribute(note: "b")]))
    }

    func testChangedMediaIsStored() {
        self.assertChangeIsStored(self.make(media: [FixtureMedia(id: MediaId(namespace: 0, id: 9), label: "other")]))
    }

    func testAChangedAuthorIsStored() {
        self.assertChangeIsStored(self.make(authorId: MessageHistoryTableFixture.peerId(3)))
    }

    func testAChangedForwardInfoIsStored() {
        self.assertChangeIsStored(self.make(forward: StoreMessageForwardInfo(authorId: nil, sourceId: nil, sourceMessageId: nil, date: 1, authorSignature: nil, psaType: nil, flags: [])))
    }

    /// A reply to a message in another chat is stored again to have its views render the target (a fill stores the
    /// target first): never a no-op.
    func testAReplyToAnotherChatIsStillStoredAgain() {
        let reply: [MessageAttribute] = [CrossChatReplyAttribute(targetId: MessageHistoryTableFixture.messageId(peer: self.peer + 1, id: 1))]
        self.fixture.addMessages([self.make(attributes: reply)])
        let operations = self.fixture.addMessages([self.make(attributes: reply)])
        XCTAssertFalse(self.isEmpty(operations))
    }

    /// An identical store still goes through the hole bookkeeping of the caller; here, the message stays and a moved
    /// timestamp is still a real change.
    func testAChangedTimestampIsStillMoved() {
        self.fixture.addMessages([self.make()])
        let operations = self.fixture.addMessages([self.make(timestamp: 2000)])
        XCTAssertFalse(self.isEmpty(operations))
    }
}
