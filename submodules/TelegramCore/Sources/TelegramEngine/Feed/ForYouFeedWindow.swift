import Foundation
import Postbox

/// How many items For you shows at once: the rows, the messages they read and the ids each change resolves again.
/// As many as the stored snapshot.
let forYouWindowLimit = forYouSnapshotLimit
/// How many items a window edge brings back from the ones it dropped (`ForYouFeedWindow.extendAbove/extendBelow`).
let forYouRestoreChunk = 100
/// How many items the feed keeps in all, window included: the dropped ones are references only (no message is read
/// for them), kept so that scrolling back brings them back. Three windows. Past it, the items farthest from the window
/// are dropped for good (`retain()`): a scroll back up then goes from the window straight to the stored top, skipping
/// them, and the ones dropped below are not asked again (the bottom edge asks the server for its next batch).
let forYouRetainedLimit = 900

/// For you's list and the part of it the screen shows (Nanogram, owner decision 2026-12-02, B1).
///
/// Upstream kept every batch in one list that only grew (+100 per refresh, +40 per load-more) and the screen read
/// the messages of all of it again at every change. Here `all` holds what the feed knows, in feed order, and only the
/// window `all[lowerBound ..< upperBound]`, at most `forYouWindowLimit` items around the reading position, is shown.
/// A batch that grows the window past that drops the items farthest from the reading position (the bottom after a
/// refresh read at the top, the top after a load-more read at the bottom); they stay in `all`, and the window's edge
/// brings them back. `all` itself keeps at most `forYouRetainedLimit` items, never dropping the window or the top
/// `forYouSnapshotLimit` (what is stored, so a relaunch shows the newest posts); what it drops past that is gone for
/// good, and no edge brings it back.
struct ForYouFeedWindow: Equatable {
    private(set) var all: [EngineForYouItem]
    private(set) var lowerBound: Int
    private(set) var upperBound: Int

    let windowLimit: Int
    let restoreChunk: Int
    let retainedLimit: Int
    /// The top of `all` the retention never drops: the stored snapshot.
    let protectedTop: Int

    init(items: [EngineForYouItem], windowLimit: Int = forYouWindowLimit, restoreChunk: Int = forYouRestoreChunk, retainedLimit: Int = forYouRetainedLimit, protectedTop: Int = forYouSnapshotLimit) {
        self.windowLimit = max(1, windowLimit)
        self.restoreChunk = max(1, restoreChunk)
        self.retainedLimit = max(self.windowLimit, retainedLimit)
        self.protectedTop = max(0, protectedTop)
        self.all = items
        self.lowerBound = 0
        self.upperBound = min(items.count, self.windowLimit)
        self.retain()
    }

    /// What the screen shows.
    var items: [EngineForYouItem] {
        return Array(self.all[self.lowerBound ..< self.upperBound])
    }

    /// The items above the window, dropped from it: references only.
    var itemsAbove: [EngineForYouItem] {
        return Array(self.all[0 ..< self.lowerBound])
    }

    var hasItemsAbove: Bool {
        return self.lowerBound > 0
    }

    var hasItemsBelow: Bool {
        return self.upperBound < self.all.count
    }

    /// The feed's interests block lies outside the window: the screen must not put one of its own on top.
    var hasInterestsOutsideWindow: Bool {
        return self.all[0 ..< self.lowerBound].contains(.interests) || self.all[self.upperBound...].contains(.interests)
    }

    /// The message ids of every item kept, window or not.
    var allMessageIds: Set<MessageId> {
        var result = Set<MessageId>()
        for case let .post(entry) in self.all {
            result.formUnion(entry.messageIds)
        }
        return result
    }

    var postCount: Int {
        return forYouPostCount(self.all)
    }

    /// A refresh's batch (`prependingForYouBatch`): its new posts go on top of `all`. A window at the top takes them;
    /// a window further down keeps what it shows, and they wait above it. Returns how many posts the batch added.
    @discardableResult
    mutating func prepend(_ batch: [EngineForYouItem], readingPosition: MessageId?) -> Int {
        let previousPostCount = forYouPostCount(self.all)
        let merged = prependingForYouBatch(self.all, batch)
        // A refresh merges repeated posts in place and only puts new items on top (it never moves or removes an item
        // already in the list), so the old items sit `added` further down.
        let added = merged.count - self.all.count
        let addedPosts = forYouPostCount(merged) - previousPostCount
        guard added >= 0 else {
            self.all = merged
            self.lowerBound = 0
            self.upperBound = min(merged.count, self.windowLimit)
            self.retain()
            return max(0, addedPosts)
        }
        self.all = merged
        if self.lowerBound == 0 {
            self.upperBound += added
        } else {
            self.lowerBound += added
            self.upperBound += added
        }
        self.trim(readingPosition: readingPosition, keepsTop: true)
        self.retain()
        return addedPosts
    }

