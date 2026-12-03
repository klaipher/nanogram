import Foundation
import Postbox
import SwiftSignalKit

// Nanogram (owner decision 2026-12-02, B2): the posts the feed stores of channels the user is not a member of are
// removed again once nothing needs them, so the database stops growing by about a thousand posts a day.
//
// The rule is narrow on purpose. Only posts the feed itself added to the database are ever candidates: the feed
// records them, by the day it added them, in its own cache entries (`recordFeedStoredPosts`); a post stored before, by
// anything else, is never recorded. The background cleanup (`_internal_cleanupFeedStoredPosts`, the BG processing task)
// looks at records 7 days old or older and evicts a post only when all of `FeedStoredPostsProtection.verdict` hold:
// the channel is still a broadcast channel the user is not a member of, not in the chat list, not in a chat folder and
// not open in any view; the post is not in the stored For you snapshot or Added window, not held by a live feed or by
// any open view, not in Downloads, not pinned, not replied to or forwarded from by a message stored in its channel, and
// it still lies under a hole in every space of its channel (so no history the user has seen relies on it). A post that
// a message or a draft of another chat names (a reply, a reply or forward draft) loses its record when that is stored
// (`feedStoredPostsKeepReferenced`), so it is never evicted. The eviction (`Transaction.evictMessages`) removes no media
// file and is not recorded as a deletion, so a later fetch stores the post again. Stories never read a channel post from
// storage (a story's channel-post area asks the server, `skipLocal`), and forwards (Saved Messages included) carry their
// own copy.

/// How old, in days by the device clock, a record must be before the cleanup looks at its posts.
let feedStoredPostsRetentionDays: Int64 = 7
/// Records older than this many days are dropped unexamined when a new day is recorded (a device that never runs the
/// background task must not grow the records without end).
let feedStoredPostsRecordMaxDays: Int64 = 90
private let feedSecondsPerDay: Int64 = 24 * 60 * 60

func feedStoredPostsDay(time: Int64) -> Int32 {
    return Int32(clamping: time / feedSecondsPerDay)
}

/// The posts the feed added on one day (cloud messages; peer and message id side by side).
struct FeedStoredPostsDay: Codable, Equatable {
    var peerIds: [Int64]
    var ids: [Int32]

    init(messageIds: [MessageId]) {
        self.peerIds = messageIds.map { $0.peerId.toInt64() }
        self.ids = messageIds.map(\.id)
    }

    var messageIds: [MessageId] {
        return zip(self.peerIds, self.ids).map { peerId, id in
            return MessageId(peerId: PeerId(peerId), namespace: Namespaces.Message.Cloud, id: id)
        }
    }
}

/// The days that have a record.
struct FeedStoredPostsIndex: Codable, Equatable {
    var days: [Int32]
}

/// Whether the feed's store of a new post records it: a cloud post of a broadcast channel the user is not a member of.
func feedStoredPostIsRecorded(id: MessageId, peer: Peer?) -> Bool {
    guard id.namespace == Namespaces.Message.Cloud, let channel = peer as? TelegramChannel, case .broadcast = channel.info else {
        return false
    }
    return channel.participationStatus != .member
}

/// Adds `ids`, posts the feed has just added to the database, to the record of the day `now` falls on.
func recordFeedStoredPosts(transaction: Transaction, ids: [MessageId], now: Int64) {
    if ids.isEmpty {
        return
    }
    let day = feedStoredPostsDay(time: now)
    let entryId = feedStoredPostsDayEntryId(day: day)
    var record = transaction.retrieveItemCacheEntry(id: entryId)?.get(FeedStoredPostsDay.self) ?? FeedStoredPostsDay(messageIds: [])
    var recorded = Set(record.messageIds)
    for id in ids where !recorded.contains(id) {
        recorded.insert(id)
        record.peerIds.append(id.peerId.toInt64())
        record.ids.append(id.id)
    }
    if let entry = CodableEntry(record) {
        transaction.putItemCacheEntry(id: entryId, entry: entry)
    }
    let indexId = feedStoredPostsIndexEntryId()
    var index = transaction.retrieveItemCacheEntry(id: indexId)?.get(FeedStoredPostsIndex.self) ?? FeedStoredPostsIndex(days: [])
    if !index.days.contains(day) {
        index.days.append(day)
        for oldDay in index.days where Int64(day) - Int64(oldDay) > feedStoredPostsRecordMaxDays {
            transaction.removeItemCacheEntry(id: feedStoredPostsDayEntryId(day: oldDay))
        }
        index.days.removeAll(where: { Int64(day) - Int64($0) > feedStoredPostsRecordMaxDays })
        index.days.sort()
        if let entry = CodableEntry(index) {
            transaction.putItemCacheEntry(id: indexId, entry: entry)
        }
    }
}

