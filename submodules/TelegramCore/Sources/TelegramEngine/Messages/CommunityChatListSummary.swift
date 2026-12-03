import Foundation
import Postbox
import SwiftSignalKit

public struct CommunityChatListItemSummary: Equatable {
    public let topMessage: EngineMessage?
    public let readCounters: EnginePeerReadCounters?
    public let topTimestamp: Int32?
    public let hasLinkedPeers: Bool
    public let collapsedInDialogs: Bool

    public init(topMessage: EngineMessage?, readCounters: EnginePeerReadCounters?, topTimestamp: Int32?, hasLinkedPeers: Bool, collapsedInDialogs: Bool) {
        self.topMessage = topMessage
        self.readCounters = readCounters
        self.topTimestamp = topTimestamp
        self.hasLinkedPeers = hasLinkedPeers
        self.collapsedInDialogs = collapsedInDialogs
    }
}

private struct CommunityChatListLinkedPeers: Equatable {
    let communityIds: Set<PeerId>
    let collapsedCommunityIds: Set<PeerId>
    let peerIds: [PeerId: [PeerId]]
}

private func uniquePeerIds(_ peerIds: [PeerId]) -> [PeerId] {
    var seen = Set<PeerId>()
    var result: [PeerId] = []
    for peerId in peerIds {
        if seen.insert(peerId).inserted {
            result.append(peerId)
        }
    }
    return result
}

/// Each community's linked chats (from its cached data, itself left out) and whether it is collapsed, from what a peer view
/// of it holds: its cached data and its peer. `communityIds` are unique.
private func communityChatListLinkedPeers(communityIds: [PeerId], peerAndCachedData: (PeerId) -> (peer: Peer?, cachedData: CachedPeerData?)?) -> CommunityChatListLinkedPeers {
    var peerIds: [PeerId: [PeerId]] = [:]
    var collapsedCommunityIds: Set<PeerId> = []
    for communityId in communityIds {
        guard let peerAndCachedData = peerAndCachedData(communityId) else {
            peerIds[communityId] = []
            continue
        }
        guard let cachedData = peerAndCachedData.cachedData as? CachedCommunityData else {
            peerIds[communityId] = []
            continue
        }
        peerIds[communityId] = uniquePeerIds(cachedData.linkedPeers.compactMap { linkedPeer -> PeerId? in
            if linkedPeer.peerId == communityId {
                return nil
            }
            return linkedPeer.peerId
        })
        if let community = peerAndCachedData.peer as? TelegramCommunity, community.collapsedInDialogs == true {
            collapsedCommunityIds.insert(communityId)
        }
    }
    return CommunityChatListLinkedPeers(communityIds: Set(communityIds), collapsedCommunityIds: collapsedCommunityIds, peerIds: peerIds)
}

private func communityChatListLinkedPeers(postbox: Postbox, communityIds: [PeerId]) -> Signal<CommunityChatListLinkedPeers, NoError> {
    let communityIds = uniquePeerIds(communityIds)
    if communityIds.isEmpty {
        return .single(CommunityChatListLinkedPeers(communityIds: Set(), collapsedCommunityIds: Set(), peerIds: [:]))
    }

    let keys: [PostboxViewKey] = communityIds.map { communityId in
        return .peer(peerId: communityId, components: [.cachedData])
    }

    return postbox.combinedView(keys: keys)
    |> map { views -> CommunityChatListLinkedPeers in
        return communityChatListLinkedPeers(communityIds: communityIds, peerAndCachedData: { communityId in
            guard let view = views.views[.peer(peerId: communityId, components: [.cachedData])] as? PeerView else {
                return nil
            }
            return (view.peers[communityId], view.cachedData)
        })
    }
    |> distinctUntilChanged
}

/// All the communities' linked chats, each once.
private func communityChatListAllLinkedPeerIds(_ linkedPeers: CommunityChatListLinkedPeers) -> [PeerId] {
    return uniquePeerIds(linkedPeers.communityIds.flatMap { communityId in
        return linkedPeers.peerIds[communityId] ?? []
    })
}

