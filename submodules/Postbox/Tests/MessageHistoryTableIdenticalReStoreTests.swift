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

    /// A media that names what it is associated with.
    private final class GuardMedia: Media {
        static let register: Void = {
            declareEncodable(GuardMedia.self, f: { GuardMedia(decoder: $0) })
        }()

        let id: MediaId?
        let peerIds: [PeerId]
        let storyIds: [StoryId]
        let mediaIds: [MediaId]

        init(id: MediaId, peerIds: [PeerId] = [], storyIds: [StoryId] = [], mediaIds: [MediaId] = []) {
            self.id = id
            self.peerIds = peerIds
            self.storyIds = storyIds
            self.mediaIds = mediaIds
        }

        init(decoder: PostboxDecoder) {
            self.id = MediaId(namespace: decoder.decodeInt32ForKey("n", orElse: 0), id: decoder.decodeInt64ForKey("i", orElse: 0))
            self.peerIds = decoder.decodeInt64ArrayForKey("p").map(PeerId.init)
            self.storyIds = zip(decoder.decodeInt64ArrayForKey("sp"), decoder.decodeInt32ArrayForKey("si")).map { StoryId(peerId: PeerId($0), id: $1) }
            self.mediaIds = zip(decoder.decodeInt32ArrayForKey("mn"), decoder.decodeInt64ArrayForKey("mi")).map { MediaId(namespace: $0, id: $1) }
        }

        func encode(_ encoder: PostboxEncoder) {
            encoder.encodeInt32(self.id!.namespace, forKey: "n")
            encoder.encodeInt64(self.id!.id, forKey: "i")
            encoder.encodeInt64Array(self.peerIds.map { $0.toInt64() }, forKey: "p")
            encoder.encodeInt64Array(self.storyIds.map { $0.peerId.toInt64() }, forKey: "sp")
            encoder.encodeInt32Array(self.storyIds.map { $0.id }, forKey: "si")
            encoder.encodeInt32Array(self.mediaIds.map { $0.namespace }, forKey: "mn")
            encoder.encodeInt64Array(self.mediaIds.map { $0.id }, forKey: "mi")
        }

        var indexableText: String? { return nil }
        func isLikelyToBeUpdated() -> Bool { return false }
        func preventsAutomaticMessageSendingFailure() -> Bool { return false }
        func isEqual(to other: Media) -> Bool {
            guard let other = other as? GuardMedia else { return false }
            return other.id == self.id && other.peerIds == self.peerIds && other.storyIds == self.storyIds && other.mediaIds == self.mediaIds
        }
        func isSemanticallyEqual(to other: Media) -> Bool { return self.isEqual(to: other) }
    }

    /// An attribute that names a peer it renders.
    private final class PeerRefAttribute: MessageAttribute {
        static let register: Void = {
            declareEncodable(PeerRefAttribute.self, f: { PeerRefAttribute(decoder: $0) })
        }()

        let peerId: PeerId

        init(peerId: PeerId) {
            self.peerId = peerId
        }

        init(decoder: PostboxDecoder) {
            self.peerId = PeerId(decoder.decodeInt64ForKey("p", orElse: 0))
        }

        func encode(_ encoder: PostboxEncoder) {
            encoder.encodeInt64(self.peerId.toInt64(), forKey: "p")
        }

        var associatedPeerIds: [PeerId] {
            return [self.peerId]
        }
    }

    private var fixture: MessageHistoryTableFixture!
    private let peer: Int64 = 300

    override func setUp() {
        super.setUp()
        let _ = NoteAttribute.register
        let _ = CrossChatReplyAttribute.register
        let _ = GuardMedia.register
        let _ = PeerRefAttribute.register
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

    private func make(id: Int32 = 5, text: String = "hello", timestamp: Int32 = 1000, flags: StoreMessageFlags = [.Incoming], tags: MessageTags = [], authorId: PeerId? = nil, forward: StoreMessageForwardInfo? = nil, attributes: [MessageAttribute] = [NoteAttribute(note: "a")], media: [Media] = [FixtureMedia(id: MediaId(namespace: 0, id: 9), label: "photo")], globalTags: GlobalMessageTags = []) -> StoreMessage {
        return StoreMessage(id: .Id(MessageHistoryTableFixture.messageId(peer: self.peer, id: id)), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: timestamp, flags: flags, tags: tags, globalTags: globalTags, localTags: [], forwardInfo: forward, authorId: authorId, text: text, attributes: attributes, media: media)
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

    /// A new timestamp is a new message index: the index table removes the old index and inserts the message again, so
    /// the store never reaches the identical-store check and is a real change.
    func testAChangedTimestampIsStillMoved() {
        self.fixture.addMessages([self.make()])
        let operations = self.fixture.addMessages([self.make(timestamp: 2000)])
        XCTAssertFalse(self.isEmpty(operations))
    }

    // MARK: - Peers that changed since the message was rendered

    private func peerId(_ id: Int64) -> PeerId {
        return MessageHistoryTableFixture.peerId(id)
    }

    /// An unrelated peer that changed in the same transaction changes nothing for this message.
    func testAnUnrelatedUpdatedPeerStillSkips() {
        let forward = StoreMessageForwardInfo(authorId: self.peerId(7), sourceId: nil, sourceMessageId: nil, date: 5, authorSignature: nil, psaType: nil, flags: [])
        self.fixture.addMessages([self.make(authorId: self.peerId(8), forward: forward)])
        let operations = self.fixture.addMessages([self.make(authorId: self.peerId(8), forward: forward)], updatedPeerIds: [self.peerId(99)])
        XCTAssertTrue(self.isEmpty(operations))
    }

    private func assertAnUpdatedPeerStoresAgain(_ message: StoreMessage, peer: Int64, file: StaticString = #file, line: UInt = #line) {
        self.fixture.addMessages([message])
        let before = self.stableVersion()
        let operations = self.fixture.addMessages([message], updatedPeerIds: [self.peerId(peer)])
        XCTAssertFalse(self.isEmpty(operations), "a store with a peer it renders updated must render the message again", file: file, line: line)
        XCTAssertEqual(self.stableVersion(), (before ?? 0) + 1, file: file, line: line)
    }

    func testAnUpdatedAuthorStoresAgain() {
        self.assertAnUpdatedPeerStoresAgain(self.make(authorId: self.peerId(8)), peer: 8)
    }

    func testAnUpdatedForwardAuthorStoresAgain() {
        let forward = StoreMessageForwardInfo(authorId: self.peerId(7), sourceId: nil, sourceMessageId: nil, date: 5, authorSignature: nil, psaType: nil, flags: [])
        self.assertAnUpdatedPeerStoresAgain(self.make(forward: forward), peer: 7)
    }

    func testAnUpdatedForwardSourceStoresAgain() {
        let forward = StoreMessageForwardInfo(authorId: nil, sourceId: self.peerId(6), sourceMessageId: nil, date: 5, authorSignature: nil, psaType: nil, flags: [])
        self.assertAnUpdatedPeerStoresAgain(self.make(forward: forward), peer: 6)
    }

    func testAnUpdatedAttributePeerStoresAgain() {
        self.assertAnUpdatedPeerStoresAgain(self.make(attributes: [PeerRefAttribute(peerId: self.peerId(11))]), peer: 11)
    }

    func testAnUpdatedMediaPeerStoresAgain() {
        self.assertAnUpdatedPeerStoresAgain(self.make(media: [GuardMedia(id: MediaId(namespace: 0, id: 20), peerIds: [self.peerId(12)])]), peer: 12)
    }

    // MARK: - Media that is associated with more media or stories

    func testMediaWithAnAssociatedMediaIsStillStoredAgain() {
        let message = self.make(media: [GuardMedia(id: MediaId(namespace: 0, id: 21), mediaIds: [MediaId(namespace: 0, id: 22)])])
        self.fixture.addMessages([message])
        XCTAssertFalse(self.isEmpty(self.fixture.addMessages([message])))
    }

    func testMediaWithAStoryIsStillStoredAgain() {
        let message = self.make(media: [GuardMedia(id: MediaId(namespace: 0, id: 23), storyIds: [StoryId(peerId: self.peerId(5), id: 1)])])
        self.fixture.addMessages([message])
        XCTAssertFalse(self.isEmpty(self.fixture.addMessages([message])))
    }

    func testMediaWithoutAssociationsSkips() {
        let message = self.make(media: [GuardMedia(id: MediaId(namespace: 0, id: 24), peerIds: [self.peerId(5)])])
        self.fixture.addMessages([message])
        XCTAssertTrue(self.isEmpty(self.fixture.addMessages([message])))
    }

    // MARK: - Shared media and global tags

    /// A media two messages hold is one `Direct` row, compared with `isEqual(to:)`.
    func testSharedMediaIdenticalSkipsAndDifferentIsStored() {
        let shared = { (label: String) in FixtureMedia(id: MediaId(namespace: 0, id: 555), label: label) }
        self.fixture.addMessages([self.make(id: 5, media: [shared("sticker")]), self.make(id: 6, timestamp: 1001, media: [shared("sticker")])])
        XCTAssertEqual(self.fixture.referenceCount(MediaId(namespace: 0, id: 555)), 2)

        let identical = self.fixture.addMessages([self.make(id: 5, media: [shared("sticker")])])
        XCTAssertTrue(self.isEmpty(identical))
        XCTAssertEqual(self.fixture.referenceCount(MediaId(namespace: 0, id: 555)), 2, "a skipped store leaves the row's count alone")

        let changed = self.fixture.addMessages([self.make(id: 5, media: [shared("other")])])
        XCTAssertFalse(self.isEmpty(changed))
        XCTAssertEqual(self.fixture.referenceCount(MediaId(namespace: 0, id: 555)), 2)
    }

    func testGlobalTagsIdenticalSkipsAndChangedIsStored() {
        let calls = GlobalMessageTags(rawValue: 1 << 0)
        let missed = GlobalMessageTags(rawValue: 1 << 1)
        self.fixture.fillGlobalTagHole(calls)
        self.fixture.fillGlobalTagHole(missed)
        self.fixture.addMessages([self.make(globalTags: calls)])

        let identical = self.fixture.addMessages([self.make(globalTags: calls)])
        XCTAssertTrue(self.isEmpty(identical))
        XCTAssertTrue(identical.globalTagsOperations.isEmpty, "no global tag remove and insert for an identical store")

        let changed = self.fixture.addMessages([self.make(globalTags: [calls, missed])])
        XCTAssertFalse(self.isEmpty(changed))
        XCTAssertFalse(changed.globalTagsOperations.isEmpty)
    }

    // MARK: - Strings compared by their bytes

    /// "e" + combining acute and the precomposed "e acute" are equal as Swift strings, not as stored bytes.
    func testTextThatDiffersOnlyInNormalizationIsStored() {
        self.fixture.addMessages([self.make(text: "caf\u{65}\u{301}")])
        let operations = self.fixture.addMessages([self.make(text: "caf\u{E9}")])
        XCTAssertFalse(self.isEmpty(operations))
    }

    func testForwardSignatureThatDiffersOnlyInNormalizationIsStored() {
        let decomposed = StoreMessageForwardInfo(authorId: nil, sourceId: nil, sourceMessageId: nil, date: 5, authorSignature: "caf\u{65}\u{301}", psaType: nil, flags: [])
        let precomposed = StoreMessageForwardInfo(authorId: nil, sourceId: nil, sourceMessageId: nil, date: 5, authorSignature: "caf\u{E9}", psaType: nil, flags: [])
        self.fixture.addMessages([self.make(forward: decomposed)])
        XCTAssertFalse(self.isEmpty(self.fixture.addMessages([self.make(forward: precomposed)])))
    }
}