/// Keeps for good the recorded posts among `ids`, and their albums: their records go. `ids` are what a message or a draft
/// of another chat names (`SeedConfiguration.messagesReferencedFromOtherChats`: a reply, from whichever path stored it,
/// and a reply draft) or what a forward draft holds (`TelegramEngine.Peers.setOpaqueChatInterfaceState`). A reply's
/// header and a draft's panel read the post from storage, and nothing fetches a reply target again once it was stored
/// when the reply came, so the cleanup must never take such a post.
func feedStoredPostsKeepReferenced(transaction: Transaction, ids: Set<MessageId>) {
    var named = Set<MessageId>()
    var isBroadcastChannel: [PeerId: Bool] = [:]
    for id in ids where id.namespace == Namespaces.Message.Cloud && id.peerId.namespace == Namespaces.Peer.CloudChannel {
        let isBroadcast: Bool
        if let cached = isBroadcastChannel[id.peerId] {
            isBroadcast = cached
        } else {
            if let channel = transaction.getPeer(id.peerId) as? TelegramChannel, case .broadcast = channel.info {
                isBroadcast = true
            } else {
                isBroadcast = false
            }
            isBroadcastChannel[id.peerId] = isBroadcast
        }
        if isBroadcast {
            named.insert(id)
        }
    }
    if named.isEmpty {
        return
    }
    let indexId = feedStoredPostsIndexEntryId()
    guard var index = transaction.retrieveItemCacheEntry(id: indexId)?.get(FeedStoredPostsIndex.self), !index.days.isEmpty else {
        return
    }
    // An album goes or stays as a whole.
    var kept = named
    for id in named {
        for member in transaction.getMessageGroup(id) ?? [] {
            kept.insert(member.id)
        }
    }
    var emptiedDays = Set<Int32>()
    for day in index.days {
        let entryId = feedStoredPostsDayEntryId(day: day)
        guard let record = transaction.retrieveItemCacheEntry(id: entryId)?.get(FeedStoredPostsDay.self) else {
            continue
        }
        let recorded = record.messageIds
        let remaining = recorded.filter { !kept.contains($0) }
        if remaining.count == recorded.count {
            continue
        }
        if remaining.isEmpty {
            transaction.removeItemCacheEntry(id: entryId)
            emptiedDays.insert(day)
        } else if let entry = CodableEntry(FeedStoredPostsDay(messageIds: remaining)) {
            transaction.putItemCacheEntry(id: entryId, entry: entry)
        }
    }
    if !emptiedDays.isEmpty {
        index.days.removeAll(where: { emptiedDays.contains($0) })
        if let entry = CodableEntry(index) {
            transaction.putItemCacheEntry(id: indexId, entry: entry)
        }
    }
}

/// The ids the account's live feeds hold in memory (For you keeps up to `forYouRetainedLimit` items, its window and what
/// it dropped): the cleanup leaves them alone. Updated on the feed's queue, read on the Postbox queue.
final class FeedLiveReferences {
    private let lock = NSLock()
    private var ids: [ObjectIdentifier: Set<MessageId>] = [:]

    func set(_ owner: ObjectIdentifier, ids: Set<MessageId>) {
        self.lock.lock()
        if ids.isEmpty {
            self.ids.removeValue(forKey: owner)
        } else {
            self.ids[owner] = ids
        }
        self.lock.unlock()
    }

    var all: Set<MessageId> {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        var result = Set<MessageId>()
        for (_, ids) in self.ids {
            result.formUnion(ids)
        }
        return result
    }
}

enum FeedStoredPostVerdict: Equatable {
    /// Nothing needs it: evicted.
    case evict
    /// Something needs it now (a view, a feed, the chat list, a folder, Downloads, a pin, a reply): looked at again in a
    /// later run.
    case keepForNow
    /// It belongs to the channel's history now, or the channel is one the user joined, or removing it would change a
    /// count: never evicted, its record goes.
    case keepForGood
    /// No longer stored: its record goes.
    case gone
}

