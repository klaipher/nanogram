import Foundation
import XCTest
import MtProtoKit
import Postbox
@testable import TelegramCore

/// Owner decision 2026-12-02: a topic-list page that keeps failing is asked again after 5 s, doubling, at most 5 min, and
/// not at all after a permanent answer while its list stays open. It was asked every 5 s on any error, for as long as
/// the list was open.
final class ForumTopicListRetryTests: XCTestCase {
    func testTransientFailuresBackOffFromFiveSecondsToFiveMinutes() {
        XCTAssertEqual((1 ... 9).map { forumTopicListRetryDelay(failures: $0) }, [5.0, 10.0, 20.0, 40.0, 80.0, 160.0, 300.0, 300.0, 300.0])
        XCTAssertEqual(forumTopicListRetryDelay(failures: 0), 5.0)
        XCTAssertEqual(forumTopicListRetryDelay(failures: Int.max), 300.0, "a long run of failures neither traps nor grows past the cap")
    }

    func testPermanentAnswers() {
        func isPermanent(_ code: Int32, _ text: String) -> Bool {
            return forumTopicListErrorIsPermanent(.server(MTRpcError(errorCode: code, errorDescription: text)))
        }
        // `messages.getForumTopics`' documented errors and the account's own.
        XCTAssertTrue(isPermanent(400, "CHANNEL_PRIVATE"))
        XCTAssertTrue(isPermanent(406, "CHANNEL_PRIVATE"))
        XCTAssertTrue(isPermanent(400, "CHANNEL_INVALID"))
        XCTAssertTrue(isPermanent(400, "CHANNEL_FORUM_MISSING"))
        XCTAssertTrue(isPermanent(400, "CHANNEL_MONOFORUM_UNSUPPORTED"))
        XCTAssertTrue(isPermanent(403, "CHAT_FORBIDDEN"))
        XCTAssertTrue(isPermanent(400, "USER_BANNED_IN_CHANNEL"))
        XCTAssertTrue(isPermanent(400, "PEER_ID_INVALID"))
        XCTAssertTrue(isPermanent(420, "FROZEN_METHOD_INVALID"))
        XCTAssertTrue(isPermanent(500, "TL_PARSING_ERROR"))
    }

    func testTransientFailures() {
        func isPermanent(_ code: Int32, _ text: String) -> Bool {
            return forumTopicListErrorIsPermanent(.server(MTRpcError(errorCode: code, errorDescription: text)))
        }
        XCTAssertFalse(isPermanent(500, "INTERNAL_SERVER_ERROR"))
        XCTAssertFalse(isPermanent(-500, "INTERNAL_SERVER_ERROR"))
        XCTAssertFalse(isPermanent(503, "TIMEOUT"))
        XCTAssertFalse(isPermanent(420, "FLOOD_WAIT_30"))
        XCTAssertFalse(isPermanent(500, "ENGINE_SWITCHED"))
        // No answer: the peer is not stored, or not a forum yet; read from the store again at the next attempt.
        XCTAssertFalse(forumTopicListErrorIsPermanent(.generic))
    }

    func testNotAForumIsPermanent() {
        XCTAssertTrue(forumTopicListErrorIsPermanent(.notAForum))
        XCTAssertEqual(forumTopicListErrorDescription(.notAForum), "not a forum")
    }

    // MARK: What the page's request can be sent to

    private func channel(isForum: Bool) -> TelegramChannel {
        return TelegramChannel(id: PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(7)), accessHash: .personal(55), title: "C", username: nil, photo: [], creationDate: 0, version: 0, participationStatus: .member, info: .group(TelegramChannelGroupInfo(flags: [])), flags: isForum ? [.isForum] : [], restrictionInfo: nil, adminRights: nil, bannedRights: nil, defaultBannedRights: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, emojiStatus: nil, approximateBoostLevel: nil, subscriptionUntilDate: nil, verificationIconFileId: nil, sendPaidMessageStars: nil, linkedMonoforumId: nil, linkedCommunityId: nil)
    }

    private func user(botInfo: BotUserInfo?) -> TelegramUser {
        return TelegramUser(id: PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(9)), accessHash: .personal(1), firstName: "B", lastName: nil, username: nil, phone: nil, photo: [], botInfo: botInfo, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
    }

    /// A peer that is not stored yet is a failure with no answer to read, asked again with the backoff; only a stored
    /// peer that is not a forum is permanent.
    func testAPeerThatIsNotStoredIsRetriedNotPermanent() {
        guard case .notStored = forumTopicsRequestTarget(peer: nil) else {
            return XCTFail("a missing peer is not stored")
        }
        XCTAssertFalse(forumTopicListErrorIsPermanent(.generic))
    }

    func testAStoredPeerThatIsNotAForumIsPermanent() {
        for peer in [self.channel(isForum: false) as Peer, self.user(botInfo: nil), self.user(botInfo: BotUserInfo(flags: [], inlinePlaceholder: nil))] {
            guard case .notAForum = forumTopicsRequestTarget(peer: peer) else {
                return XCTFail("\(peer) is stored and is not a forum")
            }
        }
        XCTAssertTrue(forumTopicListErrorIsPermanent(.notAForum))
    }

    func testAStoredForumIsRequested() {
        guard case .forum = forumTopicsRequestTarget(peer: self.channel(isForum: true)) else {
            return XCTFail("a forum channel is requested")
        }
        guard case .forum = forumTopicsRequestTarget(peer: self.user(botInfo: BotUserInfo(flags: [.hasForum], inlinePlaceholder: nil))) else {
            return XCTFail("a bot with forum mode is requested")
        }
    }
}
