import Foundation

/// What `tailChatListView(groupId:count:)` without a filter would show, counted from the group's top rows in the chat
/// list table instead of a rendered view (`PostboxViewKey.chatListTailCounts`). Screens that kept a whole list open only
/// to ask whether it is short (the contacts below a short chat list, the downloads row) re-rendered it on every change of
/// one of its chats: a message, a read mark, a presence. This view reads at most `count` keys, only when the group's rows,
/// the hidden chats or the peer of a chat it counted change, and updates only when a number does. Like the view, it
/// names a hole for the hole managers to fill (`ViewTracker.updateTrackedChatListHoles`).
final class MutableChatListTailCountsView: MutablePostboxView {
    let groupId: PeerGroupId
    private let count: Int
    fileprivate private(set) var entries = 0
    fileprivate private(set) var chats = 0
    /// The hole the tail view would name (`MutableChatListView.firstHole`): the lowest hole among its `count` rows, the
    /// row it trims to `earlierIndex` included.
    private(set) var hole: ChatListHole?
    /// The chats in the window: whether one is shown depends on its peer.
    private var windowPeerIds = Set<PeerId>()

    init(postbox: PostboxImpl, groupId: PeerGroupId, count: Int) {
        self.groupId = groupId
        self.count = max(1, count)
        let _ = self.reload(postbox: postbox)
    }

    /// Counts as the view would show: its window is the group's `count` top rows less the hidden chats (a hole stays, even
    /// one whose index names a hidden chat); when the group has that many, the lowest is the view's `earlierIndex`, not an
    /// entry. `ChatListView` then leaves out a channel whose associated peer is a user and keeps only the highest hole and
    /// what is above it.
    private func reload(postbox: PostboxImpl) -> Bool {
        let predicate: ((ChatListIntermediateEntry) -> Bool)?
        if postbox.hasHiddenChatIds {
            // As the view's `groupPredicate`: a hole always belongs, also one whose index names a hidden chat.
            predicate = { entry in
                if case .hole = entry {
                    return true
                }
                return !postbox.isChatHidden(peerId: entry.index.messageIndex.id.peerId)
            }
        } else {
            predicate = nil
        }
        var window = postbox.chatListTable.earlierEntries(groupId: self.groupId, index: nil, messageHistoryTable: postbox.messageHistoryTable, peerChatInterfaceStateTable: postbox.peerChatInterfaceStateTable, count: self.count, predicate: predicate)
        var hole: ChatListHole?
        for entry in window {
            if case let .hole(value) = entry {
                hole = value
            }
        }
        self.hole = hole
        if window.count >= self.count {
            window.removeLast()
        }

        var entries = 0
        var chats = 0
        var windowPeerIds = Set<PeerId>()
        for entry in window.reversed() {
            switch entry {
            case let .message(index, _):
                let peerId = index.messageIndex.id.peerId
                windowPeerIds.insert(peerId)
                if let peer = postbox.peerTable.get(peerId), peer.id.namespace._internalGetInt32Value() == 2, let associatedPeerId = peer.associatedPeerId, associatedPeerId.namespace._internalGetInt32Value() == 0 {
                    continue
                }
                entries += 1
                chats += 1
            case .hole:
                entries = 1
                chats = 0
            }
        }
        self.windowPeerIds = windowPeerIds

        if self.entries != entries || self.chats != chats {
            self.entries = entries
            self.chats = chats
            return true
        } else {
            return false
        }
    }

    func replay(postbox: PostboxImpl, transaction: PostboxTransaction) -> Bool {
        var reload = false
        if let operations = transaction.chatListOperations[self.groupId], !operations.isEmpty {
            reload = true
        } else if transaction.updatedHiddenPeerIds {
            reload = true
        } else if !transaction.currentUpdatedPeers.isEmpty {
            for peerId in self.windowPeerIds {
                if transaction.currentUpdatedPeers[peerId] != nil {
                    reload = true
                    break
                }
            }
        }
        if reload {
            return self.reload(postbox: postbox)
        } else {
            return false
        }
    }

    func refreshDueToExternalTransaction(postbox: PostboxImpl) -> Bool {
        return self.reload(postbox: postbox)
    }

    func immutableView() -> PostboxView {
        return ChatListTailCountsView(self)
    }
}

public final class ChatListTailCountsView: PostboxView {
    /// The tail view's `entries.count`: its chats, or a hole and the chats above it.
    public let entries: Int
    /// The chats among them (an `EngineChatList`'s `items.count` for the same view).
    public let chats: Int

    init(_ view: MutableChatListTailCountsView) {
        self.entries = view.entries
        self.chats = view.chats
    }
}
