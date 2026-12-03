import Foundation
import SwiftSignalKit

public enum ViewUpdateType: Equatable {
    case Initial
    case InitialUnread(MessageIndex)
    case Generic
    case FillHole
    case UpdateVisible
}

/// The case name of a view key, without its payload (peer ids and the like stay out of the slow-transaction log).
/// A case with a payload is named by its mirror's one child label, so the payload (sets of peer or message ids) is
/// never printed only to be cut off; a case without one prints as its bare name.
func postboxViewKeyKind(_ key: PostboxViewKey) -> String {
    if let label = Mirror(reflecting: key).children.first?.label {
        return label
    }
    return String(describing: key)
}

/// How many of the keys there are of each kind (`postboxViewKeyKind`).
func postboxViewKeyKindCounts<Keys: Sequence>(_ keys: Keys) -> [String: Int] where Keys.Element == PostboxViewKey {
    var counts: [String: Int] = [:]
    for key in keys {
        counts[postboxViewKeyKind(key), default: 0] += 1
    }
    return counts
}

/// "kind=count" pairs, the largest count first (ties by name). With a `limit`, only that many kinds are listed and
/// the rest are summed into "others".
func postboxViewKindCountsDescription(_ counts: [String: Int], prefix: String = "", limit: Int? = nil) -> String {
    let sorted = counts.sorted(by: { lhs, rhs in
        if lhs.value != rhs.value {
            return lhs.value > rhs.value
        }
        return lhs.key < rhs.key
    })
    var listed = sorted
    var others = 0
    if let limit, sorted.count > limit {
        listed = Array(sorted.prefix(max(0, limit)))
        others = sorted.dropFirst(max(0, limit)).reduce(0, { $0 + $1.value })
    }
    var parts = listed.map({ "\(prefix)\($0.key)=\($0.value)" })
    if others != 0 {
        parts.append("\(prefix)others=\(others)")
    }
    return parts.joined(separator: " ")
}

/// When a slow transaction also logs its live views (`ViewTracker.liveViewCountsDescription`). Listing them blocks
/// the Postbox queue right after the commit and the counts change slowly, so only a transaction of 100 ms or more
/// is described, at most once a minute. Times are `CFAbsoluteTime` seconds; a clock that went backwards does not
/// silence the log.
struct SlowTransactionLiveViewsLog: Equatable {
    static let minimumTransactionDuration: Double = 0.1
    static let minimumInterval: Double = 60.0

    private(set) var lastLogTime: Double?

    mutating func shouldLog(transactionDuration: Double, now: Double) -> Bool {
        if transactionDuration < SlowTransactionLiveViewsLog.minimumTransactionDuration {
            return false
        }
        if let lastLogTime = self.lastLogTime, now >= lastLogTime, now - lastLogTime < SlowTransactionLiveViewsLog.minimumInterval {
            return false
        }
        self.lastLogTime = now
        return true
    }
}

/// Nanogram: what the open views hold (`Transaction.openViewReferences`).
public struct PostboxOpenViewReferences: Equatable {
    /// The chats a message history view shows (a chat, its thread, a migrated group's predecessor), and the chats whose
    /// profile media counts or top message a view reads.
    public var peerIds: Set<PeerId>
    /// The messages a view asks for by id: a single message's, a set's, a group's (album) first message.
    public var messageIds: Set<MessageId>

    public init(peerIds: Set<PeerId>, messageIds: Set<MessageId>) {
        self.peerIds = peerIds
        self.messageIds = messageIds
    }
}

final class ViewTracker {
    private let queue: Queue
    
    private var chatListViews = Bag<(MutableChatListView, ValuePipe<(ChatListView, ViewUpdateType)>)>()
    private var messageHistoryViews = Bag<(MutableMessageHistoryView, ValuePipe<(MessageHistoryView, ViewUpdateType)>)>()
    private var contactPeerIdsViews = Bag<(MutableContactPeerIdsView, ValuePipe<ContactPeerIdsView>)>()
    
    private let messageHistoryHolesView = MutableMessageHistoryHolesView()
    private let messageHistoryHolesViewSubscribers = Bag<ValuePipe<MessageHistoryHolesView>>()
    
    private let externalMessageHistoryHolesView = MutableMessageHistoryExternalHolesView()
    private let externalMessageHistoryHolesViewSubscribers = Bag<ValuePipe<MessageHistoryExternalHolesView>>()
    
    private let chatListHolesView = MutableChatListHolesView()
    private let chatListHolesViewSubscribers = Bag<ValuePipe<ChatListHolesView>>()
    /// The tail counts views inside the combined views (by the combined view's index): they name a hole for the hole
    /// managers as a chat list view does (`updateTrackedChatListHoles`).
    private var chatListTailCountsViews: [Bag<(CombinedMutableView, ValuePipe<CombinedView>)>.Index: [MutableChatListTailCountsView]] = [:]
    /// Nanogram: the combined views holding a `.linkedChatsSummary` view (by the combined view's index), refreshed after
    /// another process's write as the tail counts' are (`refreshViewsDueToExternalTransaction`).
    private var linkedChatsSummaryViews = Set<Bag<(CombinedMutableView, ValuePipe<CombinedView>)>.Index>()
    
