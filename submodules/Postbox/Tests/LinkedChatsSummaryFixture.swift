import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// A store with "communities": peers whose cached data names linked chats (`FixtureCachedPeerData.peerIds`, as a
/// community's `CachedCommunityData.peerIds` names its linked chats), shown in the root chat list from a minimum timestamp
/// while their linked chats stay out of it, as TelegramCore keeps a collapsed community's.
///
/// `Summary` is TelegramCore's `CommunityChatListItemSummary` in fixture terms (`communityChatListItemSummaries`): per
/// community, the newest top message among its linked chats (with what a row shows of it: text and author) and the sum of
/// their unread counts. `oldSummaries` makes it as TelegramCore did on every list update (a peer view per community, then a
/// top chat message view and an unread counts view over the linked chats); `summaries(view:)` makes it from one
/// `LinkedChatsSummaryView`, as TelegramCore does now.
final class LinkedChatsSummaryFixture {
    let fixture: PostboxFixture
    let namespace = PostboxFixture.messageNamespace

    init(name: String) {
        self.fixture = PostboxFixture(name: name)
    }

    var postbox: Postbox {
        return self.fixture.postbox
    }

    func close() {
        self.fixture.close()
    }

    // MARK: - Peers

    func community(_ i: Int) -> PeerId {
        return MessageHistoryTableFixture.peerId(Int64(clamping: 7000 + i))
    }

    func linked(_ i: Int) -> PeerId {
        return MessageHistoryTableFixture.peerId(Int64(clamping: 7100 + i))
    }

    func root(_ i: Int) -> PeerId {
        return MessageHistoryTableFixture.peerId(Int64(clamping: 7200 + i))
    }

    func author(_ i: Int) -> PeerId {
        return MessageHistoryTableFixture.peerId(Int64(clamping: 7300 + i))
    }

    /// Communities 0 ..< communityCount, linked chats 0 ..< linkedCount (the last one a forum, whose read counter comes
    /// from its topics), root chats 0 ..< rootCount with a message each, authors 0 ..< 3. Community `c` links the chats
    /// `links[c]`. Communities are in the root list from timestamp 500, linked chats are not in it.
    func seed(communityCount: Int, linkedCount: Int, rootCount: Int, links: [Int: [Int]], in process: Postbox? = nil) {
        self.fixture.transaction(in: process ?? self.postbox) { transaction in
            var peers: [Peer] = []
            for i in 0 ..< communityCount {
                peers.append(FixturePeer(id: self.community(i), title: "community \(i)"))
            }
            for i in 0 ..< linkedCount {
                peers.append(FixturePeer(id: self.linked(i), title: "linked \(i)", isForum: i == linkedCount - 1 && linkedCount > 2))
            }
            for i in 0 ..< rootCount {
                peers.append(FixturePeer(id: self.root(i), title: "root \(i)"))
            }
            for i in 0 ..< 3 {
                peers.append(FixturePeer(id: self.author(i), title: "author \(i)"))
            }
            transaction.updatePeersInternal(peers, update: { _, updated in updated })
            for i in 0 ..< communityCount {
                transaction.updatePeerChatListInclusion(self.community(i), inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: 500))
                let linkedIds = Set((links[i] ?? []).map { self.linked($0) })
                transaction.updatePeerCachedData(peerIds: [self.community(i)], update: { _, _ in FixtureCachedPeerData(peerIds: linkedIds) })
            }
            for i in 0 ..< rootCount {
                transaction.updatePeerChatListInclusion(self.root(i), inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
                let _ = transaction.addMessages([self.message(peerId: self.root(i), id: 1, timestamp: Int32(clamping: 600 + i), author: nil)], location: .Random)
            }
        }
    }

    func message(peerId: PeerId, id: Int32, timestamp: Int32, author: Int?, text: String? = nil, threadId: Int64? = nil) -> StoreMessage {
        return StoreMessage(id: MessageId(peerId: peerId, namespace: self.namespace, id: id), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: threadId, timestamp: timestamp, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: author.map { self.author($0) }, text: text ?? "\(peerId.id._internalGetInt64Value())/\(id)", attributes: [], media: [])
    }

