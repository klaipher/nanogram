import Foundation
import Postbox
internal import TelegramApi

/// Whether `stored` already holds exactly what `updated` would store, so writing it again would change nothing but
/// its version (Nanogram). Postbox's `updateMessage` always rewrites the row, bumps the message's `stableVersion` and
/// replays every view that shows it, even for the same content. Attributes and media are compared by their encoding,
/// which is what the row stores; anything that cannot be told equal (an author or forward source not resolved from
/// storage, another attribute order) counts as a change and is written, as before.
func feedStoredMessageIsCurrent(_ stored: Message, _ updated: StoreMessage) -> Bool {
    guard case let .Id(id) = updated.id, id == stored.id else {
        return false
    }
    if updated.timestamp != stored.timestamp || updated.globallyUniqueId != stored.globallyUniqueId || updated.groupingKey != stored.groupingKey || updated.threadId != stored.threadId {
        return false
    }
    if updated.flags != StoreMessageFlags(stored.flags) || updated.tags != stored.tags || updated.globalTags != stored.globalTags || updated.localTags != stored.localTags {
        return false
    }
    if updated.authorId != stored.author?.id || updated.text != stored.text {
        return false
    }
    switch (updated.forwardInfo, stored.forwardInfo) {
    case (nil, nil):
        break
    case let (lhs?, rhs?):
        let current = StoreMessageForwardInfo(rhs)
        if lhs.authorId != current.authorId || lhs.sourceId != current.sourceId || lhs.sourceMessageId != current.sourceMessageId || lhs.date != current.date || lhs.authorSignature != current.authorSignature || lhs.psaType != current.psaType || lhs.flags != current.flags {
            return false
        }
    default:
        return false
    }
    if updated.attributes.count != stored.attributes.count || updated.media.count != stored.media.count {
        return false
    }
    let lhsEncoder = PostboxEncoder()
    let rhsEncoder = PostboxEncoder()
    func encodesIdentically(_ lhs: AnyObject & PostboxCoding, _ rhs: AnyObject & PostboxCoding) -> Bool {
        if lhs === rhs {
            return true
        }
        lhsEncoder.reset()
        lhsEncoder.encodeRootObject(lhs)
        rhsEncoder.reset()
        rhsEncoder.encodeRootObject(rhs)
        return lhsEncoder.makeData() == rhsEncoder.makeData()
    }
    for (lhs, rhs) in zip(updated.attributes, stored.attributes) where !encodesIdentically(lhs, rhs) {
        return false
    }
    for (lhs, rhs) in zip(updated.media, stored.media) where !encodesIdentically(lhs, rhs) {
        return false
    }
    return true
}

/// Stores one page of feed posts: peers first, then each message — a stored copy is refreshed the way an edit
/// update refreshes it (`mergedServerMessageUpdate`, so a translation or unlocked paid media survives), a new one
/// is added out of history (`.Random`, as `_internal_getMessagesLoadIfNecessary` does). Returns the stored
/// messages' ids, dates and album keys in input order.
///
/// Nanogram: a stored copy the server sent back unchanged is left as it is (`feedStoredMessageIsCurrent`). Added's
/// first page at every launch, its newest-post probe at every open and For you's repeated posts and search results
/// all come back to posts already stored, and each rewrite cost a row write and a redraw of every view showing it.
func storeFeedMessages(transaction: Transaction, accountPeerId: PeerId, messages: [Api.Message], chats: [Api.Chat], users: [Api.User]) -> [FeedPageMessage] {
    let parsedPeers = AccumulatedPeers(transaction: transaction, chats: chats, users: users)
    updatePeers(transaction: transaction, accountPeerId: accountPeerId, peers: parsedPeers)

    var result: [FeedPageMessage] = []
    var addedMessages: [StoreMessage] = []
    for apiMessage in messages {
        var peerIsForum = false
        if let peerId = apiMessage.peerId, let peer = parsedPeers.get(peerId) ?? transaction.getPeer(peerId), peer.isForumOrMonoForum {
            peerIsForum = true
        }
        guard let storeMessage = StoreMessage(apiMessage: apiMessage, accountPeerId: accountPeerId, peerIsForum: peerIsForum), case let .Id(id) = storeMessage.id else {
            continue
        }
        if transaction.getMessage(id) != nil {
            transaction.updateMessage(id, update: { previousMessage in
                let merged = mergedServerMessageUpdate(previous: previousMessage, updated: storeMessage)
                if feedStoredMessageIsCurrent(previousMessage, merged) {
                    return .skip
                }
                return .update(merged)
            })
        } else {
            addedMessages.append(storeMessage)
        }
        result.append(FeedPageMessage(id: id, timestamp: storeMessage.timestamp, groupingKey: storeMessage.groupingKey))
    }
    if !addedMessages.isEmpty {
        let _ = transaction.addMessages(addedMessages, location: .Random)
    }
    return result
}