    private let forumTopicListHolesView = MutableForumTopicListHolesView()
    private let forumTopicListHolesViewSubscribers = Bag<ValuePipe<ForumTopicListHolesView>>()
    
    private var unsentMessageView: UnsentMessageHistoryView
    private let unsendMessageIdsViewSubscribers = Bag<ValuePipe<UnsentMessageIdsView>>()
    
    private var synchronizeReadStatesView: MutableSynchronizePeerReadStatesView
    private let synchronizePeerReadStatesViewSubscribers = Bag<ValuePipe<SynchronizePeerReadStatesView>>()
    
    private var peerViews = Bag<(MutablePeerView, ValuePipe<PeerView>)>()
    
    private var unreadMessageCountsViews = Bag<(MutableUnreadMessageCountsView, ValuePipe<UnreadMessageCountsView>)>()
    private var peerMergedOperationLogViews = Bag<(MutablePeerMergedOperationLogView, ValuePipe<PeerMergedOperationLogView>)>()
    
    private var timestampBasedMessageAttributesViews = Bag<(MutableTimestampBasedMessageAttributesView, ValuePipe<TimestampBasedMessageAttributesView>)>()
    
    private var combinedViews = Bag<(CombinedMutableView, ValuePipe<CombinedView>)>()
    
    private var postboxStateViews = Bag<(MutablePostboxStateView, ValuePipe<PostboxStateView>)>()
    private var messageViews = Bag<(MutableMessageView, ValuePipe<MessageView>)>()
    private var preferencesViews = Bag<(MutablePreferencesView, ValuePipe<PreferencesView>)>()
    private var multiplePeersViews = Bag<(MutableMultiplePeersView, ValuePipe<MultiplePeersView>)>()
    private var itemCollectionsViews = Bag<(MutableItemCollectionsView, ValuePipe<ItemCollectionsView>)>()
    private var failedMessageIdsViews = Bag<(MutableFailedMessageIdsView, ValuePipe<FailedMessageIdsView>)>()
    
    init(
        queue: Queue,
        unsentMessageIds: [MessageId],
        synchronizePeerReadStateOperations: [PeerId: PeerReadStateSynchronizationOperation]
    ) {
        self.queue = queue
        
        self.unsentMessageView = UnsentMessageHistoryView(ids: unsentMessageIds)
        self.synchronizeReadStatesView = MutableSynchronizePeerReadStatesView(operations: synchronizePeerReadStateOperations)
    }
    
    func addPostboxStateView(_ view: MutablePostboxStateView) -> (Bag<(MutablePostboxStateView, ValuePipe<PostboxStateView>)>.Index, Signal<PostboxStateView, NoError>) {
        let record = (view, ValuePipe<PostboxStateView>())
        let index = self.postboxStateViews.add(record)
        
        return (index, record.1.signal())
    }
    
    func removePostboxStateView(_ index: Bag<(MutablePostboxStateView, ValuePipe<PostboxStateView>)>.Index) {
        self.postboxStateViews.remove(index)
    }
    
    func addMessageHistoryView(_ view: MutableMessageHistoryView) -> (Bag<(MutableMessageHistoryView, ValuePipe<(MessageHistoryView, ViewUpdateType)>)>.Index, Signal<(MessageHistoryView, ViewUpdateType), NoError>) {
        let record = (view, ValuePipe<(MessageHistoryView, ViewUpdateType)>())
        
        let index: Bag<(MutableMessageHistoryView, ValuePipe<(MessageHistoryView, ViewUpdateType)>)>.Index
        index = self.messageHistoryViews.add(record)
        
        self.updateTrackedHoles()
        
        return (index, record.1.signal())
    }
    
    func removeMessageHistoryView(index: Bag<(MutableMessageHistoryView, ValuePipe<(MessageHistoryView, ViewUpdateType)>)>.Index) {
        #if DEBUG
        assert(self.messageHistoryViews.get(index) != nil)
        #endif
        self.messageHistoryViews.remove(index)
        
        self.updateTrackedHoles()
    }
    
    func addChatListView(_ view: MutableChatListView) -> (Bag<(MutableChatListView, ValuePipe<(ChatListView, ViewUpdateType)>)>.Index, Signal<(ChatListView, ViewUpdateType), NoError>) {
        let record = (view, ValuePipe<(ChatListView, ViewUpdateType)>())
        let index = self.chatListViews.add(record)
        
        self.updateTrackedChatListHoles()
        
        return (index, record.1.signal())
    }
    
    func removeChatListView(_ index: Bag<(MutableChatListView, ValuePipe<ChatListView>)>.Index) {
        self.chatListViews.remove(index)
        self.updateTrackedChatListHoles()
    }
    
