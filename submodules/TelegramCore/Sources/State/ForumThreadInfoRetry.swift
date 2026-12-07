import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi
import MtProtoKit

// Forum topics and monoforum dialogs stored without their info because the request for it (`getForumTopicsByID`,
// `getSavedDialogsByID`) failed, in a push, a history fill or a chat-list page (`resolveForumThreads`). Postbox lists a
// thread only once it has an info, so such a topic stayed out of its forum's list until another message in it arrived or
// the channel's topics were reset: the request gave up (M5c's truth sessions found it). They are kept, across launches,
// in `PreferencesKeys.pendingForumThreadInfos`, and `managedForumThreadInfoRetries` asks again with the account's backoff
// until each is answered: its info stored, or the server answering it deleted (nothing gives up, owner rule). A thread
// queued to refresh (`refresh`: a record the account reset kept, whose read may be older than the server's, since a
// topic's read carries no pts) is asked although it has an info, and the answer is written over it, a local read ahead of
// it kept (`storeFetchedForumThreads`).

/// The threads whose info is still to be asked for.
struct PendingForumThreadInfos: Codable, Equatable {
    struct Item: Codable, Hashable {
        var peerId: Int64
        var threadId: Int64
        /// Asked again although the thread has an info. An older build's entries have none: false.
        var refresh: Bool

        init(_ id: PeerAndBoundThreadId, refresh: Bool = false) {
            self.peerId = id.peerId.toInt64()
            self.threadId = id.threadId
            self.refresh = refresh
        }

        private enum CodingKeys: String, CodingKey {
            case peerId
            case threadId
            case refresh
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.peerId = try container.decode(Int64.self, forKey: .peerId)
            self.threadId = try container.decode(Int64.self, forKey: .threadId)
            self.refresh = try container.decodeIfPresent(Bool.self, forKey: .refresh) ?? false
        }

        var id: PeerAndBoundThreadId {
            return PeerAndBoundThreadId(peerId: PeerId(self.peerId), threadId: self.threadId)
        }
    }

    var items: [Item]
}

private func updatePendingForumThreadInfos(transaction: Transaction, _ f: ([PendingForumThreadInfos.Item]) -> [PendingForumThreadInfos.Item]) {
    transaction.updatePreferencesEntry(key: PreferencesKeys.pendingForumThreadInfos, { entry in
        let current = entry?.get(PendingForumThreadInfos.self)?.items ?? []
        let updated = f(current)
        if updated == current {
            return entry
        }
        return PreferencesEntry(PendingForumThreadInfos(items: updated))
    })
}

/// `threadIds` of `peerId` whose info request failed: asked again in the background.
func addPendingForumThreadInfos(postbox: Postbox, peerId: PeerId, threadIds: [Int64]) -> Signal<Void, NoError> {
    return postbox.transaction { transaction -> Void in
        Logger.shared.log("State", "forum thread infos \(threadIds) of \(peerId): the request failed, asked again in the background")
        addPendingForumThreadInfos(transaction: transaction, peerId: peerId, threadIds: threadIds)
    }
}

/// The same inside a transaction: the first launch's write registers the topics its page did not resolve with the
/// write (M8b), and the account reset the topics whose records it kept, to `refresh`.
func addPendingForumThreadInfos(transaction: Transaction, peerId: PeerId, threadIds: [Int64], refresh: Bool = false) {
    updatePendingForumThreadInfos(transaction: transaction, { current in
        var result = current
        for threadId in threadIds {
            let id = PeerAndBoundThreadId(peerId: peerId, threadId: threadId)
            if let index = result.firstIndex(where: { $0.id == id }) {
                if refresh && !result[index].refresh {
                    result[index].refresh = true
                }
            } else {
                result.append(PendingForumThreadInfos.Item(id, refresh: refresh))
            }
        }
        return result
    })
}

/// The most threads of one peer asked in one request; the rest wait for the next round.
private let forumThreadInfoRetryBatchLimit = 100

/// The wait before the pending infos are asked again after the `failures`-th failure in a row: 200 ms per failure, at
/// most 5 s (the account machine's `retryDelay`).
func forumThreadInfoRetryDelay(failures: Int) -> Double {
    return min(5.0, 0.2 * Double(failures))
}