    func addMessage(_ transaction: Transaction, peerId: PeerId, id: Int32, timestamp: Int32, author: Int? = nil, text: String? = nil, threadId: Int64? = nil) {
        let _ = transaction.addMessages([self.message(peerId: peerId, id: id, timestamp: timestamp, author: author, text: text, threadId: threadId)], location: .Random)
    }

    func setUnread(_ transaction: Transaction, peerId: PeerId, count: Int32) {
        transaction.resetIncomingReadStates([peerId: [self.namespace: .idBased(maxIncomingReadId: 1, maxOutgoingReadId: 0, maxKnownId: 1, count: count, markedUnread: false)]])
    }

    func setLinks(_ transaction: Transaction, community: Int, links: [Int], includingItself: Bool = false) {
        var peerIds = Set(links.map { self.linked($0) })
        if includingItself {
            peerIds.insert(self.community(community))
        }
        transaction.updatePeerCachedData(peerIds: [self.community(community)], update: { _, _ in FixtureCachedPeerData(peerIds: peerIds) })
    }

    func rename(_ transaction: Transaction, author: Int, title: String) {
        transaction.updatePeersInternal([FixturePeer(id: self.author(author), title: title)], update: { _, updated in updated })
    }

    /// A new peer record for linked chat `i` (a rename): the summary does not show a chat's own title.
    func renameLinked(_ transaction: Transaction, _ i: Int, title: String) {
        transaction.updatePeersInternal([FixturePeer(id: self.linked(i), title: title)], update: { _, updated in updated })
    }

    /// A topic's thread info with `count` unread messages (a forum's counter is its topics with unread messages).
    func setForumTopicUnread(_ transaction: Transaction, forum: PeerId, threadId: Int64, count: Int32) {
        transaction.setMessageHistoryThreadInfo(peerId: forum, threadId: threadId, info: StoredMessageHistoryThreadInfo(data: CodableEntry(data: Data()), summary: StoredMessageHistoryThreadInfo.Summary(totalUnreadCount: count, isMarkedUnread: false, mutedUntil: nil, maxOutgoingReadId: 0)))
    }

    /// Waits until everything queued on the Postbox queue so far, and what that queues in turn, up to `hops` deep, has run.
    /// The old composition needs three hops (the peer views, then the top message and unread counts views).
    func settle(hops: Int = 5) {
        for _ in 0 ..< hops {
            self.fixture.queue.sync {
            }
        }
    }

    // MARK: - Summaries

    struct Summary: Equatable, CustomStringConvertible {
        var topMessageId: MessageId?
        var topText: String?
        var topAuthor: String?
        var unreadCount: Int32
        var hasLinkedPeers: Bool

        var description: String {
            return "(\(self.topText ?? "-") by \(self.topAuthor ?? "-"), \(self.unreadCount) unread\(self.hasLinkedPeers ? "" : ", no links"))"
        }
    }

    /// TelegramCore's `CommunityChatListLinkedPeers`: each community's linked chats (its cached data's, itself left out).
    struct LinkedPeers: Equatable {
        var peerIds: [PeerId: [PeerId]]
    }

    static func linkedPeers(communityIds: [PeerId], cachedData: (PeerId) -> CachedPeerData?) -> LinkedPeers {
        var result: [PeerId: [PeerId]] = [:]
        for communityId in Set(communityIds) {
            guard let data = cachedData(communityId) as? FixtureCachedPeerData else {
                result[communityId] = []
                continue
            }
            result[communityId] = data.peerIds.subtracting([communityId]).sorted()
        }
        return LinkedPeers(peerIds: result)
    }

    /// TelegramCore's summary of each community from its linked chats' top messages and read states.
    static func summaries(linkedPeers: LinkedPeers, topMessages: [PeerId: Message], readStates: [PeerId: CombinedPeerReadState]) -> [PeerId: Summary] {
        let allPeerIds = Set(linkedPeers.peerIds.values.flatMap { $0 })
        var result: [PeerId: Summary] = [:]
        for (communityId, peerIds) in linkedPeers.peerIds {
            if allPeerIds.isEmpty {
                result[communityId] = Summary(topMessageId: nil, topText: nil, topAuthor: nil, unreadCount: 0, hasLinkedPeers: false)
                continue
            }
            let topMessage = peerIds.compactMap { topMessages[$0] }.max(by: { $0.index < $1.index })
            var count: Int32 = 0
            for peerId in peerIds {
                count += readStates[peerId]?.count ?? 0
            }
            result[communityId] = Summary(topMessageId: topMessage?.id, topText: topMessage?.text, topAuthor: (topMessage?.author as? FixturePeer)?.title, unreadCount: count, hasLinkedPeers: !peerIds.isEmpty)
        }
        return result
    }