/// What one cleanup transaction knows about what needs a stored post. Built once per transaction; per-channel answers
/// are cached.
final class FeedStoredPostsProtection {
    private let transaction: Transaction
    private let referencedIds: Set<MessageId>
    private let openPeerIds: Set<PeerId>
    private let folderPeerIds: Set<PeerId>
    private var peerVerdicts: [PeerId: FeedStoredPostVerdict?] = [:]
    private var peerReferencedIds: [PeerId: Set<MessageId>?] = [:]
    /// A channel with more stored messages than this is not scanned for replies: its posts stay.
    private let maxScannedMessages: Int

    init(transaction: Transaction, liveMessageIds: Set<MessageId>, maxScannedMessages: Int = 5000) {
        self.transaction = transaction
        self.maxScannedMessages = maxScannedMessages
        var referenced = liveMessageIds
        if let forYou = transaction.retrieveItemCacheEntry(id: forYouFeedCacheEntryId())?.get(CachedForYouFeed.self) {
            for case let .post(entry) in forYou.items {
                referenced.formUnion(entry.messageIds)
            }
        }
        // News reads the Added feed of filter 0 only (`NewsAddedFeedBinding`).
        if let added = transaction.retrieveItemCacheEntry(id: addedFeedCacheEntryId(filterId: 0))?.get(CachedAddedFeed.self) {
            for entry in added.entries {
                referenced.formUnion(entry.messageIds)
            }
        }
        for item in transaction.getOrderedListItems(collectionId: Namespaces.OrderedItemList.RecentDownloads) {
            if let download = item.contents.get(RecentDownloadItem.self) {
                referenced.insert(download.messageId)
            }
        }
        let openViews = transaction.openViewReferences()
        referenced.formUnion(openViews.messageIds)
        self.referencedIds = referenced
        self.openPeerIds = openViews.peerIds

        var folderPeerIds = Set<PeerId>()
        for filter in _internal_currentChatListFilters(transaction: transaction) {
            if case let .filter(_, _, _, data) = filter {
                folderPeerIds.formUnion(data.includePeers.peers)
                folderPeerIds.formUnion(data.includePeers.pinnedPeers)
                folderPeerIds.formUnion(data.excludePeers)
            }
        }
        self.folderPeerIds = folderPeerIds
    }

    /// nil: the channel lets its posts go; otherwise what every post of it gets.
    private func peerVerdict(_ peerId: PeerId) -> FeedStoredPostVerdict? {
        if let cached = self.peerVerdicts[peerId] {
            return cached
        }
        let verdict: FeedStoredPostVerdict?
        if let channel = self.transaction.getPeer(peerId) as? TelegramChannel, case .broadcast = channel.info, channel.participationStatus != .member {
            if self.transaction.getPeerChatListIndex(peerId) != nil || self.folderPeerIds.contains(peerId) || self.openPeerIds.contains(peerId) {
                verdict = .keepForNow
            } else {
                verdict = nil
            }
        } else {
            // Joined since (or no longer a broadcast channel): the channel's own history now.
            verdict = .keepForGood
        }
        self.peerVerdicts.updateValue(verdict, forKey: peerId)
        return verdict
    }

    /// The messages that stored messages of `peerId` reply to or were forwarded from (`MessageAttribute
    /// .associatedMessageIds`, the forward source), and the channel's pinned message. nil when the channel holds more
    /// than `maxScannedMessages`.
    private func referencedIds(in peerId: PeerId) -> Set<MessageId>? {
        if let cached = self.peerReferencedIds[peerId] {
            return cached
        }
        var result = Set<MessageId>()
        var count = 0
        var isComplete = true
        self.transaction.withAllMessages(peerId: peerId, namespace: nil, { message in
            count += 1
            if count > self.maxScannedMessages {
                isComplete = false
                return false
            }
            for attribute in message.attributes {
                result.formUnion(attribute.associatedMessageIds)
            }
            if let sourceMessageId = message.forwardInfo?.sourceMessageId {
                result.insert(sourceMessageId)
            }
            return true
        })
        if let pinnedMessageId = (self.transaction.getPeerCachedData(peerId: peerId) as? CachedChannelData)?.pinnedMessageId {
            result.insert(pinnedMessageId)
        }
        let value: Set<MessageId>? = isComplete ? result : nil
        self.peerReferencedIds.updateValue(value, forKey: peerId)
        return value
    }