/// Whether `error` is the server's lasting answer that the account may not ask for a peer's thread infos: asking
/// again changes nothing until its access does.
func forumThreadInfoRequestErrorIsPermanent(_ error: MTRpcError) -> Bool {
    guard error.errorCode == 400 || error.errorCode == 403 else {
        return false
    }
    switch error.errorDescription ?? "" {
    case "CHAT_ADMIN_REQUIRED", "CHANNEL_PRIVATE", "CHANNEL_INVALID", "PEER_ID_INVALID", "CHAT_FORBIDDEN", "USER_BANNED_IN_CHANNEL", "CHAT_WRITE_FORBIDDEN":
        return true
    default:
        return false
    }
}

private struct ForumThreadInfoAccess: Equatable {
    var adminRights: TelegramChatAdminRights?
    var participationStatus: TelegramChannelParticipationStatus?

    init(_ peer: Peer) {
        let channel = peer as? TelegramChannel
        self.adminRights = channel?.adminRights
        self.participationStatus = channel?.participationStatus
    }
}

private enum ForumThreadInfoAttempt {
    case answered(Peer, [Int64], FetchedForumThreads)
    case refused(Peer, [Int64])
    case failed
}

/// One attempt at `items`: each peer's threads still without an info asked by id, the answers stored
/// (`storeFetchedForumThreads`), and every thread answered (stored, or deleted on the server), or with an info already,
/// or of a peer that cannot have threads any more, dropped from the pending set. A peer that answered with a permanent
/// refusal (`forumThreadInfoRequestErrorIsPermanent`) is remembered in `refusals`, and its threads are dropped, now and
/// whenever they are added again while its admin rights and participation are the same. False when another request
/// failed, or a thread's peer is not stored yet (kept, M7b's D5).
private func retryForumThreadInfos(accountPeerId: PeerId, postbox: Postbox, network: Network, refusals: Atomic<[PeerId: ForumThreadInfoAccess]>, items: [PendingForumThreadInfos.Item]) -> Signal<Bool, NoError> {
    return postbox.transaction { transaction -> ([(Peer, Api.InputPeer, [Int64], [Api.InputPeer]?)], [PendingForumThreadInfos.Item], Bool) in
        var requests: [PeerId: [Int64]] = [:]
        var settled: [PendingForumThreadInfos.Item] = []
        var keptUnstored = false
        for item in items {
            let id = item.id
            let peer = transaction.getPeer(id.peerId)
            if peer == nil {
                // Not stored yet (M7b's D5: a forum first seen in a batch is pending before the batch's commit stores
                // it): kept, and asked again after the backoff.
                keptUnstored = true
                continue
            } else if !peerCanHaveForumThreads(peer) || (!item.refresh && transaction.getMessageHistoryThreadInfo(peerId: id.peerId, threadId: id.threadId) != nil) {
                settled.append(item)
            } else if let peer, refusals.with({ $0[id.peerId] }) == ForumThreadInfoAccess(peer) {
                settled.append(item)
            } else if peer.flatMap(apiInputPeer) == nil {
                // Not nameable now (the peer may come back with an access hash): kept.
                continue
            } else if requests[id.peerId, default: []].count >= forumThreadInfoRetryBatchLimit {
                // Asked in the next round, which the answered ones leaving the pending set starts.
                continue
            } else {
                requests[id.peerId, default: []].append(id.threadId)
            }
        }
        var result: [(Peer, Api.InputPeer, [Int64], [Api.InputPeer]?)] = []
        for (peerId, threadIds) in requests {
            guard let peer = transaction.getPeer(peerId), let inputPeer = apiInputPeer(peer) else {
                continue
            }
            if let channel = peer as? TelegramChannel, channel.flags.contains(.isMonoforum) {
                let inputThreadPeers = threadIds.compactMap { transaction.getPeer(PeerId($0)).flatMap(apiInputPeer) }
                result.append((peer, inputPeer, threadIds, inputThreadPeers))
            } else {
                result.append((peer, inputPeer, threadIds, nil))
            }
        }
        return (result, settled, keptUnstored)
    }
    |> mapToSignal { requests, settled, keptUnstored -> Signal<Bool, NoError> in
        let signals: [Signal<ForumThreadInfoAttempt, NoError>] = requests.map { peer, inputPeer, threadIds, inputThreadPeers in
            let request: Signal<FetchedForumThreads, MTRpcError>
            if let inputThreadPeers {
                request = network.request(Api.functions.messages.getSavedDialogsByID(flags: 1 << 1, parentPeer: inputPeer, ids: inputThreadPeers))
                |> map { FetchedForumThreads(savedDialogs: $0) }
            } else {
                request = network.request(Api.functions.messages.getForumTopicsByID(peer: inputPeer, topics: threadIds.map { Int32(clamping: $0) }))
                |> map { FetchedForumThreads(forumTopics: $0) }
            }
            return request
            |> map { result -> ForumThreadInfoAttempt in
                return .answered(peer, threadIds, result)
            }
            |> `catch` { error -> Signal<ForumThreadInfoAttempt, NoError> in
                if forumThreadInfoRequestErrorIsPermanent(error) {
                    Logger.shared.log("State", "forum thread infos \(threadIds) of \(peer.id): \(error.errorCode) \(error.errorDescription ?? ""), not asked again while the access is the same")
                    return .single(.refused(peer, threadIds))
                }
                return .single(.failed)
            }
        }
        let answers: Signal<[ForumThreadInfoAttempt], NoError> = signals.isEmpty ? .single([]) : combineLatest(signals)
        return answers
        |> mapToSignal { results -> Signal<[ForumThreadInfoAttempt], NoError> in
            // The stories the answered topics' top messages show are resolved before they are stored (the truth
            // server's stories wait, 2026-11-06).
            return resolveFetchedForumThreadsStories(postbox: postbox, source: .network(network), accountPeerId: accountPeerId, results: results.map { attempt in
                if case let .answered(peer, _, fetched) = attempt {
                    return (peer, fetched)
                }
                return nil
            })
            |> map { _ in results }
        }
        |> mapToSignal { results -> Signal<Bool, NoError> in
            return postbox.transaction { transaction -> Bool in
                var answered: [(Peer, [Int64], FetchedForumThreads)] = []
                var refused: [(Peer, [Int64])] = []
                for attempt in results {
                    switch attempt {
                    case let .answered(peer, threadIds, fetched):
                        answered.append((peer, threadIds, fetched))
                    case let .refused(peer, threadIds):
                        refused.append((peer, threadIds))
                    case .failed:
                        break
                    }
                }
                storeFetchedForumThreads(transaction: transaction, accountPeerId: accountPeerId, results: answered.map { ($0.0, $0.2) })
                // By thread, whether asked to refresh or not.
                var done = Set(settled.map(\.id))
                for (peer, threadIds, _) in answered {
                    for threadId in threadIds {
                        done.insert(PeerAndBoundThreadId(peerId: peer.id, threadId: threadId))
                    }
                }
                for (peer, threadIds) in refused {
                    let _ = refusals.modify { current in
                        var current = current
                        current[peer.id] = ForumThreadInfoAccess(peer)
                        return current
                    }
                    for threadId in threadIds {
                        done.insert(PeerAndBoundThreadId(peerId: peer.id, threadId: threadId))
                    }
                }
                if !done.isEmpty {
                    updatePendingForumThreadInfos(transaction: transaction, { current in
                        return current.filter { !done.contains($0.id) }
                    })
                }
                return answered.count + refused.count == results.count && !keptUnstored
            }
        }
    }
}