    /// As TelegramCore maps a `LinkedChatsSummaryView`: the same summary function, with each community's top message as
    /// the only message of its chat.
    static func summaries(view: LinkedChatsSummaryView, communityIds: [PeerId]) -> [PeerId: Summary] {
        let linkedPeers = LinkedChatsSummaryFixture.linkedPeers(communityIds: communityIds, cachedData: { view.entries[$0]?.cachedData })
        var topMessages: [PeerId: Message] = [:]
        for entry in view.entries.values {
            if let topMessage = entry.topMessage {
                topMessages[topMessage.id.peerId] = topMessage
            }
        }
        return LinkedChatsSummaryFixture.summaries(linkedPeers: linkedPeers, topMessages: topMessages, readStates: view.readStates)
    }

    /// How many views each composition made (old: per kind; new: kept views and reads).
    final class Counters {
        private let lock = NSLock()
        private var values: [String: Int] = [:]

        func add(_ key: String) {
            self.lock.lock()
            self.values[key, default: 0] += 1
            self.lock.unlock()
        }

        func value(_ key: String) -> Int {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.values[key] ?? 0
        }
    }

    /// TelegramCore's `communityChatListItemSummaries(postbox:communityIds:)` before this change, in fixture terms.
    func oldSummaries(communityIds: [PeerId], counters: Counters? = nil) -> Signal<[PeerId: Summary], NoError> {
        let postbox = self.postbox
        let communityIds = Array(Set(communityIds)).sorted()
        let keys: [PostboxViewKey] = communityIds.map { .peer(peerId: $0, components: [.cachedData]) }
        counters?.add("peer")
        return postbox.combinedView(keys: keys)
        |> map { views -> LinkedPeers in
            return LinkedChatsSummaryFixture.linkedPeers(communityIds: communityIds, cachedData: { communityId in
                return (views.views[.peer(peerId: communityId, components: [.cachedData])] as? PeerView)?.cachedData
            })
        }
        |> distinctUntilChanged
        |> mapToSignal { linkedPeers -> Signal<[PeerId: Summary], NoError> in
            let allPeerIds = Array(Set(linkedPeers.peerIds.values.flatMap { $0 })).sorted()
            if allPeerIds.isEmpty {
                return .single(LinkedChatsSummaryFixture.summaries(linkedPeers: linkedPeers, topMessages: [:], readStates: [:]))
            }
            let topMessageKey: PostboxViewKey = .topChatMessage(peerIds: allPeerIds)
            counters?.add("topMessage")
            counters?.add("unreadCounts")
            return combineLatest(
                postbox.combinedView(keys: [topMessageKey]) |> map { views -> [PeerId: Message] in
                    return (views.views[topMessageKey] as? TopChatMessageView)?.messages ?? [:]
                },
                postbox.unreadMessageCountsView(items: allPeerIds.map { .peer(id: $0, handleThreads: true) }) |> map { view -> [PeerId: CombinedPeerReadState] in
                    var result: [PeerId: CombinedPeerReadState] = [:]
                    for entry in view.entries {
                        if case let .peer(peerId, state) = entry, let state {
                            result[peerId] = state
                        }
                    }
                    return result
                }
            )
            |> map { topMessages, readStates -> [PeerId: Summary] in
                return LinkedChatsSummaryFixture.summaries(linkedPeers: linkedPeers, topMessages: topMessages, readStates: readStates)
            }
        }
        |> distinctUntilChanged
    }

    /// What the old views read now: one value of `oldSummaries`.
    func freshOldSummaries(communityIds: [PeerId]) -> [PeerId: Summary]? {
        let recorder = self.fixture.observe(self.oldSummaries(communityIds: communityIds) |> take(1))
        return recorder.waitForValues(count: 1).first
    }