    func addContactPeerIdsView(_ view: MutableContactPeerIdsView) -> (Bag<(MutableContactPeerIdsView, ValuePipe<ContactPeerIdsView>)>.Index, Signal<ContactPeerIdsView, NoError>) {
        let record = (view, ValuePipe<ContactPeerIdsView>())
        let index = self.contactPeerIdsViews.add(record)
        
        return (index, record.1.signal())
    }
    
    func removeContactPeerIdsView(_ index: Bag<(MutableContactPeerIdsView, ValuePipe<ContactPeerIdsView>)>.Index) {
        self.contactPeerIdsViews.remove(index)
    }
    
    func addPeerView(_ view: MutablePeerView) -> (Bag<(MutablePeerView, ValuePipe<PeerView>)>.Index, Signal<PeerView, NoError>) {
        let record = (view, ValuePipe<PeerView>())
        let index = self.peerViews.add(record)
        
        return (index, record.1.signal())
    }
    
    func removePeerView(_ index: Bag<(MutablePeerView, ValuePipe<Peer?>)>.Index) {
        self.peerViews.remove(index)
    }
    
    func addUnreadMessageCountsView(_ view: MutableUnreadMessageCountsView) -> (Bag<(MutableUnreadMessageCountsView, ValuePipe<UnreadMessageCountsView>)>.Index, Signal<UnreadMessageCountsView, NoError>) {
        let record = (view, ValuePipe<UnreadMessageCountsView>())
        let index = self.unreadMessageCountsViews.add(record)
        
        return (index, record.1.signal())
    }
    
    func removeUnreadMessageCountsView(_ index: Bag<(MutableUnreadMessageCountsView, ValuePipe<UnreadMessageCountsView>)>.Index) {
        self.unreadMessageCountsViews.remove(index)
    }
    
    func addPeerMergedOperationLogView(_ view: MutablePeerMergedOperationLogView) -> (Bag<(MutablePeerMergedOperationLogView, ValuePipe<PeerMergedOperationLogView>)>.Index, Signal<PeerMergedOperationLogView, NoError>) {
        let record = (view, ValuePipe<PeerMergedOperationLogView>())
        let index = self.peerMergedOperationLogViews.add(record)
        
        return (index, record.1.signal())
    }
    
    func removePeerMergedOperationLogView(_ index: Bag<(MutablePeerMergedOperationLogView, ValuePipe<PeerMergedOperationLogView>)>.Index) {
        self.peerMergedOperationLogViews.remove(index)
    }
    
    func addTimestampBasedMessageAttributesView(_ view: MutableTimestampBasedMessageAttributesView) -> (Bag<(MutableTimestampBasedMessageAttributesView, ValuePipe<TimestampBasedMessageAttributesView>)>.Index, Signal<TimestampBasedMessageAttributesView, NoError>) {
        let record = (view, ValuePipe<TimestampBasedMessageAttributesView>())
        let index = self.timestampBasedMessageAttributesViews.add(record)
        
        return (index, record.1.signal())
    }
    
    func removeTimestampBasedMessageAttributesView(_ index: Bag<(MutableTimestampBasedMessageAttributesView, ValuePipe<TimestampBasedMessageAttributesView>)>.Index) {
        self.timestampBasedMessageAttributesViews.remove(index)
    }
    
    func addMessageView(_ view: MutableMessageView) -> (Bag<(MutableMessageView, ValuePipe<MessageView>)>.Index, Signal<MessageView, NoError>) {
        let record = (view, ValuePipe<MessageView>())
        let index = self.messageViews.add(record)
        
        return (index, record.1.signal())
    }
    
    func removeMessageView(_ index: Bag<(MutableMessageView, ValuePipe<MessageView>)>.Index) {
        self.messageViews.remove(index)
    }
    
    func addPreferencesView(_ view: MutablePreferencesView) -> (Bag<(MutablePreferencesView, ValuePipe<PreferencesView>)>.Index, Signal<PreferencesView, NoError>) {
        let record = (view, ValuePipe<PreferencesView>())
        let index = self.preferencesViews.add(record)
        
        return (index, record.1.signal())
    }
    
    func removePreferencesView(_ index: Bag<(MutablePreferencesView, ValuePipe<PreferencesView>)>.Index) {
        self.preferencesViews.remove(index)
    }
    
    func addMultiplePeersView(_ view: MutableMultiplePeersView) -> (Bag<(MutableMultiplePeersView, ValuePipe<MultiplePeersView>)>.Index, Signal<MultiplePeersView, NoError>) {
        let record = (view, ValuePipe<MultiplePeersView>())
        let index = self.multiplePeersViews.add(record)
        
        return (index, record.1.signal())
    }
    
    func removeMultiplePeersView(_ index: Bag<(MutableMultiplePeersView, ValuePipe<MultiplePeersView>)>.Index) {
        self.multiplePeersViews.remove(index)
    }
    
