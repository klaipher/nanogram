import Foundation
import MtProtoKit

/// The first wait before a topic-list page that failed transiently is asked again, and the longest.
let forumTopicListRetryFirstDelay: Double = 5.0
let forumTopicListRetryMaxDelay: Double = 300.0

/// The wait before a topic-list page that failed transiently is asked again, after its `failures`-th failure in a row: 5 s,
/// doubling, at most 5 min (owner decision 2026-12-02). It was 200 ms per failure, at most 5 s, so a list whose page kept
/// failing asked again every 5 s for as long as it was open.
func forumTopicListRetryDelay(failures: Int) -> Double {
    // 2^6 * 5 s is past the cap already; the exponent stays small, and the count is not subtracted from unless above 1.
    let doublings = failures <= 1 ? 0 : min(failures - 1, 8)
    return min(forumTopicListRetryMaxDelay, forumTopicListRetryFirstDelay * pow(2.0, Double(doublings)))
}

/// Whether a topic-list page's failure is permanent (owner decision 2026-12-02): the page is not asked again while its list
/// stays open; opened again, the list asks once more. A server answer is permanent when a history fill's would be definite
/// (`historyFillRequestErrorIsDefinite`, owner decision D4 of 2026-10-15): `CHANNEL_PRIVATE` under any code, a `TL_`
/// failure to read the answer, and every other 4xx but a flood wait. For `messages.getForumTopics` that is
/// `CHANNEL_PRIVATE`, `CHANNEL_INVALID`, `CHANNEL_FORUM_MISSING` (not a forum any more), `CHANNEL_MONOFORUM_UNSUPPORTED`,
/// and the account's `CHAT_FORBIDDEN`, `USER_BANNED_IN_CHANNEL`, `PEER_ID_INVALID`, `FROZEN_METHOD_INVALID`; for
/// `messages.getSavedDialogs` the same (its `SAVED_DIALOGS_UNSUPPORTED` is an empty last page, not a failure). A 5xx, a
/// flood wait and a failure with no answer (`.generic`: the peer is not stored yet, or has no usable input peer, read again from the
/// store at each attempt) are transient: asked again with `forumTopicListRetryDelay`. A stored peer that is not a forum (`.notAForum`) is
/// permanent: no request is sent and each retry would read the same store (A-F11, 288 lines over about 30 chats in one
/// log); the list opened again asks once more.
func forumTopicListErrorIsPermanent(_ error: LoadMessageHistoryThreadsError) -> Bool {
    switch error {
    case .generic:
        return false
    case .notAForum:
        return true
    case let .server(error):
        return historyFillRequestErrorIsDefinite(error)
    }
}

/// The failure as the log names it.
func forumTopicListErrorDescription(_ error: LoadMessageHistoryThreadsError) -> String {
    switch error {
    case .generic:
        return "no answer"
    case .notAForum:
        return "not a forum"
    case let .server(error):
        return "\(error.errorCode) \(error.errorDescription ?? "")"
    }
}
