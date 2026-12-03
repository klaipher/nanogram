import Foundation
import SwiftSignalKit

/// Nanogram: what a collapsed community's chat list row reads, as one view (`PostboxViewKey.linkedChatsSummary`).
///
/// For each requested peer: the peer, its cached data (the identity peer's, as a peer view reads it), the chats that cached
/// data names (`CachedPeerData.peerIds`, the peer itself left out), and the newest of those chats' top messages. For every
/// such chat with one, its read state as an unread counts view reads it (`.peer(id:handleThreads: true)`).
///
/// It stands in for the three views the chat list made again on every update of the list (a peer view per community, a
/// top chat message view and an unread counts view over the linked chats): every value is read from the store as those
/// views' inits read it, so a value equals what the three views made at that moment show (the top message is the one the
/// top chat message view holds that has the highest index, rendered the same way, without rendering the others). The
/// view reads everything again when a transaction changes what one of those views followed: the peer or its cached data,
/// a history operation in a linked chat, or what a linked chat's read state is made of (the unread counts view's own
/// test). It does not follow what they did not follow either (a rename of a message's author, a media update). Another
/// process's write reads everything again (`ViewTracker.refreshViewsDueToExternalTransaction`), where those views kept
/// what they had. See `Postbox.linkedChatsSummaries(pairedWith:peerIds:value:)` for how a list update gets a value read
/// after it.
public final class LinkedChatsSummaryView: PostboxView {
    public struct Entry {
        public let peer: Peer?
        public let cachedData: CachedPeerData?
        /// The chats `cachedData` names, the peer itself left out; empty without cached data.
        public let linkedPeerIds: Set<PeerId>
        /// The top message (`ChatListIndexTable`'s, as `TopChatMessageView` reads it) with the highest stored index among
        /// the linked chats; nil when none has one.
        public let topMessage: Message?
    }

    /// One per requested peer.
    public let entries: [PeerId: Entry]
    /// The linked chats' read states (`UnreadMessageCountsItem.peer(id:handleThreads: true)`), for those that have one.
    public let readStates: [PeerId: CombinedPeerReadState]

    init(entries: [PeerId: Entry], readStates: [PeerId: CombinedPeerReadState]) {
        self.entries = entries
        self.readStates = readStates
    }
}

/// The peer whose cached data a peer view of `peerId` reads (`MutablePeerView.contactPeerId`).
private func linkedChatsSummaryCachedDataPeerId(peerId: PeerId, peer: Peer?) -> PeerId {
    if let peer, let associatedPeerId = peer.associatedPeerId, peer.associatedPeerOverridesIdentity {
        return associatedPeerId
    } else {
        return peerId
    }
}