    func addItemCollectionView(_ view: MutableItemCollectionsView) -> (Bag<(MutableItemCollectionsView, ValuePipe<ItemCollectionsView>)>.Index, Signal<ItemCollectionsView, NoError>) {
        let record = (view, ValuePipe<ItemCollectionsView>())
        let index = self.itemCollectionsViews.add(record)
        
        return (index, record.1.signal())
    }
    
    func removeItemCollectionView(_ index: Bag<(MutableItemCollectionsView, ValuePipe<ItemCollectionsView>)>.Index) {
        self.itemCollectionsViews.remove(index)
    }
    
    func addCombinedView(_ view: CombinedMutableView) -> (Bag<(CombinedMutableView, ValuePipe<CombinedView>)>.Index, Signal<CombinedView, NoError>) {
        let record = (view, ValuePipe<CombinedView>())
        let index = self.combinedViews.add(record)
        
        let tailCountsViews = view.views.values.compactMap { $0 as? MutableChatListTailCountsView }
        if !tailCountsViews.isEmpty {
            self.chatListTailCountsViews[index] = tailCountsViews
            self.updateTrackedChatListHoles()
        }
        if view.views.values.contains(where: { $0 is MutableLinkedChatsSummaryView }) {
            self.linkedChatsSummaryViews.insert(index)
        }
        
        // A topic-list view's hole is tracked at once: a saved-messages index view was not, so its list waited for the
        // next transaction that changed something (TelegramCore's M5c, L-9).
        if view.views.keys.contains(where: { key in
            switch key {
            case .messageHistoryThreadIndex, .savedMessagesIndex:
                return true
            default:
                return false
            }
        }) {
            self.updateTrackedForumTopicListHoles()
        }
        
        return (index, record.1.signal())
    }
    
    /// The live views per kind, for the log of a slow transaction (every one of them is updated by each transaction
    /// that touches what it shows). Combined views are counted by the kinds of their keys, each view's counted once
    /// (`CombinedMutableView.keyKindCounts`); the 8 largest kinds are listed. Diagnostic only.
    func liveViewCountsDescription() -> String {
        let counts: [(String, Int)] = [
            ("chatList", self.chatListViews.copyItems().count),
            ("messageHistory", self.messageHistoryViews.copyItems().count),
            ("contactPeerIds", self.contactPeerIdsViews.copyItems().count),
            ("peer", self.peerViews.copyItems().count),
            ("unreadMessageCounts", self.unreadMessageCountsViews.copyItems().count),
            ("peerMergedOperationLog", self.peerMergedOperationLogViews.copyItems().count),
            ("timestampBasedMessageAttributes", self.timestampBasedMessageAttributesViews.copyItems().count),
            ("combined", self.combinedViews.copyItems().count),
            ("postboxState", self.postboxStateViews.copyItems().count),
            ("message", self.messageViews.copyItems().count),
            ("preferences", self.preferencesViews.copyItems().count),
            ("multiplePeers", self.multiplePeersViews.copyItems().count),
            ("itemCollections", self.itemCollectionsViews.copyItems().count),
            ("failedMessageIds", self.failedMessageIdsViews.copyItems().count)
        ]
        var combinedKeyKinds: [String: Int] = [:]
        for (view, _) in self.combinedViews.copyItems() {
            combinedKeyKinds.merge(view.keyKindCounts, uniquingKeysWith: +)
        }
        let viewCounts = counts.filter({ $0.1 != 0 }).map({ "\($0.0)=\($0.1)" }).joined(separator: " ")
        let combinedCounts = postboxViewKindCountsDescription(combinedKeyKinds, prefix: "combined.", limit: 8)
        return combinedCounts.isEmpty ? viewCounts : viewCounts + " " + combinedCounts
    }
    
    func removeCombinedView(_ index: Bag<(CombinedMutableView, ValuePipe<CombinedView>)>.Index) {
        let showedTopicList = self.combinedViews.get(index)?.0.views.keys.contains(where: { key in
            switch key {
            case .messageHistoryThreadIndex, .savedMessagesIndex:
                return true
            default:
                return false
            }
        }) ?? false
        self.combinedViews.remove(index)
        if self.chatListTailCountsViews.removeValue(forKey: index) != nil {
            self.updateTrackedChatListHoles()
        }
        self.linkedChatsSummaryViews.remove(index)
        // A closed topic list's hole leaves the tracked holes at once, as an opened one's enters them (addCombinedView):
        // it stayed until the next transaction that changed something, so a list opened again soon after found its hole
        // still tracked, nothing new was shown, and after a permanent answer it was never asked once more (D4's "a later
        // open may retry once", TopicListFixesTests).
        if showedTopicList {
            self.updateTrackedForumTopicListHoles()
        }
    }

