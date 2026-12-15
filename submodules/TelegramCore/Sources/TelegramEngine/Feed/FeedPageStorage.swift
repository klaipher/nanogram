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

/// Whether writing a page's peers changed a peer's stored copy (Nanogram): `before` is what was stored before the page,
/// `after` what is stored now. A peer new to storage changed; one Postbox left as it was (the same object) or that is
/// equal to the stored one (`isEqual`, which is also how a row compares its channel) did not.
func feedStoredPeerChanged(before: Peer?, after: Peer?) -> Bool {
    switch (before, after) {
    case (nil, nil):
        return false
    case let (before?, after?):
        return before !== after && !before.isEqual(after)
    default:
        return true
    }
}

/// Whether `message` shows any of `peerIds` (Nanogram): its chat, its author, its forward author and source, the peers
/// its media and attributes bring in, and the same for the messages it embeds (a reply's).
func feedMessageShowsAnyPeer(_ message: Message, of peerIds: Set<PeerId>) -> Bool {
    if peerIds.isEmpty {
        return false
    }
    func shows(_ candidate: Message) -> Bool {
        if peerIds.contains(candidate.id.peerId) {
            return true
        }
        if let author = candidate.author, peerIds.contains(author.id) {
            return true
        }
        if let forwardInfo = candidate.forwardInfo {
            if let author = forwardInfo.author, peerIds.contains(author.id) {
                return true
            }
            if let source = forwardInfo.source, peerIds.contains(source.id) {
                return true
            }
        }
        for (peerId, _) in candidate.peers where peerIds.contains(peerId) {
            return true
        }
        return false
    }
    if shows(message) {
        return true
    }
    for (_, associatedMessage) in message.associatedMessages where shows(associatedMessage) {
        return true
    }
    return false
}

/// The peers of posts about to be stored that need the fixed non-member read state first (Nanogram, NET-7): a stored
/// channel the account is not a member of that has no read state yet. Storing an incoming post for a peer without a
/// read state queues a `.Validate` for it (plus its confirm transaction and log lines), once per page; with a read
/// state installed none is queued. `synchronizePeerReadState` already confirmed a Validate for a non-member channel
/// without a network call, so this saves the queued work, not requests. A joined channel, a monoforum and a peer that
/// is not a channel keep today's path (the server's state).
func feedPeerIdsNeedingNonMemberReadState(peerIds: [PeerId], getPeer: (PeerId) -> Peer?, hasReadState: (PeerId) -> Bool) -> [PeerId] {
    var seen = Set<PeerId>()
    var result: [PeerId] = []
    for peerId in peerIds where peerId.namespace == Namespaces.Peer.CloudChannel && !seen.contains(peerId) {
        seen.insert(peerId)
        guard let peer = getPeer(peerId), !peerKeepsReadState(peer), !hasReadState(peerId) else {
            continue
        }
        result.append(peerId)
    }
    return result
}

/// Stores one page of feed posts: peers first, then each message — a stored copy is refreshed the way an edit
/// update refreshes it (`mergedServerMessageUpdate`, so a translation or unlocked paid media survives), a new one
/// is added out of history (`.Random`, as `_internal_getMessagesLoadIfNecessary` does). Returns the stored
/// messages' ids, dates and album keys in input order.
///
/// Nanogram: a stored copy the server sent back unchanged is left as it is (`feedStoredMessageIsCurrent`). Added's
/// first page at every launch, its newest-post probe at every open and For you's repeated posts and search results
/// all come back to posts already stored, and each rewrite cost a row write and a redraw of every view showing it.
/// A post that shows a peer this page changed (a channel's new title, photo or badge) is still written: the feed's
/// rows read their messages through a `MessagesView`, which takes a message's peers when it reads the message and
/// re-reads it only when the message is written, never for a peer write alone.
///
/// Nanogram (B2): a post this store adds, of a broadcast channel the user is not a member of, is recorded under the day
/// `now` falls on (`recordFeedStoredPosts`): the background cleanup may remove it again once nothing needs it. A post that
/// was already stored is not the feed's and is never recorded.
func storeFeedMessages(transaction: Transaction, accountPeerId: PeerId, messages: [Api.Message], chats: [Api.Chat], users: [Api.User], now: Int64 = Int64(Date().timeIntervalSince1970)) -> [FeedPageMessage] {
    let parsedPeers = AccumulatedPeers(transaction: transaction, chats: chats, users: users)
    // The page's peers as stored before it: a message's peers below are already the page's, so they cannot tell.
    let pagePeerIds = parsedPeers.allIds.union(parsedPeers.chats.keys)
    var storedPeers: [PeerId: Peer] = [:]
    for peerId in pagePeerIds {
        if let peer = transaction.getPeer(peerId) {
            storedPeers[peerId] = peer
        }
    }
    updatePeers(transaction: transaction, accountPeerId: accountPeerId, peers: parsedPeers)
    var changedPeerIds = Set<PeerId>()
    for peerId in pagePeerIds where feedStoredPeerChanged(before: storedPeers[peerId], after: transaction.getPeer(peerId)) {
        changedPeerIds.insert(peerId)
    }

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
                if feedStoredMessageIsCurrent(previousMessage, merged) && !feedMessageShowsAnyPeer(previousMessage, of: changedPeerIds) {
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
        let needingState = feedPeerIdsNeedingNonMemberReadState(peerIds: addedMessages.compactMap { message -> PeerId? in
            if case let .Id(id) = message.id {
                return id.peerId
            }
            return nil
        }, getPeer: { transaction.getPeer($0) }, hasReadState: { transaction.getCombinedPeerReadState($0) != nil })
        if !needingState.isEmpty {
            var states: [PeerId: [MessageId.Namespace: PeerReadState]] = [:]
            for peerId in needingState {
                states[peerId] = [Namespaces.Message.Cloud: nonMemberChannelReadState]
            }
            resetIncomingReadStatesKeepingLocalMarks(transaction: transaction, states, context: "feed posts of a channel the account is not a member of")
        }
        let _ = transaction.addMessages(addedMessages, location: .Random)
        var recorded: [MessageId] = []
        for message in addedMessages {
            if case let .Id(id) = message.id, feedStoredPostIsRecorded(id: id, peer: transaction.getPeer(id.peerId)) {
                recorded.append(id)
            }
        }
        recordFeedStoredPosts(transaction: transaction, ids: recorded, now: now)
    }
    return result
}
