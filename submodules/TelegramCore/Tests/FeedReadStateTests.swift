import XCTest
import Postbox
@testable import TelegramCore

final class FeedReadStateTests: XCTestCase {
    private let channel = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(5))

    // The feed's caches share one TelegramCore collection, which must stay below the app-specific range
    // (applicationSpecificItemCacheCollectionId starts at 64). Every kind is here, the ads' (4) and the stored posts'
    // records (5, a day's posts; 6, the days) included: a key one of them shares would overwrite another's entry.
    func testFeedCachesShareOneCollectionWithDistinctKeys() {
        let ids = [
            addedFeedCacheEntryId(filterId: 0), addedFeedCacheEntryId(filterId: 1),
            feedReadStateEntryId(filterId: 0), feedReadStateEntryId(filterId: 1),
            forYouFeedCacheEntryId(), feedInterestCategoriesEntryId(),
            feedSponsoredMessagesEntryId(.forYou), feedSponsoredMessagesEntryId(.added),
            feedStoredPostsDayEntryId(day: 0), feedStoredPostsDayEntryId(day: 1), feedStoredPostsDayEntryId(day: 20_000),
            feedStoredPostsIndexEntryId()
        ]
        XCTAssertEqual(Set(ids.map(\.collectionId)), [Namespaces.CachedItemCollection.feed])
        XCTAssertLessThan(Namespaces.CachedItemCollection.feed, 64)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testFirstReadMarkIsStored() {
        let position = EngineFeedPosition(date: 100, peerId: self.channel, id: 1)
        XCTAssertEqual(updatedFeedReadState(current: nil, maxPosition: position), FeedReadState(maxPosition: position))
    }

    func testOlderReadMarkFromAnotherSessionIsIgnored() {
        let newer = EngineFeedPosition(date: 200, peerId: self.channel, id: 2)
        let older = EngineFeedPosition(date: 100, peerId: self.channel, id: 1)
        XCTAssertNil(updatedFeedReadState(current: FeedReadState(maxPosition: newer), maxPosition: older))
    }

    // A read commit stores only the read state (Nanogram), so the stored window opens at the later of the two marks.
    func testTheStoredWindowOpensAtTheReadStatesMarkWhenItIsLater() {
        let windowMark = EngineFeedPosition(date: 100, peerId: self.channel, id: 1)
        let readStateMark = EngineFeedPosition(date: 200, peerId: self.channel, id: 2)
        XCTAssertEqual(addedFeedSnapshotReadMark(cached: windowMark, readState: readStateMark), readStateMark)
        XCTAssertEqual(addedFeedSnapshotReadMark(cached: nil, readState: readStateMark), readStateMark)
    }

    func testTheStoredWindowKeepsItsOwnMarkWhenTheReadStateIsOlderOrMissing() {
        let windowMark = EngineFeedPosition(date: 200, peerId: self.channel, id: 2)
        let readStateMark = EngineFeedPosition(date: 100, peerId: self.channel, id: 1)
        XCTAssertEqual(addedFeedSnapshotReadMark(cached: windowMark, readState: readStateMark), windowMark)
        XCTAssertEqual(addedFeedSnapshotReadMark(cached: windowMark, readState: windowMark), windowMark)
        XCTAssertEqual(addedFeedSnapshotReadMark(cached: windowMark, readState: nil), windowMark)
        XCTAssertNil(addedFeedSnapshotReadMark(cached: nil, readState: nil))
    }

    // Nanogram (owner decision 2026-12-02): Added's reads gather for 3 s into one read commit (`feed.readFeed`).
    func testAddedReadsGatherForThreeSecondsPerCommit() {
        XCTAssertEqual(addedFeedReadCommitInterval, 3.0)
    }

    func testAReadCommitSendsTheHighestMarkReadSinceTheLast() {
        let pending = EngineFeedPosition(date: 200, peerId: self.channel, id: 2)
        XCTAssertEqual(addedFeedReadCommitPosition(pending: pending, current: nil), pending)
        XCTAssertEqual(addedFeedReadCommitPosition(pending: pending, current: pending), pending)
    }

    // Another session (or the server's first page) moved the mark past the pending one: nothing older is sent back.
    func testAReadCommitSendsNothingOnceTheMarkMovedPastItFromElsewhere() {
        let pending = EngineFeedPosition(date: 200, peerId: self.channel, id: 2)
        let later = EngineFeedPosition(date: 300, peerId: self.channel, id: 3)
        XCTAssertNil(addedFeedReadCommitPosition(pending: pending, current: later))
    }

    // A local mark the server's first page is behind (a commit lost to a kill, a crash or a failed request; the stored
    // window carries the mark before its commit) is sent again with that page: re-reading those posts would send nothing.
    func testTheFirstPageSendsAgainALocalMarkTheServerIsBehind() {
        let older = EngineFeedPosition(date: 100, peerId: self.channel, id: 1)
        let newer = EngineFeedPosition(date: 200, peerId: self.channel, id: 2)
        XCTAssertEqual(addedFeedReadMarkToResend(local: newer, server: older, isCommitPending: false), newer)
        XCTAssertEqual(addedFeedReadMarkToResend(local: newer, server: nil, isCommitPending: false), newer)
    }

    // The server has the mark or a later one, there is none, or a commit pending will send it: nothing is sent again.
    func testTheFirstPageSendsNothingWhenTheServerHasTheMark() {
        let older = EngineFeedPosition(date: 100, peerId: self.channel, id: 1)
        let newer = EngineFeedPosition(date: 200, peerId: self.channel, id: 2)
        XCTAssertNil(addedFeedReadMarkToResend(local: newer, server: newer, isCommitPending: false))
        XCTAssertNil(addedFeedReadMarkToResend(local: older, server: newer, isCommitPending: false))
        XCTAssertNil(addedFeedReadMarkToResend(local: nil, server: newer, isCommitPending: false))
        XCTAssertNil(addedFeedReadMarkToResend(local: nil, server: nil, isCommitPending: false))
        XCTAssertNil(addedFeedReadMarkToResend(local: newer, server: older, isCommitPending: true))
    }

    func testCachedAddedFeedRoundTripsThroughCodableEntry() {
        let entry = EngineFeedEntry(position: EngineFeedPosition(date: 100, peerId: self.channel, id: 3), messageIds: [MessageId(peerId: self.channel, namespace: Namespaces.Message.Cloud, id: 3)], groupingKey: nil)
        let cached = CachedAddedFeed(entries: [entry], readMaxPosition: entry.position)
        XCTAssertEqual(CodableEntry(cached)?.get(CachedAddedFeed.self), cached)
    }

    func testCachedForYouFeedRoundTripsThroughCodableEntry() {
        let entry = EngineFeedEntry(position: EngineFeedPosition(date: 100, peerId: self.channel, id: 3), messageIds: [MessageId(peerId: self.channel, namespace: Namespaces.Message.Cloud, id: 3)], groupingKey: 9)
        let cached = CachedForYouFeed(items: [.interests, .post(entry)])
        XCTAssertEqual(CodableEntry(cached)?.get(CachedForYouFeed.self), cached)
    }
}