    /// Nanogram: the chats and messages the open views hold, for a cleanup that must leave alone what is shown: the
    /// message history views (standalone or in a combined view), the single-message views, and the combined views' keys
    /// that name messages (`.messages`, `.messageGroup`) or a chat's history (`.historyView`, `.historyTagInfo`,
    /// `.historyTagSummaryView`, `.topChatMessage`, and `.linkedChatsSummary`'s linked chats). Postbox queue only.
    func openViewReferences() -> PostboxOpenViewReferences {
        var result = PostboxOpenViewReferences(peerIds: [], messageIds: [])
        func addHistory(_ view: MutableMessageHistoryView) {
            switch view.peerIds {
            case let .single(peerId, _):
                result.peerIds.insert(peerId)
            case let .associated(peerId, associatedId):
                result.peerIds.insert(peerId)
                if let associatedId {
                    result.peerIds.insert(associatedId.peerId)
                }
            case let .external(input):
                switch input.content {
                case let .messages(indices, _, _):
                    for index in indices {
                        result.peerIds.insert(index.id.peerId)
                    }
                case let .thread(peerId, _, _):
                    result.peerIds.insert(peerId)
                }
            }
        }
        for (view, _) in self.messageHistoryViews.copyItems() {
            addHistory(view)
        }
        for (view, _) in self.messageViews.copyItems() {
            result.messageIds.insert(view.messageId)
        }
        for (combined, _) in self.combinedViews.copyItems() {
            for (key, view) in combined.views {
                if let history = view as? MutableMessageHistoryView {
                    addHistory(history)
                }
                switch key {
                case let .messages(ids):
                    result.messageIds.formUnion(ids)
                case let .messageGroup(id):
                    result.messageIds.insert(id)
                case let .historyView(historyView):
                    result.peerIds.insert(historyView.peerId)
                case let .historyTagInfo(peerId, _):
                    result.peerIds.insert(peerId)
                case let .historyTagSummaryView(_, peerId, _, _, _):
                    result.peerIds.insert(peerId)
                case let .topChatMessage(peerIds):
                    result.peerIds.formUnion(peerIds)
                case .linkedChatsSummary:
                    // Its top messages come from the linked chats, as a top chat message view's over them.
                    if let view = view as? MutableLinkedChatsSummaryView {
                        result.peerIds.formUnion(view.linkedPeerIds)
                    }
                default:
                    break
                }
            }
        }
        return result
    }
    
    func refreshViewsDueToExternalTransaction(postbox: PostboxImpl, currentTransaction: Transaction, fetchUnsentMessageIds: () -> [MessageId], fetchSynchronizePeerReadStateOperations: () -> [PeerId: PeerReadStateSynchronizationOperation]) {
        var updateTrackedHoles = false
        
        for (mutableView, pipe) in self.messageHistoryViews.copyItems() {
            if mutableView.refreshDueToExternalTransaction(postbox: postbox) {
                pipe.putNext((MessageHistoryView(mutableView), .Generic))
                
                updateTrackedHoles = true
            }
        }
        
        for (mutableView, pipe) in self.chatListViews.copyItems() {
            if mutableView.refreshDueToExternalTransaction(postbox: postbox, currentTransaction: currentTransaction) {
                mutableView.render(postbox: postbox)
                pipe.putNext((ChatListView(mutableView), .Generic))
            }
        }
        
        // The tail counts replaced chat list views, which are refreshed above; they live in combined views, which are not
        // otherwise, so after another process's write (the share extension adding a chat) they kept the old count until a
        // transaction here changed the group's rows. The hole they name is named again.
        // A collapsed community's summary (`.linkedChatsSummary`) stands in for views the chat list made again on each of
        // its updates, which read what another process wrote; kept, it reads it here. After the chat list views, so a list
        // that changed has sent its update first.
        let hasTailCounts = !self.chatListTailCountsViews.isEmpty
        if hasTailCounts || !self.linkedChatsSummaryViews.isEmpty {
            let indices = Set(self.chatListTailCountsViews.keys).union(self.linkedChatsSummaryViews)
            for (index, _) in self.combinedViews.copyItemsWithIndices() where indices.contains(index) {
                // Looked up again: a value sent above can have closed a view further on.
                if let record = self.combinedViews.get(index), record.0.refreshDueToExternalTransaction(postbox: postbox) {
                    record.1.putNext(record.0.immutableView())
                }
            }
            if hasTailCounts {
                self.updateTrackedChatListHoles()
            }
        }
        
        if updateTrackedHoles {
            self.updateTrackedHoles()
        }
        
        if self.unsentMessageView.refreshDueToExternalTransaction(fetchUnsentMessageIds: fetchUnsentMessageIds) {
            self.unsentViewUpdated()
        }
        
        if self.synchronizeReadStatesView.refreshDueToExternalTransaction(fetchSynchronizePeerReadStateOperations: fetchSynchronizePeerReadStateOperations) {
            self.synchronizeReadStateViewUpdated()
        }
        
        for (mutableView, pipe) in self.peerViews.copyItems() {
            if mutableView.reset(postbox: postbox) {
                pipe.putNext(PeerView(mutableView))
            }
        }
    }
    
