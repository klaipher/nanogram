import Foundation
import XCTest
import SwiftSignalKit
import Postbox
import TelegramApi
@testable import TelegramCore

#if TELEGRAM_NEWS_FEED_API
/// Added's read mark while the user reads (Nanogram, owner decision 2026-12-02): the reads of
/// `addedFeedReadCommitInterval` (3 s) go out as one `feed.readFeed` with the highest mark read, a flush (the reading
/// stopped) sends what is pending at once, and nothing pending is lost with the feed or sent back past a later mark.
final class AddedFeedReadCoalescingTests: StateSyncTestCase {
    private let channel = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(77))
    private let readFeed = "feed.readFeed"

    private func position(_ id: Int32) -> EngineFeedPosition {
        return EngineFeedPosition(date: self.baseDate, peerId: self.channel, id: id)
    }

    private func readPayload(_ position: EngineFeedPosition) -> Data {
        return Api.functions.feed.readFeed(filterId: 0, maxPosition: position.apiPosition).1.makeData()
    }

    private var sentReads: [Data] {
        return self.server.requests.filter { $0.name == self.readFeed }.map(\.payload)
    }

    private func storedReadMark() -> EngineFeedPosition? {
        let entryId = feedReadStateEntryId(filterId: 0)
        return self.fixture.transaction { $0.retrieveItemCacheEntry(id: entryId)?.get(FeedReadState.self)?.maxPosition } ?? nil
    }

    /// A released feed whose first page (empty) is in, gathering reads for `interval`.
    private func makeFeed(queue: Queue, interval: Double) -> AddedFeedContextImpl? {
        self.fixture.seedAccount(state: self.state(pts: 100))
        let page: ScriptedAnswer = .result(Api.feed.FeedMessages.feedMessages(.init(flags: 0, maxPosition: nil, minPosition: nil, readMaxPosition: nil, messages: [], chats: [], users: [])))
        self.server.always("feed.getFeed", { _ in page })
        self.server.always(self.readFeed, { _ in .result(Api.Updates.updatesTooLong) })
        let services = AddedFeedServices(postbox: self.fixture.postbox, network: self.network, accountPeerId: StateSyncFixture.accountPeerId, addUpdates: { _ in })
        var feed: AddedFeedContextImpl?
        queue.sync {
            feed = AddedFeedContextImpl(queue: queue, services: services, filterId: 0, requestsHeld: false, readCommitInterval: interval)
        }
        let windowEntryId = addedFeedCacheEntryId(filterId: 0)
        self.fixture.eventually {
            return self.fixture.transaction { $0.retrieveItemCacheEntry(id: windowEntryId) != nil } ?? false
        }
        return feed
    }

    // Reading a run of posts sends one read, with the newest post read (a mark that is not newer is not taken), once the
    // interval is over; nothing more goes out while nothing more is read.
    func testReadsWithinTheIntervalGoOutAsOneReadWithTheHighestMark() {
        let queue = Queue()
        var feed = self.makeFeed(queue: queue, interval: 0.5)
        queue.async {
            feed?.markRead(upTo: self.position(1))
            feed?.markRead(upTo: self.position(3))
            feed?.markRead(upTo: self.position(2))
        }
        XCTAssertTrue(self.server.waitForRequest(self.readFeed, count: 1), "the reads were not sent: \(self.server.requestNames)")
        XCTAssertFalse(self.server.waitForRequest(self.readFeed, count: 2, timeout: 1.5), "the reads went out more than once: \(self.server.requestNames)")
        XCTAssertEqual(self.sentReads, [self.readPayload(self.position(3))])
        XCTAssertEqual(self.storedReadMark(), self.position(3))
        queue.sync {
            feed = nil
        }
    }

    // Leaving the feed (another page, News left or covered, the app in the background) sends the pending mark at once,
    // not when the interval ends; a flush with nothing read sends nothing.
    func testAFlushSendsThePendingMarkAtOnce() {
        let queue = Queue()
        var feed = self.makeFeed(queue: queue, interval: 60.0)
        queue.async {
            feed?.flushRead()
        }
        XCTAssertFalse(self.server.waitForRequest(self.readFeed, count: 1, timeout: 1.0), "a flush with nothing read sent a read: \(self.server.requestNames)")
        queue.async {
            feed?.markRead(upTo: self.position(5))
            feed?.flushRead()
        }
        XCTAssertTrue(self.server.waitForRequest(self.readFeed, count: 1), "the flush sent nothing: \(self.server.requestNames)")
        XCTAssertEqual(self.sentReads, [self.readPayload(self.position(5))])
        XCTAssertEqual(self.storedReadMark(), self.position(5))
        // Nothing is pending any more: neither the timer nor another flush sends it again.
        queue.async {
            feed?.flushRead()
        }
        XCTAssertFalse(self.server.waitForRequest(self.readFeed, count: 2, timeout: 1.0), "the mark went out twice: \(self.server.requestNames)")
        queue.sync {
            feed = nil
        }
    }

    // A mark still waiting for its commit when the feed goes (an account switch, a logout) is stored and sent, not lost.
    func testAMarkPendingWhenTheFeedEndsIsStillSent() {
        let queue = Queue()
        var feed = self.makeFeed(queue: queue, interval: 60.0)
        queue.sync {
            feed?.markRead(upTo: self.position(7))
        }
        XCTAssertFalse(self.server.waitForRequest(self.readFeed, count: 1, timeout: 0.5), "the read went out before its interval: \(self.server.requestNames)")
        queue.sync {
            feed = nil
        }
        XCTAssertTrue(self.server.waitForRequest(self.readFeed, count: 1), "the pending mark was lost with the feed: \(self.server.requestNames)")
        XCTAssertEqual(self.sentReads, [self.readPayload(self.position(7))])
        XCTAssertEqual(self.storedReadMark(), self.position(7))
    }

    // Another session moved the mark past the pending one meanwhile (`updateReadFeed` writes the read state): the commit
    // sends nothing, so the server is never handed an older mark, and the stored mark stays where it is.
    func testAMarkMovedPastFromElsewhereIsNotSentBack() {
        let queue = Queue()
        var feed = self.makeFeed(queue: queue, interval: 60.0)
        guard let stateSignal = feed?.stateSignal else {
            XCTFail("no feed")
            return
        }
        let states = self.fixture.observe(stateSignal)
        queue.async {
            feed?.markRead(upTo: self.position(5))
        }
        states.wait { $0.contains(where: { $0.readMaxPosition == self.position(5) }) }
        let later = self.position(9)
        let _ = self.fixture.transaction { transaction -> Void in
            applyFeedReadState(transaction: transaction, filterId: 0, maxPosition: later)
        }
        states.wait { $0.contains(where: { $0.readMaxPosition == later }) }
        queue.async {
            feed?.flushRead()
        }
        XCTAssertFalse(self.server.waitForRequest(self.readFeed, count: 1, timeout: 1.0), "an older mark was sent back: \(self.server.requestNames)")
        XCTAssertEqual(self.storedReadMark(), later)
        queue.sync {
            feed = nil
        }
        XCTAssertFalse(self.server.waitForRequest(self.readFeed, count: 1, timeout: 0.5), "the feed's end sent an older mark: \(self.server.requestNames)")
    }
}
#endif