    /// A load-more's batch (`appendingForYouBatch`): its new posts go at the end of `all`, into the window when it
    /// reaches the end. Returns how many posts the batch added.
    @discardableResult
    mutating func append(_ batch: [EngineForYouItem], readingPosition: MessageId?) -> Int {
        let previousPostCount = forYouPostCount(self.all)
        let wasAtEnd = self.upperBound == self.all.count
        // A batch with an interests block replaces the old one (`mergingForYouBatch`): the old marker leaves the list,
        // and the items after it move up by one.
        var removedMarkers: [Int] = []
        if batch.contains(.interests) {
            for (index, item) in self.all.enumerated() where item == .interests {
                removedMarkers.append(index)
            }
        }
        let merged = appendingForYouBatch(self.all, batch)
        let addedPosts = forYouPostCount(merged) - previousPostCount
        let lower = self.lowerBound - removedMarkers.filter({ $0 < self.lowerBound }).count
        let upper = wasAtEnd ? merged.count : self.upperBound - removedMarkers.filter({ $0 < self.upperBound }).count
        self.all = merged
        self.lowerBound = max(0, min(lower, merged.count))
        self.upperBound = max(self.lowerBound, min(upper, merged.count))
        self.trim(readingPosition: readingPosition, keepsTop: false)
        self.retain()
        return addedPosts
    }

    /// The window's top edge was reached: up to `restoreChunk` dropped items come back above it. False when none
    /// were dropped.
    @discardableResult
    mutating func extendAbove(readingPosition: MessageId?) -> Bool {
        guard self.lowerBound > 0 else {
            return false
        }
        self.lowerBound = max(0, self.lowerBound - self.restoreChunk)
        self.trim(readingPosition: readingPosition, keepsTop: true)
        return true
    }

    /// The window's bottom edge was reached: up to `restoreChunk` dropped items come back below it, before anything
    /// is asked from the server. False when none were dropped.
    @discardableResult
    mutating func extendBelow(readingPosition: MessageId?) -> Bool {
        guard self.upperBound < self.all.count else {
            return false
        }
        self.upperBound = min(self.all.count, self.upperBound + self.restoreChunk)
        self.trim(readingPosition: readingPosition, keepsTop: false)
        return true
    }

    /// The feed's top in the window (a scroll to the top, a pull, Reload Feed). False when it is there already.
    @discardableResult
    mutating func moveToTop() -> Bool {
        let upper = min(self.all.count, self.windowLimit)
        if self.lowerBound == 0 && self.upperBound >= upper {
            return false
        }
        self.lowerBound = 0
        self.upperBound = upper
        return true
    }

    /// The index in `all` of the post holding `messageId`, looked for in the window.
    private func windowIndex(of messageId: MessageId) -> Int? {
        for index in self.lowerBound ..< self.upperBound {
            if case let .post(entry) = self.all[index], entry.messageIds.contains(messageId) {
                return index
            }
        }
        return nil
    }

    /// A window longer than `windowLimit` drops what lies farthest from the reading position: it keeps the
    /// `windowLimit` items centred on it, as far as the window's own ends allow. Without a reading position in the
    /// window it keeps its top (`keepsTop`, a batch read from there) or its bottom.
    private mutating func trim(readingPosition: MessageId?, keepsTop: Bool) {
        guard self.upperBound - self.lowerBound > self.windowLimit else {
            return
        }
        let lower: Int
        if let readingPosition, let anchor = self.windowIndex(of: readingPosition) {
            lower = min(max(anchor - self.windowLimit / 2, self.lowerBound), self.upperBound - self.windowLimit)
        } else if keepsTop {
            lower = self.lowerBound
        } else {
            lower = self.upperBound - self.windowLimit
        }
        self.lowerBound = lower
        self.upperBound = lower + self.windowLimit
    }

    /// Past `retainedLimit` items, those farthest from the window go: below it from the end, above it from just
    /// under the protected top. The window and the protected top always stay.
    private mutating func retain() {
        while self.all.count > self.retainedLimit {
            let protectedTop = min(self.protectedTop, self.lowerBound)
            let belowDistance = self.all.count - self.upperBound
            let aboveDistance = self.lowerBound - protectedTop
            if belowDistance <= 0 && aboveDistance <= 0 {
                break
            }
            if belowDistance >= aboveDistance {
                self.all.removeLast()
            } else {
                self.all.remove(at: protectedTop)
                self.lowerBound -= 1
                self.upperBound -= 1
            }
        }
    }
}