    func updateViews(postbox: PostboxImpl, currentTransaction: Transaction, transaction: PostboxTransaction) {
        var updateTrackedHoles = false
        
        if let currentUpdatedState = transaction.currentUpdatedState {
            for (mutableView, pipe) in self.postboxStateViews.copyItems() {
                if mutableView.replay(updatedState: currentUpdatedState) {
                    pipe.putNext(PostboxStateView(mutableView))
                }
            }
        }
        
        for (mutableView, pipe) in self.messageHistoryViews.copyItems() {
            var updated = false
            
            let previousPeerIds = mutableView.peerIds
        
            if mutableView.replay(postbox: postbox, transaction: transaction) {
                updated = true
            }
            
            var updateType: ViewUpdateType = .Generic
            switch mutableView.peerIds {
                case let .single(peerId, threadId):
                    for key in transaction.currentPeerHoleOperations.keys {
                        if key.peerId == peerId && key.threadId == threadId {
                            updateType = .FillHole
                            break
                        }
                    }
                case .associated:
                    var ids = Set<PeerId>()
                    switch mutableView.peerIds {
                        case .single, .external:
                            assertionFailure()
                        case let .associated(mainPeerId, associatedId):
                            ids.insert(mainPeerId)
                            if let associatedId = associatedId {
                                ids.insert(associatedId.peerId)
                            }
                    }
                    
                    if !ids.isEmpty {
                        for key in transaction.currentPeerHoleOperations.keys {
                            if ids.contains(key.peerId) {
                                updateType = .FillHole
                                break
                            }
                        }
                    }
                case .external:
                    break
            }
            
            mutableView.updatePeerIds(transaction: transaction)
            if mutableView.peerIds != previousPeerIds {
                updateType = .UpdateVisible
                
                let _ = mutableView.refreshDueToExternalTransaction(postbox: postbox)
                updated = true
            }
        
            if updated {
                updateTrackedHoles = true
                pipe.putNext((MessageHistoryView(mutableView), updateType))
            }
        }
        
        for (mutableView, pipe) in self.messageViews.copyItems() {
            let operations = transaction.currentOperationsByPeerId[mutableView.messageId.peerId]
            if operations != nil || !transaction.updatedMedia.isEmpty || !transaction.currentUpdatedCachedPeerData.isEmpty {
                if mutableView.replay(postbox: postbox, operations: operations ?? [], updatedMedia: transaction.updatedMedia) {
                    pipe.putNext(MessageView(mutableView))
                }
            }
        }
        
        for (mutableView, pipe) in self.chatListViews.copyItems() {
            let context = MutableChatListViewReplayContext()
            if mutableView.replay(postbox: postbox, currentTransaction: currentTransaction, operations: transaction.chatListOperations, updatedPeerNotificationSettings: transaction.currentUpdatedPeerNotificationSettings, updatedPeers: transaction.currentUpdatedPeers, updatedPeerPresences: transaction.currentUpdatedPeerPresences, transaction: transaction, context: context) {
                mutableView.complete(postbox: postbox, context: context)
                mutableView.render(postbox: postbox)
                pipe.putNext((ChatListView(mutableView), .Generic))
            }
        }
        
        if self.unsentMessageView.replay(transaction.unsentMessageOperations) {
            self.unsentViewUpdated()
        }
        
        if self.synchronizeReadStatesView.replay(transaction.updatedSynchronizePeerReadStateOperations) {
            self.synchronizeReadStateViewUpdated()
        }
        
        for (view, pipe) in self.unreadMessageCountsViews.copyItems() {
            if view.replay(postbox: postbox, transaction: transaction) {
                pipe.putNext(UnreadMessageCountsView(view))
            }
        }
        
        if let replaceContactPeerIds = transaction.replaceContactPeerIds {
            for (mutableView, pipe) in self.contactPeerIdsViews.copyItems() {
                if mutableView.replay(updateRemoteTotalCount: transaction.replaceRemoteContactCount, replace: replaceContactPeerIds) {
                    pipe.putNext(ContactPeerIdsView(mutableView))
                }
            }
        }
        
        for (mutableView, pipe) in self.peerViews.copyItems() {
            if mutableView.replay(postbox: postbox, transaction: transaction) {
                pipe.putNext(PeerView(mutableView))
            }
        }
        
        for (mutableView, pipe) in self.peerMergedOperationLogViews.copyItems() {
            if mutableView.replay(postbox: postbox, operations: transaction.currentPeerMergedOperationLogOperations) {
                pipe.putNext(PeerMergedOperationLogView(mutableView))
            }
        }
        
        for (mutableView, pipe) in self.timestampBasedMessageAttributesViews.copyItems() {
            if mutableView.replay(postbox: postbox, operations: transaction.currentTimestampBasedMessageAttributesOperations) {
                pipe.putNext(TimestampBasedMessageAttributesView(mutableView))
            }
        }
        
        for (mutableView, pipe) in self.preferencesViews.copyItems() {
            if mutableView.replay(postbox: postbox, transaction: transaction) {
                pipe.putNext(PreferencesView(mutableView))
            }
        }
        
        for (mutableView, pipe) in self.multiplePeersViews.copyItems() {
            if mutableView.replay(updatedPeers: transaction.currentUpdatedPeers, updatedPeerPresences: transaction.currentUpdatedPeerPresences) {
                pipe.putNext(MultiplePeersView(mutableView))
            }
        }
        
        for (mutableView, pipe) in self.itemCollectionsViews.copyItems() {
            if mutableView.replay(postbox: postbox, transaction: transaction) {
                pipe.putNext(ItemCollectionsView(mutableView))
            }
        }
        
        for (mutableView, pipe) in self.combinedViews.copyItems() {
            let result = mutableView.replay(postbox: postbox, transaction: transaction)
            
            if result.updated {
                pipe.putNext(mutableView.immutableView())
            }
            if result.updateTrackedHoles {
                updateTrackedHoles = true
            }
        }
        
        for (view, pipe) in self.failedMessageIdsViews.copyItems() {
            if view.replay(postbox: postbox, transaction: transaction) {
                pipe.putNext(view.immutableView())
            }
        }
        
        if updateTrackedHoles {
            self.updateTrackedHoles()
        }
        
        // After the combined views: a tail counts view names a hole as a chat list view does.
        self.updateTrackedChatListHoles()
        self.updateTrackedForumTopicListHoles()
    }
    