    func verdict(_ id: MessageId) -> FeedStoredPostVerdict {
        guard let message = self.transaction.getMessage(id) else {
            return .gone
        }
        if let peerVerdict = self.peerVerdict(id.peerId) {
            return peerVerdict
        }
        if message.flags.contains(.Unsent) || message.flags.contains(.Failed) || message.flags.contains(.Sending) || !message.customTags.isEmpty {
            return .keepForGood
        }
        // An album goes or stays as a whole.
        let album = message.groupingKey == nil ? [message] : (self.transaction.getMessageGroup(id) ?? [message])
        for member in album {
            if !feedStoredPostLiesUnderHoles(transaction: self.transaction, message: member) {
                return .keepForGood
            }
            if feedStoredPostRemovalChangesACount(transaction: self.transaction, message: member) {
                return .keepForGood
            }
        }
        for member in album {
            if self.referencedIds.contains(member.id) || member.tags.contains(.pinned) || !member.localTags.isEmpty {
                return .keepForNow
            }
        }
        guard let channelReferences = self.referencedIds(in: id.peerId) else {
            return .keepForNow
        }
        for member in album where channelReferences.contains(member.id) {
            return .keepForNow
        }
        return .evict
    }
}

/// Whether `message` lies under a hole in every space of its chat it belongs to: the main history, each of its tags the
/// seed tracks holes for, and its thread. Then no history view shows it, and removing it leaves every space as the
/// no-hidden-gap rules want it (docs/state-sync.md): a message under a hole may be missing.
func feedStoredPostLiesUnderHoles(transaction: Transaction, message: Message) -> Bool {
    let id = message.id
    let holes = transaction.getHole(containing: id)
    guard holes[.everywhere] != nil else {
        return false
    }
    let trackedTags = telegramPostboxSeedConfiguration.messageHoles[id.peerId.namespace]?[id.namespace] ?? []
    for tag in message.tags where trackedTags.contains(tag) {
        if holes[.tag(tag)] == nil {
            return false
        }
    }
    if let threadId = message.threadId, telegramPostboxSeedConfiguration.messageThreadHoles(id.peerId.namespace, threadId)?.contains(id.namespace) ?? false {
        // The thread index answers the first hole above the id it is asked from, without a lower bound check: asked from
        // the id below, a hole that holds `id` is the one it answers, and it must hold it.
        let startId = id.id > Int32.min ? id.id - 1 : id.id
        let threadHoles = transaction.getThreadIndexHole(peerId: id.peerId, threadId: threadId, namespace: id.namespace, containing: startId)
        guard let threadHole = threadHoles[.everywhere], threadHole.contains(id.id) else {
            return false
        }
        for tag in message.tags {
            if let tagHole = threadHoles[.tag(tag)], !tagHole.contains(id.id) {
                return false
            }
        }
    }
    return true
}

/// Whether removing `message` would lower a count the server gave (a tag summary whose range takes it in): Postbox
/// removes one from a summary for every removal, but adds one on a store only for a message above the summary's range.
func feedStoredPostRemovalChangesACount(transaction: Transaction, message: Message) -> Bool {
    let id = message.id
    var tagMasks: [MessageTags] = [MessageTags()]
    for tag in message.tags {
        tagMasks.append(tag)
    }
    var threadIds: [Int64?] = [nil]
    if let threadId = message.threadId {
        threadIds.append(threadId)
    }
    for threadId in threadIds {
        for tagMask in tagMasks {
            if let summary = transaction.getMessageTagSummary(peerId: id.peerId, threadId: threadId, tagMask: tagMask, namespace: id.namespace, customTag: nil), summary.count > 0, summary.range.maxId >= id.id {
                return true
            }
        }
    }
    return false
}

struct FeedStoredPostsCleanupResult: Equatable {
    var examined: Int = 0
    var evicted: Int = 0
    var keptForNow: Int = 0
    var forgotten: Int = 0

    static func +(lhs: FeedStoredPostsCleanupResult, rhs: FeedStoredPostsCleanupResult) -> FeedStoredPostsCleanupResult {
        return FeedStoredPostsCleanupResult(examined: lhs.examined + rhs.examined, evicted: lhs.evicted + rhs.evicted, keptForNow: lhs.keptForNow + rhs.keptForNow, forgotten: lhs.forgotten + rhs.forgotten)
    }
}