private func aggregateCommunityReadCounters(peerIds: [PeerId], readStates: [PeerId: CombinedPeerReadState], topMessage: Message?) -> EnginePeerReadCounters {
    var count: Int32 = 0
    var markedUnread = false

    for peerId in peerIds {
        if let state = readStates[peerId] {
            count += state.count
            if state.markedUnread {
                markedUnread = true
            }
        }
    }

    let namespace = topMessage?.id.namespace ?? Namespaces.Message.Cloud
    let peerReadState: PeerReadState
    if let topMessage, let topPeerState = readStates[topMessage.id.peerId], let topNamespaceState = topPeerState.states.first(where: { item in
        return item.0 == topMessage.id.namespace
    })?.1 {
        switch topNamespaceState {
        case let .idBased(maxIncomingReadId, maxOutgoingReadId, maxKnownId, _, _):
            peerReadState = .idBased(maxIncomingReadId: maxIncomingReadId, maxOutgoingReadId: maxOutgoingReadId, maxKnownId: maxKnownId, count: count, markedUnread: markedUnread)
        case let .indexBased(maxIncomingReadIndex, maxOutgoingReadIndex, _, _):
            peerReadState = .indexBased(maxIncomingReadIndex: maxIncomingReadIndex, maxOutgoingReadIndex: maxOutgoingReadIndex, count: count, markedUnread: markedUnread)
        }
    } else {
        peerReadState = .idBased(maxIncomingReadId: 1, maxOutgoingReadId: 1, maxKnownId: 1, count: count, markedUnread: markedUnread)
    }

    return EnginePeerReadCounters(state: CombinedPeerReadState(states: [(namespace, peerReadState)]), isMuted: false)
}

/// The summaries when no community has a linked chat.
private func communityChatListItemSummariesWithoutLinkedPeers(_ linkedPeers: CommunityChatListLinkedPeers) -> [PeerId: CommunityChatListItemSummary] {
    var result: [PeerId: CommunityChatListItemSummary] = [:]
    for communityId in linkedPeers.communityIds {
        result[communityId] = CommunityChatListItemSummary(topMessage: nil, readCounters: nil, topTimestamp: nil, hasLinkedPeers: false, collapsedInDialogs: false)
    }
    return result
}

/// Each community's summary from its linked chats' top messages and read states (`topMessages` and `readCounts` keyed
/// by linked chat; a community takes the newest of its chats' top messages).
private func communityChatListItemSummaries(linkedPeers: CommunityChatListLinkedPeers, topMessages: [PeerId: Message], readCounts: [PeerId: CombinedPeerReadState]) -> [PeerId: CommunityChatListItemSummary] {
    var result: [PeerId: CommunityChatListItemSummary] = [:]

    for communityId in linkedPeers.communityIds {
        let peerIds = linkedPeers.peerIds[communityId] ?? []
        let topMessage = peerIds.compactMap { peerId in
            return topMessages[peerId]
        }.max(by: { lhs, rhs in
            return lhs.index < rhs.index
        })

        let readCounters: EnginePeerReadCounters?
        if peerIds.isEmpty {
            readCounters = nil
        } else {
            readCounters = aggregateCommunityReadCounters(peerIds: peerIds, readStates: readCounts, topMessage: topMessage)
        }

        result[communityId] = CommunityChatListItemSummary(
            topMessage: topMessage.map { message in
                return EngineMessage(message)
            },
            readCounters: readCounters,
            topTimestamp: topMessage?.index.timestamp,
            hasLinkedPeers: !peerIds.isEmpty,
            collapsedInDialogs: linkedPeers.collapsedCommunityIds.contains(communityId)
        )
    }

    return result
}

/// The summaries, kept: a peer view per community, then a top chat message view and an unread counts view over their
/// linked chats, made again when the links change. `managedCommunityChatListItemSummaries` keeps it; the chat list pairs
/// its updates with `communityChatListItemSummaries(postbox:pairedWith:communityIds:)` instead.
public func communityChatListItemSummaries(postbox: Postbox, communityIds: [PeerId]) -> Signal<[PeerId: CommunityChatListItemSummary], NoError> {
    return communityChatListLinkedPeers(postbox: postbox, communityIds: communityIds)
    |> mapToSignal { linkedPeers -> Signal<[PeerId: CommunityChatListItemSummary], NoError> in
        let allPeerIds = communityChatListAllLinkedPeerIds(linkedPeers)

        if allPeerIds.isEmpty {
            return .single(communityChatListItemSummariesWithoutLinkedPeers(linkedPeers))
        }

        let topMessageKey: PostboxViewKey = .topChatMessage(peerIds: allPeerIds)
        let topMessages = postbox.combinedView(keys: [topMessageKey])
        |> map { views -> [PeerId: Message] in
            guard let view = views.views[topMessageKey] as? TopChatMessageView else {
                return [:]
            }
            return view.messages
        }

        let readCounts = postbox.unreadMessageCountsView(items: allPeerIds.map { peerId in
            return .peer(id: peerId, handleThreads: true)
        })
        |> map { view -> [PeerId: CombinedPeerReadState] in
            var result: [PeerId: CombinedPeerReadState] = [:]
            for entry in view.entries {
                switch entry {
                case let .peer(peerId, state):
                    if let state {
                        result[peerId] = state
                    }
                case .total, .totalInGroup:
                    break
                }
            }
            return result
        }

        return combineLatest(topMessages, readCounts)
        |> map { topMessages, readCounts -> [PeerId: CommunityChatListItemSummary] in
            return communityChatListItemSummaries(linkedPeers: linkedPeers, topMessages: topMessages, readCounts: readCounts)
        }
    }
    |> distinctUntilChanged
}