    /// What a `.linkedChatsSummary` view made now shows, read in a transaction.
    func readView(communityIds: [PeerId], in process: Postbox? = nil) -> LinkedChatsSummaryView? {
        return self.fixture.transaction(in: process ?? self.postbox) { transaction in
            return transaction.linkedChatsSummary(peerIds: communityIds)
        }
    }

    // MARK: - The list

    /// A chat list update in fixture terms: the list's rows and the communities among them, in order.
    struct ListUpdate: Equatable {
        var rows: [PeerId]
        var communityIds: [PeerId]
    }

    /// What one output of the composition shows: the list's rows, each community's summary, and whether it is the first
    /// output for its list update.
    struct Output: Equatable, CustomStringConvertible {
        var rows: [PeerId]
        var summaries: [PeerId: Summary]?
        var isFirst: Bool

        var description: String {
            let summaries = self.summaries.map { summaries in
                return summaries.sorted(by: { $0.key < $1.key }).map { "\($0.key.id._internalGetInt64Value()): \($0.value)" }.joined(separator: ", ")
            } ?? "none"
            return "\(self.isFirst ? "first" : "later") [\(self.rows.map { String($0.id._internalGetInt64Value()) }.joined(separator: " "))] {\(summaries)}"
        }
    }

    func listUpdates(communities: Set<PeerId>) -> Signal<ListUpdate, NoError> {
        return self.postbox.tailChatListView(groupId: .root, count: 20, summaryComponents: ChatListEntrySummaryComponents())
        |> map { view, _ -> ListUpdate in
            let rows = view.entries.reversed().map { $0.index.messageIndex.id.peerId }
            return ListUpdate(rows: rows, communityIds: rows.filter { communities.contains($0) })
        }
    }

    /// The old composition: `mapToSignal` of every list update to a new `oldSummaries` (ChatListNodeLocation before).
    func oldPipeline(_ updates: Signal<ListUpdate, NoError>, counters: Counters? = nil) -> Signal<Output, NoError> {
        return updates
        |> mapToSignal { update -> Signal<Output, NoError> in
            if update.communityIds.isEmpty {
                return .single(Output(rows: update.rows, summaries: nil, isFirst: true))
            }
            var isFirst = true
            return self.oldSummaries(communityIds: update.communityIds, counters: counters)
            |> map { summaries -> Output in
                let output = Output(rows: update.rows, summaries: summaries, isFirst: isFirst)
                isFirst = false
                return output
            }
        }
    }

    /// The new composition: `Postbox.linkedChatsSummaries(pairedWith:peerIds:value:)`, with the kept views, their values
    /// and the reads counted when `counters` is given ("live", "liveValue", "read").
    func newPipeline(_ updates: Signal<ListUpdate, NoError>, counters: Counters? = nil) -> Signal<Output, NoError> {
        let postbox = self.postbox
        // As TelegramCore maps the view: every requested community has an entry.
        let value: (LinkedChatsSummaryView) -> [PeerId: Summary] = { view in
            return LinkedChatsSummaryFixture.summaries(view: view, communityIds: Array(view.entries.keys))
        }
        let paired: Signal<LinkedChatsSummaryUpdate<ListUpdate, [PeerId: Summary]>, NoError>
        if let counters {
            paired = linkedChatsSummaryPairing(updates: updates, peerIds: { $0.communityIds }, value: value, live: { peerIds in
                counters.add("live")
                let key: PostboxViewKey = .linkedChatsSummary(peerIds: peerIds)
                return postbox.combinedView(keys: [key]) |> map { views -> LinkedChatsSummaryView in
                    counters.add("liveValue")
                    return (views.views[key] as? LinkedChatsSummaryView) ?? LinkedChatsSummaryView(entries: [:], readStates: [:])
                }
            }, read: { peerIds in
                counters.add("read")
                return postbox.transaction { transaction in
                    return transaction.linkedChatsSummary(peerIds: peerIds)
                }
            })
        } else {
            paired = postbox.linkedChatsSummaries(pairedWith: updates, peerIds: { $0.communityIds }, value: value)
        }
        return paired
        |> map { paired -> Output in
            return Output(rows: paired.update.rows, summaries: paired.value, isFirst: paired.isFirst)
        }
    }
}
