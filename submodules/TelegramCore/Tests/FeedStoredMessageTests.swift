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

    private func stored(text: String = "Hello", attributes: [MessageAttribute], media: [Media], author: Peer? = nil, forwardInfo: MessageForwardInfo? = nil, peers: [Peer] = []) -> Message {
        var peerDictionary = SimpleDictionary<PeerId, Peer>()
        for peer in peers {
            peerDictionary[peer.id] = peer
        }
        return Message(stableId: 1, stableVersion: 0, id: self.messageId, globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 100, flags: [.Incoming], tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: forwardInfo, author: author, text: text, attributes: attributes, media: media, peers: peerDictionary, associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
    }

    private func channelPeer(_ id: Int64, title: String) -> TelegramChannel {
        return TelegramChannel(id: PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(id)), accessHash: nil, title: title, username: nil, photo: [], creationDate: 0, version: 0, participationStatus: .member, info: .broadcast(TelegramChannelBroadcastInfo(flags: [])), flags: [], restrictionInfo: nil, adminRights: nil, bannedRights: nil, defaultBannedRights: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, emojiStatus: nil, approximateBoostLevel: nil, subscriptionUntilDate: nil, verificationIconFileId: nil, sendPaidMessageStars: nil, linkedMonoforumId: nil)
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

    // `feedStoredPeerChanged`: what a page's peer write changed. A post that shows a changed peer is written even when
    // nothing in it changed, so its row reads the new peer (its messages view re-reads only written messages).
    func testAPeerNewToStorageChanged() {
        XCTAssertTrue(feedStoredPeerChanged(before: nil, after: self.channelPeer(1, title: "A")))
    }

    func testAnUnwrittenPeerDidNotChange() {
        let channel = self.channelPeer(1, title: "A")
        XCTAssertFalse(feedStoredPeerChanged(before: channel, after: channel))
        XCTAssertFalse(feedStoredPeerChanged(before: channel, after: self.channelPeer(1, title: "A")))
        XCTAssertFalse(feedStoredPeerChanged(before: nil, after: nil))
    }

    func testARenamedPeerChanged() {
        XCTAssertTrue(feedStoredPeerChanged(before: self.channelPeer(1, title: "A"), after: self.channelPeer(1, title: "B")))
    }

    // `feedMessageShowsAnyPeer`: the peers a post's row can show.
    func testAPostShowsItsChannel() {
        let message = self.stored(attributes: [], media: [], peers: [self.channelPeer(1, title: "A")])
        XCTAssertTrue(feedMessageShowsAnyPeer(message, of: [self.channel]))
        XCTAssertFalse(feedMessageShowsAnyPeer(message, of: [self.channelPeer(2, title: "B").id]))
        XCTAssertFalse(feedMessageShowsAnyPeer(message, of: []))
    }

    func testAPostShowsItsAuthorAndForwardSource() {
        let author = self.channelPeer(3, title: "Author")
        let source = self.channelPeer(4, title: "Source")
        let forwardInfo = MessageForwardInfo(author: nil, source: source, sourceMessageId: nil, date: 50, authorSignature: nil, psaType: nil, flags: [])
        let message = self.stored(attributes: [], media: [], author: author, forwardInfo: forwardInfo)
        XCTAssertTrue(feedMessageShowsAnyPeer(message, of: [author.id]))
        XCTAssertTrue(feedMessageShowsAnyPeer(message, of: [source.id]))
        XCTAssertFalse(feedMessageShowsAnyPeer(message, of: [self.channelPeer(5, title: "Other").id]))
    }
}

// NET-7: a feed post of a channel the account is not a member of gets the fixed read state before it is stored, so
// storing it does not invalidate the read state (one getPeerDialogs per channel).
final class FeedNonMemberReadStateTests: XCTestCase {
    private func channel(_ id: Int64, member: Bool, monoforum: Bool = false) -> TelegramChannel {
        var flags: TelegramChannelFlags = []
        if monoforum {
            flags.insert(.isMonoforum)
        }
        return TelegramChannel(id: PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(id)), accessHash: nil, title: "c", username: nil, photo: [], creationDate: 0, version: 0, participationStatus: member ? .member : .left, info: .broadcast(TelegramChannelBroadcastInfo(flags: [])), flags: flags, restrictionInfo: nil, adminRights: nil, bannedRights: nil, defaultBannedRights: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, emojiStatus: nil, approximateBoostLevel: nil, subscriptionUntilDate: nil, verificationIconFileId: nil, sendPaidMessageStars: nil, linkedMonoforumId: nil)
    }

    func testOnlyNonMemberChannelsWithoutAReadStateNeedIt() {
        let nonMember = self.channel(1, member: false)
        let member = self.channel(2, member: true)
        let mono = self.channel(3, member: false, monoforum: true)
        let hasState = self.channel(4, member: false)
        let peers: [PeerId: Peer] = [nonMember.id: nonMember, member.id: member, mono.id: mono, hasState.id: hasState]
        let result = feedPeerIdsNeedingNonMemberReadState(
            peerIds: [nonMember.id, nonMember.id, member.id, mono.id, hasState.id, PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(9))],
            getPeer: { peers[$0] },
            hasReadState: { $0 == hasState.id }
        )
        XCTAssertEqual(result, [nonMember.id])
    }
}