/// Reads a `LinkedChatsSummaryView` from the store as it is now (Postbox queue, inside a transaction or a view update).
///
/// `knownStoredTopIndices` are linked chats' stored top indices read before, still valid (`MutableLinkedChatsSummaryView`
/// drops a chat's on any history operation of that chat): the message a chat's list index names, and where it is stored,
/// change only with its history. The result gives every linked chat's, for the next read.
func readLinkedChatsSummaryView(postbox: PostboxImpl, peerIds: [PeerId], knownStoredTopIndices: [PeerId: MessageIndex?] = [:]) -> (view: LinkedChatsSummaryView, storedTopIndices: [PeerId: MessageIndex?]) {
    var entries: [PeerId: LinkedChatsSummaryView.Entry] = [:]
    var readStates: [PeerId: CombinedPeerReadState] = [:]
    // Per linked chat: the stored index of the message its chat list index names (`getMessage(id)` looks it up by id,
    // and the message it renders has that index), or nil when there is none.
    var storedTopIndices: [PeerId: MessageIndex?] = [:]
    var renderedMessages: [MessageIndex: Message] = [:]

    for peerId in peerIds {
        if entries[peerId] != nil {
            continue
        }
        let peer = postbox.peerTable.get(peerId)
        let cachedData = postbox.cachedPeerDataTable.get(linkedChatsSummaryCachedDataPeerId(peerId: peerId, peer: peer))
        var linkedPeerIds = cachedData?.peerIds ?? Set()
        linkedPeerIds.remove(peerId)

        var candidates: [MessageIndex] = []
        for linkedPeerId in linkedPeerIds {
            let storedIndex: MessageIndex?
            if let cached = storedTopIndices[linkedPeerId] {
                storedIndex = cached
            } else {
                if let known = knownStoredTopIndices[linkedPeerId] {
                    storedIndex = known
                } else if let topMessageIndex = postbox.chatListIndexTable.get(peerId: linkedPeerId).topMessageIndex {
                    storedIndex = postbox.messageHistoryIndexTable.getIndex(topMessageIndex.id)
                } else {
                    storedIndex = nil
                }
                storedTopIndices[linkedPeerId] = storedIndex
                // Read every time (cached tables): what it is made of changes in more ways than the history.
                if let state = peerCombinedReadState(postbox: postbox, peerId: linkedPeerId, handleThreads: true) {
                    readStates[linkedPeerId] = state
                }
            }
            if let storedIndex {
                candidates.append(storedIndex)
            }
        }
        // The top chat message view holds, per chat, `getMessage(id)`: nil when the history has no message there. The
        // newest of those is the newest candidate whose message is there; only that one is rendered.
        candidates.sort(by: >)
        var topMessage: Message?
        for index in candidates {
            if let rendered = renderedMessages[index] {
                topMessage = rendered
                break
            }
            if let message = postbox.messageHistoryTable.getMessage(index) {
                let rendered = postbox.renderIntermediateMessage(message)
                renderedMessages[index] = rendered
                topMessage = rendered
                break
            }
        }

        entries[peerId] = LinkedChatsSummaryView.Entry(peer: peer, cachedData: cachedData, linkedPeerIds: linkedPeerIds, topMessage: topMessage)
    }
    return (LinkedChatsSummaryView(entries: entries, readStates: readStates), storedTopIndices)
}

final class MutableLinkedChatsSummaryView: MutablePostboxView {
    private let peerIds: [PeerId]
    private var value: LinkedChatsSummaryView
    private var storedTopIndices: [PeerId: MessageIndex?]

    init(postbox: PostboxImpl, peerIds: [PeerId]) {
        self.peerIds = peerIds
        (self.value, self.storedTopIndices) = readLinkedChatsSummaryView(postbox: postbox, peerIds: peerIds)
    }

    /// Whether `transaction` touched what the three views this one stands in for followed (see `LinkedChatsSummaryView`).
    private func mayHaveChanged(postbox: PostboxImpl, transaction: PostboxTransaction) -> Bool {
        for (peerId, entry) in self.value.entries {
            if transaction.currentUpdatedPeers[peerId] != nil {
                return true
            }
            if !transaction.currentUpdatedCachedPeerData.isEmpty && transaction.currentUpdatedCachedPeerData[linkedChatsSummaryCachedDataPeerId(peerId: peerId, peer: entry.peer)] != nil {
                return true
            }
        }
        for entry in self.value.entries.values {
            for linkedPeerId in entry.linkedPeerIds {
                // `MutableTopChatMessageView.replay`.
                if transaction.currentOperationsByPeerId[linkedPeerId] != nil {
                    return true
                }
                // `MutableUnreadMessageCountsView.replay`.
                if peerCombinedReadStateMayHaveChanged(postbox: postbox, peerId: linkedPeerId, handleThreads: true, transaction: transaction) {
                    return true
                }
            }
        }
        return false
    }

    func replay(postbox: PostboxImpl, transaction: PostboxTransaction) -> Bool {
        if self.mayHaveChanged(postbox: postbox, transaction: transaction) {
            var known = self.storedTopIndices
            if !transaction.currentOperationsByPeerId.isEmpty {
                for peerId in transaction.currentOperationsByPeerId.keys {
                    known.removeValue(forKey: peerId)
                }
            }
            (self.value, self.storedTopIndices) = readLinkedChatsSummaryView(postbox: postbox, peerIds: self.peerIds, knownStoredTopIndices: known)
            return true
        }
        return false
    }

