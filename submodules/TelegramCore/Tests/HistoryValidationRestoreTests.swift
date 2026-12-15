import XCTest
import Postbox
@testable import TelegramCore

/// Validation stores a message again when the server's copy has the same edit date. When
/// that copy is what is already stored, the message is left alone (`.skip`) instead of being
/// rewritten with a new stable version, which re-renders it in every view.
final class HistoryValidationRestoreTests: XCTestCase {
    private let messageId = MessageId(peerId: PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(77)), namespace: Namespaces.Message.Cloud, id: 10)

    private func message(attributes: [MessageAttribute], media: [Media] = [], tags: MessageTags = []) -> Message {
        return Message(stableId: 1, stableVersion: 3, id: self.messageId, globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 100, flags: [.Incoming], tags: tags, globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: nil, text: "text", attributes: attributes, media: media, peers: SimpleDictionary(), associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
    }

    private func pts(_ message: StoreMessage?) -> [Int32] {
        return (message?.attributes ?? []).compactMap { ($0 as? ChannelMessageStateVersionAttribute)?.pts }
    }

    func testNoChannelVersionLeavesTheMessageAlone() {
        XCTAssertNil(historyValidationRestoredMessage(self.message(attributes: []), id: self.messageId, channelPts: nil))
        XCTAssertNil(historyValidationRestoredMessage(self.message(attributes: [ChannelMessageStateVersionAttribute(pts: 5)]), id: self.messageId, channelPts: nil))
    }

    func testTheSameChannelVersionLeavesTheMessageAlone() {
        let current = self.message(attributes: [EditedMessageAttribute(date: 50, isHidden: false), ChannelMessageStateVersionAttribute(pts: 7)])
        XCTAssertNil(historyValidationRestoredMessage(current, id: self.messageId, channelPts: 7))
    }

    func testANewChannelVersionIsStored() {
        let current = self.message(attributes: [ChannelMessageStateVersionAttribute(pts: 7)])
        let restored = historyValidationRestoredMessage(current, id: self.messageId, channelPts: 8)
        XCTAssertEqual(self.pts(restored), [8])
        XCTAssertEqual(restored?.text, "text")
    }

    func testAMissingChannelVersionIsStored() {
        let restored = historyValidationRestoredMessage(self.message(attributes: []), id: self.messageId, channelPts: Int32.max)
        XCTAssertEqual(self.pts(restored), [Int32.max])
    }

    /// The version is stored as the last attribute, once. Any other layout is rewritten so
    /// the stored bytes come out as before this change.
    func testAVersionThatIsNotLastOrIsRepeatedIsStoredAgain() {
        let notLast = self.message(attributes: [ChannelMessageStateVersionAttribute(pts: 7), EditedMessageAttribute(date: 50, isHidden: false)])
        XCTAssertEqual(self.pts(historyValidationRestoredMessage(notLast, id: self.messageId, channelPts: 7)), [7])
        let repeated = self.message(attributes: [ChannelMessageStateVersionAttribute(pts: 7), ChannelMessageStateVersionAttribute(pts: 7)])
        XCTAssertEqual(self.pts(historyValidationRestoredMessage(repeated, id: self.messageId, channelPts: 7)), [7])
    }

    /// Storing such a message is what marks its reactions or poll votes seen while it is on
    /// screen, so it is always stored.
    func testUnseenReactionsAndPollVotesAreAlwaysStored() {
        // Upstream 13.5 dropped the unseenReaction/unseenPollVote tags: the unseen state is the attribute's and the poll's.
        let unseenReactions = ReactionsMessageAttribute(canViewList: true, isTags: false, reactions: [], recentPeers: [ReactionsMessageAttribute.RecentPeer(value: .builtin("👍"), isLarge: false, isUnseen: true, isMy: false, peerId: self.messageId.peerId, timestamp: nil)], topPeers: [])
        XCTAssertNotNil(historyValidationRestoredMessage(self.message(attributes: [unseenReactions]), id: self.messageId, channelPts: nil))
        XCTAssertNotNil(historyValidationRestoredMessage(self.message(attributes: [ChannelMessageStateVersionAttribute(pts: 0)], media: [self.poll(hasUnseenVotes: true)]), id: self.messageId, channelPts: 0))
        XCTAssertNil(historyValidationRestoredMessage(self.message(attributes: [ChannelMessageStateVersionAttribute(pts: 0)], media: [self.poll(hasUnseenVotes: false)]), id: self.messageId, channelPts: 0))
    }

    private func poll(hasUnseenVotes: Bool) -> TelegramMediaPoll {
        return TelegramMediaPoll(pollId: MediaId(namespace: Namespaces.Media.CloudPoll, id: 1), publicity: .anonymous, kind: .poll(multipleAnswers: false), text: "q", textEntities: [], options: [], correctAnswers: nil, results: TelegramMediaPollResults(voters: nil, totalVoters: nil, recentVoters: [], solution: nil, hasUnseenVotes: hasUnseenVotes, canViewStats: false), isClosed: false, deadlineTimeout: nil, deadlineDate: nil, pollHash: 0)
    }

    func testTheExtremeVersionsCompareExactly() {
        for value in [Int32.min, 0, Int32.max] {
            XCTAssertNil(historyValidationRestoredMessage(self.message(attributes: [ChannelMessageStateVersionAttribute(pts: value)]), id: self.messageId, channelPts: value))
        }
    }

    // MARK: - The `notModified` answers and the core path's stamp

    /// A `notModified` answer stamps every stored post of the batch with the channel's version. Posts that already carry
    /// it (every chat open after the first, on a quiet channel) are left alone: no row, no indexes, no new stable version.
    func testANotModifiedStampOfAPostThatCarriesTheVersionWritesNothing() {
        let current = self.message(attributes: [EditedMessageAttribute(date: 50, isHidden: false), ChannelMessageStateVersionAttribute(pts: 9)])
        XCTAssertNil(historyValidationRestoredMessage(current, id: self.messageId, channelPts: 9))
    }

    /// A chat that is not a channel has no version to stamp: a `notModified` answer there changes nothing.
    func testANotModifiedAnswerOfAChatWithoutAChannelVersionWritesNothing() {
        XCTAssertNil(historyValidationRestoredMessage(self.message(attributes: [EditedMessageAttribute(date: 50, isHidden: false)]), id: self.messageId, channelPts: nil))
    }

    func testANotModifiedStampOfAnOlderVersionIsStoredWithTheNewOne() {
        let current = self.message(attributes: [ChannelMessageStateVersionAttribute(pts: 7)])
        let stamped = historyValidationRestoredMessage(current, id: self.messageId, channelPts: 9)
        XCTAssertEqual(self.pts(stamped), [9])
    }

    /// The core path stamps and untags: the tag is a change of its own, with or without a current version.
    func testTheCoreStampTakesTheTagOffAPostThatCarriesTheVersion() {
        let current = self.message(attributes: [ChannelMessageStateVersionAttribute(pts: 9)], tags: [.photoOrVideo])
        let untagged = historyValidationRestoredMessage(current, id: self.messageId, channelPts: 9, removingTag: .photoOrVideo)
        XCTAssertNotNil(untagged)
        XCTAssertEqual(untagged?.tags, [])
        XCTAssertEqual(self.pts(untagged), [9])
    }

    func testTheCoreStampLeavesAPostWithoutTheTagAndWithTheVersionAlone() {
        let current = self.message(attributes: [ChannelMessageStateVersionAttribute(pts: 9)], tags: [.music])
        XCTAssertNil(historyValidationRestoredMessage(current, id: self.messageId, channelPts: 9, removingTag: .photoOrVideo))
    }

    func testTheCoreStampKeepsTheOtherTags() {
        let current = self.message(attributes: [ChannelMessageStateVersionAttribute(pts: 4)], tags: [.photoOrVideo, .music])
        let stamped = historyValidationRestoredMessage(current, id: self.messageId, channelPts: 9, removingTag: .photoOrVideo)
        XCTAssertEqual(stamped?.tags, [.music])
        XCTAssertEqual(self.pts(stamped), [9])
    }
}