    private func updateTrackedChatListHoles() {
        var firstHoles = Set<ChatListHolesEntry>()
        
        for (view, _) in self.chatListViews.copyItems() {
            if let hole = view.firstHole() {
                firstHoles.insert(ChatListHolesEntry(groupId: hole.0, hole: hole.1))
            }
        }
        for (_, views) in self.chatListTailCountsViews {
            for view in views {
                if let hole = view.hole {
                    firstHoles.insert(ChatListHolesEntry(groupId: view.groupId, hole: hole))
                }
            }
        }
    
        if self.chatListHolesView.update(holes: firstHoles) {
            for pipe in self.chatListHolesViewSubscribers.copyItems() {
                pipe.putNext(ChatListHolesView(self.chatListHolesView))
            }
        }
    }
    
    private func updateTrackedForumTopicListHoles() {
        var firstHoles = Set<ForumTopicListHolesEntry>()
        
        for (views) in self.combinedViews.copyItems() {
            for (key, view) in views.0.views {
                if case .messageHistoryThreadIndex = key, let view = view as? MutableMessageHistoryThreadIndexView {
                    if let hole = view.topHole() {
                        firstHoles.insert(hole)
                    }
                } else if case .savedMessagesIndex = key, let view = view as? MutableMessageHistorySavedMessagesIndexView {
                    if let hole = view.topHole() {
                        firstHoles.insert(hole)
                    }
                }
            }
        }
    
        if self.forumTopicListHolesView.update(holes: firstHoles) {
            for pipe in self.forumTopicListHolesViewSubscribers.copyItems() {
                pipe.putNext(ForumTopicListHolesView(self.forumTopicListHolesView))
            }
        }
    }
    
    private func updateTrackedHoles() {
        var firstHolesAndTags = Set<MessageHistoryHolesViewEntry>()
        for (view, _) in self.messageHistoryViews.copyItems() {
            if let (hole, direction, count, userId) = view.firstHole() {
                let space: MessageHistoryHoleOperationSpace
                if let tag = view.tag {
                    switch tag {
                    case let .tag(value):
                        space = .tag(value)
                    case let .customTag(value, regularTag):
                        space = .customTag(value, regularTag)
                    }
                } else {
                    space = .everywhere
                }
                firstHolesAndTags.insert(MessageHistoryHolesViewEntry(hole: hole, direction: direction, space: space, count: count, userId: userId))
            }
        }
        for (view, _) in self.combinedViews.copyItems() {
            for (_, subview) in view.views {
                if let subview = subview as? MutableMessageHistoryView {
                    if let (hole, direction, count, userId) = subview.firstHole() {
                        let space: MessageHistoryHoleOperationSpace
                        if let tag = subview.tag {
                            switch tag {
                            case let .tag(value):
                                space = .tag(value)
                            case let .customTag(value, regularTag):
                                space = .customTag(value, regularTag)
                            }
                        } else {
                            space = .everywhere
                        }
                        firstHolesAndTags.insert(MessageHistoryHolesViewEntry(hole: hole, direction: direction, space: space, count: count, userId: userId))
                    }
                }
            }
        }
        
        if self.messageHistoryHolesView.update(firstHolesAndTags) {
            for subscriber in self.messageHistoryHolesViewSubscribers.copyItems() {
                subscriber.putNext(MessageHistoryHolesView(self.messageHistoryHolesView))
            }
        }
    }
    
