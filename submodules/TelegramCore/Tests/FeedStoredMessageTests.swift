import XCTest
import Postbox
@testable import TelegramCore

/// `feedStoredMessageIsCurrent` (Nanogram): a feed page leaves a stored post as it is only when the server sent back
/// exactly what is stored; any difference, or anything it cannot tell equal, is written as before.
final class FeedStoredMessageTests: XCTestCase {
    private let channel = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(1))

    private var messageId: MessageId {
        return MessageId(peerId: self.channel, namespace: Namespaces.Message.Cloud, id: 10)
    }

    private func image(_ id: Int64) -> TelegramMediaImage {
        return TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.CloudImage, id: id), representations: [], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])
    }

    private func stored(text: String = "Hello", attributes: [MessageAttribute], media: [Media], author: Peer? = nil) -> Message {
        return Message(stableId: 1, stableVersion: 0, id: self.messageId, globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 100, flags: [.Incoming], tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: author, text: text, attributes: attributes, media: media, peers: SimpleDictionary(), associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
    }

    private func fromServer(text: String = "Hello", attributes: [MessageAttribute], media: [Media], authorId: PeerId? = nil, timestamp: Int32 = 100) -> StoreMessage {
        return StoreMessage(id: self.messageId, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: timestamp, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: authorId, text: text, attributes: attributes, media: media)
    }

    func testTheSamePostIsCurrent() {
        let stored = self.stored(attributes: [ViewCountMessageAttribute(count: 10)], media: [self.image(1)])
        XCTAssertTrue(feedStoredMessageIsCurrent(stored, self.fromServer(attributes: [ViewCountMessageAttribute(count: 10)], media: [self.image(1)])))
    }

    func testNewViewsAreWritten() {
        let stored = self.stored(attributes: [ViewCountMessageAttribute(count: 10)], media: [])
        XCTAssertFalse(feedStoredMessageIsCurrent(stored, self.fromServer(attributes: [ViewCountMessageAttribute(count: 11)], media: [])))
    }

    func testAnEditedTextIsWritten() {
        let stored = self.stored(text: "Hello", attributes: [], media: [])
        XCTAssertFalse(feedStoredMessageIsCurrent(stored, self.fromServer(text: "Hello!", attributes: [], media: [])))
    }

    func testOtherMediaIsWritten() {
        let stored = self.stored(attributes: [], media: [self.image(1)])
        XCTAssertFalse(feedStoredMessageIsCurrent(stored, self.fromServer(attributes: [], media: [self.image(2)])))
        XCTAssertFalse(feedStoredMessageIsCurrent(stored, self.fromServer(attributes: [], media: [])))
    }

    func testAnotherDateIsWritten() {
        let stored = self.stored(attributes: [], media: [])
        XCTAssertFalse(feedStoredMessageIsCurrent(stored, self.fromServer(attributes: [], media: [], timestamp: 101)))
    }

    // A post the channel's history stored carries its pts (`ChannelMessageStateVersionAttribute`), which a feed page
    // does not: written, as before.
    func testAStoredStateVersionIsWritten() {
        let stored = self.stored(attributes: [ViewCountMessageAttribute(count: 10), ChannelMessageStateVersionAttribute(pts: 5)], media: [])
        XCTAssertFalse(feedStoredMessageIsCurrent(stored, self.fromServer(attributes: [ViewCountMessageAttribute(count: 10)], media: [])))
    }

    // An author the stored copy cannot resolve is not told equal.
    func testAnUnresolvedAuthorIsWritten() {
        let stored = self.stored(attributes: [], media: [], author: nil)
        XCTAssertFalse(feedStoredMessageIsCurrent(stored, self.fromServer(attributes: [], media: [], authorId: self.channel)))
    }

    // The common case the skip is for: the server's copy of a translated post, merged as the feed merges it, is what
    // is stored.
    func testAMergedCopyOfATranslatedPostIsCurrent() {
        let translation = TranslationMessageAttribute(text: "Hallo", entities: [], toLang: "de")
        let stored = self.stored(attributes: [ViewCountMessageAttribute(count: 10), translation], media: [self.image(1)])
        let merged = mergedServerMessageUpdate(previous: stored, updated: self.fromServer(attributes: [ViewCountMessageAttribute(count: 10)], media: [self.image(1)]))
        XCTAssertTrue(feedStoredMessageIsCurrent(stored, merged))
    }
}
