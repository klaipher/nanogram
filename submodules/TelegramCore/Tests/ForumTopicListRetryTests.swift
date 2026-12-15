import Foundation
import XCTest
import MtProtoKit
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
}
