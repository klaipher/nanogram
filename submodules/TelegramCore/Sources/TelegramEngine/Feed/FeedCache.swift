import Foundation
import Postbox

/// The kinds of entry in the feed's one cache collection (`Namespaces.CachedItemCollection.feed`): the first
/// byte of every key.
private enum FeedCacheKind: UInt8 {
    case addedFeed = 0
    case forYouFeed = 1
    case interestCategories = 2
    case readState = 3
    case sponsoredMessages = 4
    /// Nanogram (B2): the posts the feed added to the database on one day (`FeedStoredPostsDay`).
    case storedPosts = 5
    /// Nanogram (B2): the days with such a record (`FeedStoredPostsIndex`).
    case storedPostsIndex = 6
    /// News's saved settings (`EngineFeedSettings`). Upstream stores this as 5; 5 and 6 are already taken by
    /// the stored-posts records that shipped in our builds, so the settings use 7 here.
    case settings = 7
}

private func feedCacheEntryId(_ kind: FeedCacheKind, filterId: Int32? = nil) -> ItemCacheEntryId {
    let key = ValueBoxKey(length: filterId == nil ? 1 : 5)
    key.setUInt8(0, value: kind.rawValue)
    if let filterId {
        key.setInt32(1, value: filterId)
    }
    return ItemCacheEntryId(collectionId: Namespaces.CachedItemCollection.feed, key: key)
}

func addedFeedCacheEntryId(filterId: Int32) -> ItemCacheEntryId {
    return feedCacheEntryId(.addedFeed, filterId: filterId)
}

func feedReadStateEntryId(filterId: Int32) -> ItemCacheEntryId {
    return feedCacheEntryId(.readState, filterId: filterId)
}

func forYouFeedCacheEntryId() -> ItemCacheEntryId {
    return feedCacheEntryId(.forYouFeed)
}

/// A feed's last ads answer (`FeedSponsoredMessagesContext`): the kind, then the feed.
func feedSponsoredMessagesEntryId(_ feed: EngineFeedSponsoredMessagesFeed) -> ItemCacheEntryId {
    let key = ValueBoxKey(length: 2)
    key.setUInt8(0, value: FeedCacheKind.sponsoredMessages.rawValue)
    key.setUInt8(1, value: feed.rawValue)
    return ItemCacheEntryId(collectionId: Namespaces.CachedItemCollection.feed, key: key)
}

func feedInterestCategoriesEntryId() -> ItemCacheEntryId {
    return feedCacheEntryId(.interestCategories)
}

/// The record of the posts the feed added on `day` (days since 1970 by the device clock): the kind, then the day.
func feedStoredPostsDayEntryId(day: Int32) -> ItemCacheEntryId {
    return feedCacheEntryId(.storedPosts, filterId: day)
}

func feedStoredPostsIndexEntryId() -> ItemCacheEntryId {
    return feedCacheEntryId(.storedPostsIndex)
}

/// News's saved settings (`EngineFeedSettings`), from every answer that carries them.
func feedSettingsEntryId() -> ItemCacheEntryId {
    return feedCacheEntryId(.settings)
}

struct CachedAddedFeed: Codable, Equatable {
    var entries: [EngineFeedEntry]
    var readMaxPosition: EngineFeedPosition?
}

struct CachedForYouFeed: Codable, Equatable {
    var items: [EngineForYouItem]
}

/// The read mark of one feed, written by this session's reads and by `updateReadFeed` from other sessions.
struct FeedReadState: Codable, Equatable {
    var maxPosition: EngineFeedPosition
}

/// The state to store after a read mark arrives, or nil to keep the current one (it never moves back).
func updatedFeedReadState(current: FeedReadState?, maxPosition: EngineFeedPosition) -> FeedReadState? {
    guard let advanced = advancedFeedReadPosition(current: current?.maxPosition, candidate: maxPosition) else {
        return nil
    }
    return FeedReadState(maxPosition: advanced)
}

/// The read mark the stored Added window opens with: the later of the window's own (`CachedAddedFeed.readMaxPosition`,
/// written with its pages) and the read state's (`FeedReadState`, written by every read commit and by other sessions).
/// Nanogram: a read commit writes only the small read state, not the whole window again, so the window's own mark can
/// lag behind it.
func addedFeedSnapshotReadMark(cached: EngineFeedPosition?, readState: EngineFeedPosition?) -> EngineFeedPosition? {
    guard let readState else {
        return cached
    }
    return advancedFeedReadPosition(current: cached, candidate: readState) ?? cached
}

/// What a read commit of Added sends (Nanogram): `pending`, the highest mark read since the last commit, unless the
/// feed's mark (`current`) has meanwhile moved past it from elsewhere (another session's `updateReadFeed`, the server's
/// first page). Then nil: sending it would only repeat an older mark to the server, and the stored one never moves back.
func addedFeedReadCommitPosition(pending: EngineFeedPosition, current: EngineFeedPosition?) -> EngineFeedPosition? {
    if let current, current > pending {
        return nil
    }
    return pending
}

/// The mark Added's first page sends again (Nanogram): the local mark (`local`) when the server's (`server`, the page's
/// `read_max_position`, nil for none) is behind it, so a commit never reached the server. The stored window carries the
/// mark before its commit (a page's answer stores it while reads gather for 3 s), so a kill or a crash then leaves it
/// ahead; so does a `feed.readFeed` that failed. Re-reading those posts would send nothing, as the local mark never
/// moves back. nil when the server has it or a later one, or while a commit is pending (`isCommitPending`: it sends it).
func addedFeedReadMarkToResend(local: EngineFeedPosition?, server: EngineFeedPosition?, isCommitPending: Bool) -> EngineFeedPosition? {
    guard let local, !isCommitPending else {
        return nil
    }
    if let server, server >= local {
        return nil
    }
    return local
}

func applyFeedReadState(transaction: Transaction, filterId: Int32, maxPosition: EngineFeedPosition) {
    let entryId = feedReadStateEntryId(filterId: filterId)
    let current = transaction.retrieveItemCacheEntry(id: entryId)?.get(FeedReadState.self)
    if let updated = updatedFeedReadState(current: current, maxPosition: maxPosition), let entry = CodableEntry(updated) {
        transaction.putItemCacheEntry(id: entryId, entry: entry)
    }
}