    /// Everything is read again: another process can have changed any of it, and the tables' caches were dropped.
    func refreshDueToExternalTransaction(postbox: PostboxImpl) -> Bool {
        (self.value, self.storedTopIndices) = readLinkedChatsSummaryView(postbox: postbox, peerIds: self.peerIds)
        return true
    }

    func immutableView() -> PostboxView {
        return self.value
    }

    /// Every peer's linked chats, as the top chat message view it stands in for named them (`ViewTracker.openViewReferences`).
    var linkedPeerIds: Set<PeerId> {
        var result = Set<PeerId>()
        for entry in self.value.entries.values {
            result.formUnion(entry.linkedPeerIds)
        }
        return result
    }
}

/// A list update with the linked chats' summary read for it (`Postbox.linkedChatsSummaries(pairedWith:peerIds:value:)`).
public struct LinkedChatsSummaryUpdate<Update, Value> {
    public let update: Update
    /// Nil when the update names no peers.
    public let value: Value?
    /// The first value for `update` (it carries the update's own type and scroll position); later ones come from changes
    /// of the summary while the list stays the same.
    public let isFirst: Bool
}

/// The state of one `linkedChatsSummaryPairing` subscription. Every event arrives on the Postbox queue (the list views', the
/// summary view's and the transaction's values are all sent there); a recursive lock keeps the state and the order of the
/// outputs whatever the thread.
private final class LinkedChatsSummaryPairingState<Update, Value: Equatable> {
    let lock = NSRecursiveLock()
    var isDisposed = false
    /// Bumped by every update: a read requested for an older one is dropped.
    var generation = 0
    var currentUpdate: Update?
    var currentPeerIds: [PeerId]?
    /// A read for the current update is on its way; the summary view's values are not shown until it arrives.
    var isWaitingForRead = false
    var lastValue: Value?
    var liveDisposable: Disposable?
    var readDisposable: Disposable?
}

/// The peers an update names, in the summary view's key: each once, sorted (the summary does not depend on their order, so
/// a list that only reorders them keeps its view).
private func linkedChatsSummaryKeyPeerIds(_ peerIds: [PeerId]) -> [PeerId] {
    return Array(Set(peerIds)).sorted()
}