/// One cleanup transaction: up to `limit` recorded posts of the oldest record that is `feedStoredPostsRetentionDays`
/// old, from where this run left it (`progress`: per day, the leading posts this run kept for now). `isDone` when no
/// record is left to look at. A record whose posts all went or were forgotten is removed.
func cleanupFeedStoredPostsStep(transaction: Transaction, liveMessageIds: Set<MessageId>, now: Int64, limit: Int, progress: inout [Int32: Int]) -> (result: FeedStoredPostsCleanupResult, isDone: Bool) {
    let indexId = feedStoredPostsIndexEntryId()
    guard var index = transaction.retrieveItemCacheEntry(id: indexId)?.get(FeedStoredPostsIndex.self) else {
        return (FeedStoredPostsCleanupResult(), true)
    }
    let today = Int64(feedStoredPostsDay(time: now))
    for day in index.days.sorted() where today - Int64(day) >= feedStoredPostsRetentionDays {
        let entryId = feedStoredPostsDayEntryId(day: day)
        guard let record = transaction.retrieveItemCacheEntry(id: entryId)?.get(FeedStoredPostsDay.self) else {
            index.days.removeAll(where: { $0 == day })
            if let entry = CodableEntry(index) {
                transaction.putItemCacheEntry(id: indexId, entry: entry)
            }
            continue
        }
        let ids = record.messageIds
        let skip = min(progress[day] ?? 0, ids.count)
        if skip >= ids.count {
            continue
        }
        let end = min(ids.count, skip + max(1, limit))
        // One record is looked at per transaction: what needs a post is read once for it.
        let protection = FeedStoredPostsProtection(transaction: transaction, liveMessageIds: liveMessageIds)
        var result = FeedStoredPostsCleanupResult()
        var evict: [MessageId] = []
        var keptForNow: [MessageId] = []
        for id in ids[skip ..< end] {
            result.examined += 1
            switch protection.verdict(id) {
            case .evict:
                evict.append(id)
            case .keepForNow:
                keptForNow.append(id)
            case .keepForGood, .gone:
                result.forgotten += 1
            }
        }
        // An album's messages were judged together; evict each once.
        var evictedIds = Set<MessageId>()
        var evictList: [MessageId] = []
        for id in evict where evictedIds.insert(id).inserted {
            evictList.append(id)
        }
        if !evictList.isEmpty {
            transaction.evictMessages(evictList)
        }
        result.evicted = evictList.count
        result.keptForNow = keptForNow.count
        let remaining = Array(ids[0 ..< skip]) + keptForNow + Array(ids[end...])
        progress[day] = skip + keptForNow.count
        if remaining.isEmpty {
            transaction.removeItemCacheEntry(id: entryId)
            index.days.removeAll(where: { $0 == day })
            if let entry = CodableEntry(index) {
                transaction.putItemCacheEntry(id: indexId, entry: entry)
            }
        } else if remaining != ids, let entry = CodableEntry(FeedStoredPostsDay(messageIds: remaining)) {
            transaction.putItemCacheEntry(id: entryId, entry: entry)
        }
        return (result, false)
    }
    return (FeedStoredPostsCleanupResult(), true)
}

/// A cleanup run: transactions of up to `chunk` posts each, until no record is left to look at, `budget` posts were
/// looked at, or `shouldContinue` (asked before each transaction) says stop.
func _internal_cleanupFeedStoredPosts(postbox: Postbox, liveMessageIds: @escaping () -> Set<MessageId>, now: Int64, budget: Int = 2000, chunk: Int = 250, shouldContinue: @escaping () -> Bool = { true }) -> Signal<FeedStoredPostsCleanupResult, NoError> {
    let progress = Atomic<[Int32: Int]>(value: [:])
    func step(_ accumulated: FeedStoredPostsCleanupResult) -> Signal<FeedStoredPostsCleanupResult, NoError> {
        if accumulated.examined >= budget || !shouldContinue() {
            return .single(accumulated)
        }
        let limit = min(chunk, budget - accumulated.examined)
        return postbox.transaction { transaction -> (result: FeedStoredPostsCleanupResult, isDone: Bool) in
            var current = progress.with { $0 }
            let stepResult = cleanupFeedStoredPostsStep(transaction: transaction, liveMessageIds: liveMessageIds(), now: now, limit: limit, progress: &current)
            let _ = progress.swap(current)
            return stepResult
        }
        |> mapToSignal { stepResult, isDone -> Signal<FeedStoredPostsCleanupResult, NoError> in
            let total = accumulated + stepResult
            if isDone {
                return .single(total)
            }
            return step(total)
        }
    }
    return step(FeedStoredPostsCleanupResult())
}
