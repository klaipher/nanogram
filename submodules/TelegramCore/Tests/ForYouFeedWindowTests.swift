import XCTest
import Postbox
@testable import TelegramCore

/// For you's window (Nanogram, owner decision 2026-12-02, B1): the screen shows at most `windowLimit` items around the
/// reading position, the rest stays in the feed as references, the window's edges bring it back, and the feed keeps
/// at most `retainedLimit` items, never its stored top.
final class ForYouFeedWindowTests: XCTestCase {
    private let channel = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(1))

    private func messageId(_ id: Int32) -> MessageId {
        return MessageId(peerId: self.channel, namespace: Namespaces.Message.Cloud, id: id)
    }

    private func post(_ id: Int32) -> EngineForYouItem {
        return .post(EngineFeedEntry(position: EngineFeedPosition(date: id, peerId: self.channel, id: id), messageIds: [self.messageId(id)], groupingKey: nil))
    }

    private func posts(_ ids: [Int32]) -> [EngineForYouItem] {
        return ids.map { self.post($0) }
    }

    private func ids(_ items: [EngineForYouItem]) -> [Int32] {
        return items.map { item -> Int32 in
            if case let .post(entry) = item {
                return entry.messageIds[0].id
            }
            return 0
        }
    }

    func testTheStoredSnapshotOpensAsTheWindow() {
        let window = ForYouFeedWindow(items: self.posts([1, 2, 3]), windowLimit: 3, restoreChunk: 2, retainedLimit: 9, protectedTop: 3)
        XCTAssertEqual(self.ids(window.items), [1, 2, 3])
        XCTAssertTrue(window.itemsAbove.isEmpty)
        XCTAssertFalse(window.hasItemsBelow)
    }

    /// A refresh read at the top: its posts go on top and the window drops its bottom, which stays in the feed.
    func testARefreshAtTheTopKeepsTheTopAndDropsTheBottom() {
        var window = ForYouFeedWindow(items: self.posts([1, 2, 3, 4]), windowLimit: 4, restoreChunk: 2, retainedLimit: 12, protectedTop: 4)
        let added = window.prepend(self.posts([10, 11]), readingPosition: self.messageId(1))
        XCTAssertEqual(added, 2)
        XCTAssertEqual(self.ids(window.items), [10, 11, 1, 2])
        XCTAssertTrue(window.itemsAbove.isEmpty)
        XCTAssertTrue(window.hasItemsBelow)
        XCTAssertEqual(self.ids(window.all), [10, 11, 1, 2, 3, 4])
    }

    /// A refresh landing while the user reads further down (an open's refresh): the post read stays in the window and
    /// the farthest items go, here the new ones on top, which wait above it.
    func testARefreshWhileReadingDeepKeepsThePostReadInTheWindow() {
        var window = ForYouFeedWindow(items: self.posts([1, 2, 3, 4]), windowLimit: 4, restoreChunk: 2, retainedLimit: 12, protectedTop: 4)
        window.prepend(self.posts([10, 11]), readingPosition: self.messageId(4))
        XCTAssertEqual(self.ids(window.items), [1, 2, 3, 4])
        XCTAssertEqual(self.ids(window.itemsAbove), [10, 11])
        XCTAssertFalse(window.hasItemsBelow)
    }

    /// A window below the top keeps what it shows when a refresh lands: the batch waits above it.
    func testARefreshIntoAWindowBelowTheTopWaitsAboveIt() {
        var window = ForYouFeedWindow(items: self.posts([1, 2, 3, 4, 5, 6]), windowLimit: 3, restoreChunk: 2, retainedLimit: 20, protectedTop: 3)
        window.extendBelow(readingPosition: self.messageId(5))
        XCTAssertEqual(self.ids(window.items), [3, 4, 5])
        window.prepend(self.posts([10]), readingPosition: self.messageId(5))
        XCTAssertEqual(self.ids(window.items), [3, 4, 5])
        XCTAssertEqual(self.ids(window.itemsAbove), [10, 1, 2])
        XCTAssertTrue(window.hasItemsBelow)
    }

    /// A load-more read at the bottom: the window drops its top, which the top edge brings back; the bottom edge then
    /// brings back what that dropped, before anything is asked from the server.
    func testALoadMoreAtTheBottomDropsTheTopAndTheEdgesBringItemsBack() {
        var window = ForYouFeedWindow(items: self.posts([1, 2, 3, 4, 5, 6]), windowLimit: 6, restoreChunk: 2, retainedLimit: 20, protectedTop: 6)
        XCTAssertEqual(window.append(self.posts([7, 8]), readingPosition: self.messageId(6)), 2)
        XCTAssertEqual(self.ids(window.items), [3, 4, 5, 6, 7, 8])
        XCTAssertEqual(self.ids(window.itemsAbove), [1, 2])
        XCTAssertFalse(window.hasItemsBelow)

        XCTAssertTrue(window.extendAbove(readingPosition: self.messageId(3)))
        XCTAssertEqual(self.ids(window.items), [1, 2, 3, 4, 5, 6])
        XCTAssertTrue(window.itemsAbove.isEmpty)
        XCTAssertTrue(window.hasItemsBelow)
        XCTAssertFalse(window.extendAbove(readingPosition: self.messageId(1)))

        XCTAssertTrue(window.extendBelow(readingPosition: self.messageId(6)))
        XCTAssertEqual(self.ids(window.items), [3, 4, 5, 6, 7, 8])
        XCTAssertFalse(window.extendBelow(readingPosition: self.messageId(8)))
    }

    /// Without a reading position in the window, a batch read from the top keeps the top and one read from the bottom
    /// keeps the bottom.
    func testWithoutAReadingPositionTheBatchSideIsKept() {
        var top = ForYouFeedWindow(items: self.posts([1, 2, 3]), windowLimit: 3, restoreChunk: 2, retainedLimit: 20, protectedTop: 3)
        top.prepend(self.posts([10]), readingPosition: nil)
        XCTAssertEqual(self.ids(top.items), [10, 1, 2])

        var bottom = ForYouFeedWindow(items: self.posts([1, 2, 3]), windowLimit: 3, restoreChunk: 2, retainedLimit: 20, protectedTop: 3)
        bottom.append(self.posts([4]), readingPosition: self.messageId(99))
        XCTAssertEqual(self.ids(bottom.items), [2, 3, 4])
    }

    /// A batch of posts the feed has already adds nothing: the load-more is exhausted.
    func testABatchOfKnownPostsAddsNothing() {
        var window = ForYouFeedWindow(items: self.posts([1, 2, 3]), windowLimit: 3, restoreChunk: 2, retainedLimit: 20, protectedTop: 3)
        XCTAssertEqual(window.append(self.posts([2, 3]), readingPosition: nil), 0)
        XCTAssertEqual(window.prepend(self.posts([1]), readingPosition: nil), 0)
        XCTAssertEqual(self.ids(window.all), [1, 2, 3])
    }

    /// A load-more's interests block replaces the old one, which leaves the list: the window keeps its own items.
    func testALoadMoreWithAnInterestsBlockKeepsTheWindowOnItsItems() {
        var window = ForYouFeedWindow(items: [self.post(1), .interests, self.post(2), self.post(3)], windowLimit: 3, restoreChunk: 2, retainedLimit: 20, protectedTop: 3)
        window.extendBelow(readingPosition: self.messageId(3))
        XCTAssertEqual(window.items, [.interests, self.post(2), self.post(3)])
        window.append([self.post(4), .interests, self.post(5)], readingPosition: self.messageId(3))
        XCTAssertEqual(window.all, [self.post(1), self.post(2), self.post(3), self.post(4), .interests, self.post(5)])
        XCTAssertEqual(window.items, [self.post(2), self.post(3), self.post(4)])
        XCTAssertEqual(window.itemsAbove, [self.post(1)])
        XCTAssertTrue(window.hasInterestsOutsideWindow)
    }

    /// A load-more landing after the window dropped its bottom goes below it.
    func testALoadMoreBelowADroppedBottomStaysBelowTheWindow() {
        var window = ForYouFeedWindow(items: self.posts([1, 2, 3, 4]), windowLimit: 4, restoreChunk: 2, retainedLimit: 20, protectedTop: 4)
        window.prepend(self.posts([10, 11]), readingPosition: self.messageId(10))
        XCTAssertEqual(self.ids(window.items), [10, 11, 1, 2])
        window.append(self.posts([5]), readingPosition: self.messageId(10))
        XCTAssertEqual(self.ids(window.items), [10, 11, 1, 2])
        XCTAssertEqual(self.ids(window.all), [10, 11, 1, 2, 3, 4, 5])
    }

    func testMoveToTopShowsTheFeedsTop() {
        var window = ForYouFeedWindow(items: self.posts([1, 2, 3, 4, 5]), windowLimit: 2, restoreChunk: 2, retainedLimit: 20, protectedTop: 2)
        window.extendBelow(readingPosition: self.messageId(4))
        XCTAssertTrue(window.hasItemsAbove)
        XCTAssertTrue(window.moveToTop())
        XCTAssertEqual(self.ids(window.items), [1, 2])
        XCTAssertFalse(window.moveToTop())
    }

    /// Past the retained limit the items farthest from the window go: above it from just under the stored top, which
    /// stays, so a relaunch still opens on the newest posts.
    func testRetentionKeepsTheWindowAndTheStoredTop() {
        var window = ForYouFeedWindow(items: self.posts([1, 2]), windowLimit: 2, restoreChunk: 1, retainedLimit: 4, protectedTop: 1)
        window.append(self.posts([3, 4]), readingPosition: self.messageId(4))
        XCTAssertEqual(self.ids(window.items), [3, 4])
        window.append(self.posts([5, 6]), readingPosition: self.messageId(6))
        XCTAssertEqual(self.ids(window.all), [1, 4, 5, 6])
        XCTAssertEqual(self.ids(window.items), [5, 6])
        XCTAssertEqual(self.ids(window.itemsAbove), [1, 4])
    }

    /// Below the window, the end of the feed goes first.
    func testRetentionDropsTheEndBelowATopWindow() {
        var window = ForYouFeedWindow(items: self.posts([1, 2]), windowLimit: 2, restoreChunk: 1, retainedLimit: 4, protectedTop: 2)
        window.prepend(self.posts([3, 4]), readingPosition: nil)
        window.prepend(self.posts([5, 6]), readingPosition: nil)
        XCTAssertEqual(self.ids(window.all), [5, 6, 3, 4])
        XCTAssertEqual(self.ids(window.items), [5, 6])
    }

    /// Every id the feed keeps counts, window or not: the stored-post cleanup leaves them alone.
    func testAllMessageIdsCoverTheDroppedItems() {
        var window = ForYouFeedWindow(items: self.posts([1, 2, 3]), windowLimit: 2, restoreChunk: 1, retainedLimit: 9, protectedTop: 2)
        window.extendBelow(readingPosition: self.messageId(3))
        XCTAssertEqual(window.allMessageIds, Set([1, 2, 3].map { self.messageId($0) }))
    }
}
