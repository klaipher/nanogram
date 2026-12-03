import XCTest
import Postbox
@testable import TelegramCore

/// The server's acknowledgement of a read reaction or poll vote rewrote the message although reading it in the chat had
/// already marked it seen: a write, a history-view update and a relayout of the row, for the same content. It now
/// rewrites only a message that still has an unseen reaction or poll vote.
final class ReactionsAndPollVotesSeenAckTests: XCTestCase {
    private let messageId = MessageId(peerId: PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(77)), namespace: Namespaces.Message.Cloud, id: 10)

    private func message(attributes: [MessageAttribute], media: [Media] = []) -> Message {
        return Message(stableId: 1, stableVersion: 3, id: self.messageId, globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 100, flags: [.Incoming], tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: nil, text: "text", attributes: attributes, media: media, peers: SimpleDictionary(), associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
    }

    private func reactions(isUnseen: Bool) -> ReactionsMessageAttribute {
        return ReactionsMessageAttribute(canViewList: true, isTags: false, reactions: [], recentPeers: [ReactionsMessageAttribute.RecentPeer(value: .builtin("👍"), isLarge: false, isUnseen: isUnseen, isMy: false, peerId: self.messageId.peerId, timestamp: nil)], topPeers: [])
    }

    private func poll(hasUnseenVotes: Bool) -> TelegramMediaPoll {
        return TelegramMediaPoll(pollId: MediaId(namespace: Namespaces.Media.CloudPoll, id: 1), publicity: .anonymous, kind: .poll(multipleAnswers: false), text: "q", textEntities: [], options: [], correctAnswers: nil, results: TelegramMediaPollResults(voters: nil, totalVoters: nil, recentVoters: [], solution: nil, hasUnseenVotes: hasUnseenVotes, canViewStats: false), isClosed: false, deadlineTimeout: nil, deadlineDate: nil, pollHash: 0)
    }

    func testAMessageAlreadySeenIsNotRewritten() {
        XCTAssertNil(reactionsAndPollVotesSeenMessage(self.message(attributes: [self.reactions(isUnseen: false)])))
        XCTAssertNil(reactionsAndPollVotesSeenMessage(self.message(attributes: [], media: [self.poll(hasUnseenVotes: false)])))
        XCTAssertNil(reactionsAndPollVotesSeenMessage(self.message(attributes: [])))
    }

    func testUnseenReactionsAreMarkedSeen() {
        guard let updated = reactionsAndPollVotesSeenMessage(self.message(attributes: [self.reactions(isUnseen: true)])) else {
            XCTFail("an unseen reaction was not acknowledged")
            return
        }
        let attribute = updated.attributes.compactMap { $0 as? ReactionsMessageAttribute }.first
        XCTAssertEqual(attribute?.hasUnseen, false)
        if case let .Id(id) = updated.id {
            XCTAssertEqual(id, self.messageId)
        } else {
            XCTFail("the rewrite lost the message id")
        }
        XCTAssertEqual(updated.text, "text")
    }

    func testUnseenPollVotesAreMarkedSeen() {
        guard let updated = reactionsAndPollVotesSeenMessage(self.message(attributes: [], media: [self.poll(hasUnseenVotes: true)])) else {
            XCTFail("unseen poll votes were not acknowledged")
            return
        }
        let poll = updated.media.compactMap { $0 as? TelegramMediaPoll }.first
        XCTAssertEqual(poll?.results.hasUnseenVotes, false)
    }
}