/// What `communityChatListItemSummaries(postbox:communityIds:)` gives, from one `LinkedChatsSummaryView` of the same
/// communities, read at the same moment: the view holds each community's cached data and peer as its peer view does, the
/// linked chats' read states as the unread counts view does, and, of their top messages, the newest per community (the
/// only one a summary takes; `CachedCommunityData.peerIds` are its linked chats).
public func communityChatListItemSummaries(view: LinkedChatsSummaryView, communityIds: [PeerId]) -> [PeerId: CommunityChatListItemSummary] {
    let linkedPeers = communityChatListLinkedPeers(communityIds: uniquePeerIds(communityIds), peerAndCachedData: { communityId in
        guard let entry = view.entries[communityId] else {
            return nil
        }
        return (entry.peer, entry.cachedData)
    })
    if communityChatListAllLinkedPeerIds(linkedPeers).isEmpty {
        return communityChatListItemSummariesWithoutLinkedPeers(linkedPeers)
    }
    // Each community's newest message, under its chat. A community's newest is the newest of these among its chats: any
    // other one there is the top message of one of its chats too, so not newer.
    var topMessages: [PeerId: Message] = [:]
    for entry in view.entries.values {
        if let topMessage = entry.topMessage {
            topMessages[topMessage.id.peerId] = topMessage
        }
    }
    return communityChatListItemSummaries(linkedPeers: linkedPeers, topMessages: topMessages, readCounts: view.readStates)
}

/// Each update of a chat list (`updates`, sent on the Postbox queue) with the summaries of the collapsed communities it
/// shows (`communityIds`), as `mapToSignal` of every update to `communityChatListItemSummaries(postbox:communityIds:)`
/// gave, without making those views again for every update (`Postbox.linkedChatsSummaries(pairedWith:peerIds:value:)`).
public func communityChatListItemSummaries<Update>(postbox: Postbox, pairedWith updates: Signal<Update, NoError>, communityIds: @escaping (Update) -> [PeerId]) -> Signal<LinkedChatsSummaryUpdate<Update, [PeerId: CommunityChatListItemSummary]>, NoError> {
    return postbox.linkedChatsSummaries(pairedWith: updates, peerIds: communityIds, value: { view in
        // The view has an entry for each community of its key.
        return communityChatListItemSummaries(view: view, communityIds: Array(view.entries.keys))
    })
}

private func refreshCommunityCachedData(accountPeerId: PeerId, postbox: Postbox, network: Network, communityIds: [PeerId]) -> Signal<Never, NoError> {
    if communityIds.isEmpty {
        return .complete()
    }

    let signals: [Signal<Bool, NoError>] = communityIds.map { communityId in
        return _internal_fetchAndUpdateCachedPeerData(accountPeerId: accountPeerId, peerId: communityId, network: network, postbox: postbox)
    }

    return combineLatest(signals)
    |> ignoreValues
}

func managedCommunityChatListItemSummaries(postbox: Postbox, network: Network, accountPeerId: PeerId) -> Signal<Never, NoError> {
    struct CommunitySummaryState: Equatable {
        let collapsedInDialogs: Bool
        let timestamp: Int32?
    }
    
    return _internal_updatedCommunitiesState(postbox: postbox)
    |> map { state -> [PeerId] in
        return state.communityIds ?? []
    }
    |> distinctUntilChanged
    |> mapToSignal { communityIds -> Signal<[PeerId: CommunityChatListItemSummary], NoError> in
        if communityIds.isEmpty {
            return .single([:])
        }

        return Signal { subscriber in
            let disposable = DisposableSet()
            disposable.add(refreshCommunityCachedData(accountPeerId: accountPeerId, postbox: postbox, network: network, communityIds: communityIds).start())
            disposable.add(communityChatListItemSummaries(postbox: postbox, communityIds: communityIds).start(next: subscriber.putNext, error: subscriber.putError, completed: subscriber.putCompletion))
            return disposable
        }
    }
    |> map { summaries -> [PeerId: CommunitySummaryState] in
        return summaries.mapValues { summary in
            return CommunitySummaryState(collapsedInDialogs: summary.collapsedInDialogs, timestamp: summary.topTimestamp)
        }
    }
    |> distinctUntilChanged
    |> mapToSignal { states -> Signal<Never, NoError> in
        if states.isEmpty {
            return .complete()
        }
        return postbox.transaction { transaction -> Void in
            for (peerId, state) in states {
                updateCommunityChatListInclusion(transaction: transaction, communityId: peerId, collapsedInDialogs: state.collapsedInDialogs, minTimestamp: state.timestamp)
            }
        }
        |> ignoreValues
    }
}