/// Asks again, with the account's backoff, for the infos of every pending thread, until none is left; new ones start a
/// new round. Runs while the account does (`managedServiceViews`).
func managedForumThreadInfoRetries(accountPeerId: PeerId, postbox: Postbox, network: Network) -> Signal<Void, NoError> {
    let refusals = Atomic<[PeerId: ForumThreadInfoAccess]>(value: [:])
    func attempt(_ items: [PendingForumThreadInfos.Item]) -> Signal<Void, NoError> {
        return retryForumThreadInfos(accountPeerId: accountPeerId, postbox: postbox, network: network, refusals: refusals, items: items)
        |> castError(Void.self)
        |> mapToSignal { allAnswered -> Signal<Void, Void> in
            if allAnswered {
                return .complete()
            }
            // The answered ones left the pending set, which starts a new round; the rest waits out the backoff.
            return .fail(Void())
        }
        |> retry(forumThreadInfoRetryDelay(failures: 1), maxDelay: forumThreadInfoRetryDelay(failures: Int.max), onQueue: Queue.concurrentDefaultQueue())
    }
    return postbox.preferencesView(keys: [PreferencesKeys.pendingForumThreadInfos])
    |> map { view -> [PendingForumThreadInfos.Item] in
        return view.values[PreferencesKeys.pendingForumThreadInfos]?.get(PendingForumThreadInfos.self)?.items ?? []
    }
    |> distinctUntilChanged
    |> mapToSignal { items -> Signal<Void, NoError> in
        if items.isEmpty {
            return .complete()
        }
        return attempt(items)
    }
}