/// `Postbox.linkedChatsSummaries(pairedWith:peerIds:value:)` with the view and the read injectable (tests count them).
func linkedChatsSummaryPairing<Update, Value: Equatable>(
    updates: Signal<Update, NoError>,
    peerIds: @escaping (Update) -> [PeerId],
    value: @escaping (LinkedChatsSummaryView) -> Value,
    live: @escaping ([PeerId]) -> Signal<LinkedChatsSummaryView, NoError>,
    read: @escaping ([PeerId]) -> Signal<LinkedChatsSummaryView, NoError>
) -> Signal<LinkedChatsSummaryUpdate<Update, Value>, NoError> {
    return Signal { subscriber in
        let state = LinkedChatsSummaryPairingState<Update, Value>()

        let updatesDisposable = updates.start(next: { update in
            state.lock.lock()
            defer {
                state.lock.unlock()
            }
            if state.isDisposed {
                return
            }
            state.generation += 1
            state.currentUpdate = update
            let keyPeerIds = linkedChatsSummaryKeyPeerIds(peerIds(update))
            if keyPeerIds.isEmpty {
                // As `mapToSignal` to `.single`: at once, and nothing of an earlier update's summary stays.
                state.liveDisposable?.dispose()
                state.liveDisposable = nil
                state.readDisposable?.dispose()
                state.readDisposable = nil
                state.currentPeerIds = nil
                state.isWaitingForRead = false
                state.lastValue = nil
                subscriber.putNext(LinkedChatsSummaryUpdate(update: update, value: nil, isFirst: true))
                return
            }

            if state.currentPeerIds != keyPeerIds {
                state.liveDisposable?.dispose()
                state.currentPeerIds = keyPeerIds
                state.liveDisposable = live(keyPeerIds).start(next: { view in
                    state.lock.lock()
                    defer {
                        state.lock.unlock()
                    }
                    // A later view's value, a read's result not out yet, or a value equal to the one shown: nothing to send.
                    if state.isDisposed || state.isWaitingForRead || state.currentPeerIds != keyPeerIds {
                        return
                    }
                    guard let currentUpdate = state.currentUpdate else {
                        return
                    }
                    let mapped = value(view)
                    if mapped == state.lastValue {
                        return
                    }
                    state.lastValue = mapped
                    subscriber.putNext(LinkedChatsSummaryUpdate(update: currentUpdate, value: mapped, isFirst: false))
                })
            }

            // The value shown with this update is read in a transaction of its own, which runs after the one that sent the
            // update: it sees that transaction's writes (the summary view is replayed only after the chat list views), and
            // its start notices another process's writes first, as the views made for every update did.
            state.readDisposable?.dispose()
            state.isWaitingForRead = true
            let generation = state.generation
            state.readDisposable = read(keyPeerIds).start(next: { view in
                state.lock.lock()
                defer {
                    state.lock.unlock()
                }
                if state.isDisposed || state.generation != generation || !state.isWaitingForRead {
                    return
                }
                guard let currentUpdate = state.currentUpdate else {
                    return
                }
                let mapped = value(view)
                state.isWaitingForRead = false
                state.lastValue = mapped
                subscriber.putNext(LinkedChatsSummaryUpdate(update: currentUpdate, value: mapped, isFirst: true))
            })
        }, completed: {
            // As `mapToSignal`: the output completes with the list only when no summary is followed.
            state.lock.lock()
            let completes = !state.isDisposed && state.currentPeerIds == nil
            state.lock.unlock()
            if completes {
                subscriber.putCompletion()
            }
        })

        return ActionDisposable {
            state.lock.lock()
            state.isDisposed = true
            let liveDisposable = state.liveDisposable
            let readDisposable = state.readDisposable
            state.liveDisposable = nil
            state.readDisposable = nil
            state.lock.unlock()
            updatesDisposable.dispose()
            liveDisposable?.dispose()
            readDisposable?.dispose()
        }
    }
}

public extension Postbox {
    /// Each update of a Postbox view (`updates`, sent on the Postbox queue: a chat list view's) with the summary of the
    /// chats linked to the peers it names (`peerIds`: a list's collapsed communities), as `value` maps it.
    ///
    /// Equivalent to making the views of the summary again for every update (`mapToSignal`), without making them: the first
    /// value for an update is read in a transaction that starts after the one that sent the update, as a view made for it
    /// would read; later values for the same update come from one `.linkedChatsSummary` view kept while the updates name
    /// the same peers, when its value changes. No value is sent for an update before its own read, and a read for an update
    /// that a newer one replaced is dropped. An update that names no peers goes out at once, without a value.
    func linkedChatsSummaries<Update, Value: Equatable>(pairedWith updates: Signal<Update, NoError>, peerIds: @escaping (Update) -> [PeerId], value: @escaping (LinkedChatsSummaryView) -> Value) -> Signal<LinkedChatsSummaryUpdate<Update, Value>, NoError> {
        return linkedChatsSummaryPairing(updates: updates, peerIds: peerIds, value: value, live: { [weak self] peerIds -> Signal<LinkedChatsSummaryView, NoError> in
            guard let self else {
                return .never()
            }
            let key: PostboxViewKey = .linkedChatsSummary(peerIds: peerIds)
            return self.combinedView(keys: [key])
            |> map { views -> LinkedChatsSummaryView in
                // The combined view always holds the view of its one key.
                return (views.views[key] as? LinkedChatsSummaryView) ?? LinkedChatsSummaryView(entries: [:], readStates: [:])
            }
        }, read: { [weak self] peerIds -> Signal<LinkedChatsSummaryView, NoError> in
            guard let self else {
                return .never()
            }
            // `transaction` runs its block inline only when the Postbox queue is the main queue; every Postbox runs on
            // `Postbox.sharedQueue` (`openPostbox`), so the read is always queued behind the update's own transaction.
            return self.transaction { transaction -> LinkedChatsSummaryView in
                return transaction.linkedChatsSummary(peerIds: peerIds)
            }
        })
    }
}