    private func unsentViewUpdated() {
        for subscriber in self.unsendMessageIdsViewSubscribers.copyItems() {
            subscriber.putNext(UnsentMessageIdsView(self.unsentMessageView.ids))
        }
    }
    
    private func synchronizeReadStateViewUpdated() {
        for subscriber in self.synchronizePeerReadStatesViewSubscribers.copyItems() {
            subscriber.putNext(SynchronizePeerReadStatesView(self.synchronizeReadStatesView))
        }
    }
    
    func messageHistoryHolesViewSignal() -> Signal<MessageHistoryHolesView, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.queue.async {
                subscriber.putNext(MessageHistoryHolesView(self.messageHistoryHolesView))
                
                let pipe = ValuePipe<MessageHistoryHolesView>()
                let index = self.messageHistoryHolesViewSubscribers.add(pipe)
                
                let pipeDisposable = pipe.signal().start(next: { view in
                    subscriber.putNext(view)
                })
                
                disposable.set(ActionDisposable {
                    self.queue.async {
                        pipeDisposable.dispose()
                        self.messageHistoryHolesViewSubscribers.remove(index)
                    }
                })
            }
            return disposable
        }
    }
    
    func chatListHolesViewSignal() -> Signal<ChatListHolesView, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.queue.async {
                subscriber.putNext(ChatListHolesView(self.chatListHolesView))
                
                let pipe = ValuePipe<ChatListHolesView>()
                let index = self.chatListHolesViewSubscribers.add(pipe)
                
                let pipeDisposable = pipe.signal().start(next: { view in
                    subscriber.putNext(view)
                })
                
                disposable.set(ActionDisposable {
                    self.queue.async {
                        pipeDisposable.dispose()
                        self.chatListHolesViewSubscribers.remove(index)
                    }
                })
            }
            return disposable
        }
    }
    
    func forumTopicListHolesViewSignal() -> Signal<ForumTopicListHolesView, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.queue.async {
                subscriber.putNext(ForumTopicListHolesView(self.forumTopicListHolesView))
                
                let pipe = ValuePipe<ForumTopicListHolesView>()
                let index = self.forumTopicListHolesViewSubscribers.add(pipe)
                
                let pipeDisposable = pipe.signal().start(next: { view in
                    subscriber.putNext(view)
                })
                
                disposable.set(ActionDisposable {
                    self.queue.async {
                        pipeDisposable.dispose()
                        self.forumTopicListHolesViewSubscribers.remove(index)
                    }
                })
            }
            return disposable
        }
    }
    
    func unsentMessageIdsViewSignal() -> Signal<UnsentMessageIdsView, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.queue.async {
                postboxLog("unsentMessageIdsViewSignal started with \(self.unsentMessageView.ids)")
                subscriber.putNext(UnsentMessageIdsView(self.unsentMessageView.ids))
                
                let pipe = ValuePipe<UnsentMessageIdsView>()
                let index = self.unsendMessageIdsViewSubscribers.add(pipe)
                
                let pipeDisposable = pipe.signal().start(next: { view in
                    subscriber.putNext(view)
                })
                
                disposable.set(ActionDisposable {
                    self.queue.async {
                        pipeDisposable.dispose()
                        self.unsendMessageIdsViewSubscribers.remove(index)
                    }
                })
            }
            return disposable
        }
    }
    
    func synchronizePeerReadStatesViewSignal() -> Signal<SynchronizePeerReadStatesView, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.queue.async {
                subscriber.putNext(SynchronizePeerReadStatesView(self.synchronizeReadStatesView))
                
                let pipe = ValuePipe<SynchronizePeerReadStatesView>()
                let index = self.synchronizePeerReadStatesViewSubscribers.add(pipe)
                
                let pipeDisposable = pipe.signal().start(next: { view in
                    subscriber.putNext(view)
                })
                
                disposable.set(ActionDisposable {
                    self.queue.async {
                        pipeDisposable.dispose()
                        self.synchronizePeerReadStatesViewSubscribers.remove(index)
                    }
                })
            }
            return disposable
        }
    }
    
    func addFailedMessageIdsView(_ view: MutableFailedMessageIdsView) -> (Bag<(MutableFailedMessageIdsView, ValuePipe<FailedMessageIdsView>)>.Index, Signal<FailedMessageIdsView, NoError>) {
        let record = (view, ValuePipe<FailedMessageIdsView>())
        let index = self.failedMessageIdsViews.add(record)
        
        return (index, record.1.signal())
    }
    
    func removeFailedMessageIdsView(_ index: Bag<(MutableFailedMessageIdsView, ValuePipe<PeerId?>)>.Index) {
        self.failedMessageIdsViews.remove(index)
    }
    
    
}
