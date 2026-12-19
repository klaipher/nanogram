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

    private func services() -> AddedFeedServices {
        return AddedFeedServices(postbox: self.fixture.postbox, network: self.network, accountPeerId: StateSyncFixture.accountPeerId, addUpdates: { _ in })
    }

    /// A released feed whose first page (empty) is in, gathering reads for `interval` (nil: the app's own,
    /// `addedFeedReadCommitInterval`). `serverReadMark`: the read mark every page of the server carries
    /// (`read_max_position`), nil for none.
    private func makeFeed(queue: Queue, interval: Double?, serverReadMark: EngineFeedPosition? = nil) -> AddedFeedContextImpl? {
        self.fixture.seedAccount(state: self.state(pts: 100))
        let page: ScriptedAnswer = .result(Api.feed.FeedMessages.feedMessages(.init(flags: serverReadMark == nil ? 0 : (1 << 2), settings: .feedSettings(.init(flags: 0, filterIds: [], forYouTranslateToLang: nil, forYouDoNotTranslateLangs: nil)), maxPosition: nil, minPosition: nil, readMaxPosition: serverReadMark?.apiPosition, messages: [], chats: [], users: [])))
        self.server.always("feed.getFeed", { _ in page })
        self.server.always(self.readFeed, { _ in .result(Api.Updates.updatesTooLong) })
        let services = self.services()
        var feed: AddedFeedContextImpl?
        queue.sync {
            if let interval {
                feed = AddedFeedContextImpl(queue: queue, services: services, filterId: 0, requestsHeld: false, readCommitInterval: interval)
            } else {
                feed = AddedFeedContextImpl(queue: queue, services: services, filterId: 0, requestsHeld: false)
            }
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

    // The 3 s rule itself (owner decision 2026-12-02), not only its constant: a feed made as the app makes it holds its
    // reads past the old 0.5 s (nothing for 2 s), then sends them as one read with the highest mark. The only test that
    // waits on the real interval; the others pass their own.
    func testTheAppsFeedHoldsItsReadsForThreeSeconds() {
        let queue = Queue()
        var feed = self.makeFeed(queue: queue, interval: nil)
        queue.async {
            feed?.markRead(upTo: self.position(1))
            feed?.markRead(upTo: self.position(2))
        }
        XCTAssertFalse(self.server.waitForRequest(self.readFeed, count: 1, timeout: 2.0), "the reads went out before 3 s: \(self.server.requestNames)")
        XCTAssertTrue(self.server.waitForRequest(self.readFeed, count: 1, timeout: 5.0), "the reads were not sent: \(self.server.requestNames)")
        XCTAssertEqual(self.sentReads, [self.readPayload(self.position(2))])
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

    // Leaving Added flushes the mark, so a feed that ends right after (an account switch with the tab bar's switcher over
    // News) usually has nothing pending: the flushed commit is its own, and the feed's end does not cancel it before its
    // `feed.readFeed` goes out.
    func testAFlushedMarkStillGoesOutWhenTheFeedEndsAtOnce() {
        let queue = Queue()
        var feed = self.makeFeed(queue: queue, interval: 60.0)
        queue.sync {
            feed?.markRead(upTo: self.position(4))
            feed?.flushRead()
            feed = nil
        }
        XCTAssertTrue(self.server.waitForRequest(self.readFeed, count: 1), "the flushed mark was cancelled with the feed: \(self.server.requestNames)")
        XCTAssertEqual(self.sentReads, [self.readPayload(self.position(4))])
        XCTAssertEqual(self.storedReadMark(), self.position(4))
    }

    // A read still waiting for the connection when the feed ends is not taken back: the server gets it once connected,
    // and the channels' read states its answer carries still land.
    func testAReadInFlightIsNotCancelledByTheFeedsEnd() {
        let queue = Queue()
        var feed = self.makeFeed(queue: queue, interval: 60.0)
        self.server.always(self.readFeed, { _ in .hold })
        queue.async {
            feed?.markRead(upTo: self.position(6))
            feed?.flushRead()
        }
        XCTAssertTrue(self.server.waitForRequest(self.readFeed, count: 1), "the read was not sent: \(self.server.requestNames)")
        let held = self.server.requests.filter { $0.name == self.readFeed }.map(\.index)
        queue.sync {
            feed = nil
        }
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(self.server.cancelled.filter { held.contains($0) }, [], "the feed's end cancelled its read in flight")
        XCTAssertTrue(self.server.release(self.readFeed, with: .result(Api.Updates.updatesTooLong)), "the read in flight is gone")
    }

    // The window a page's answer stores carries the mark still waiting for its commit. A kill or a crash before the commit
    // (simulated by a feed that is not released, so it does not commit) leaves that mark on the device but not on the
    // server, and re-reading those posts sends nothing, since the local mark never moves back. The next first page sends
    // it, as the server's own mark is behind it.
    func testAMarkTheServerNeverGotGoesOutWithTheNextFirstPage() {
        let queue = Queue()
        var crashed = self.makeFeed(queue: queue, interval: 60.0, serverReadMark: self.position(2))
        queue.async {
            crashed?.markRead(upTo: self.position(5))
            // A page's answer stores the window (here the jump's; a load of newer or older posts does the same).
            crashed?.jumpToNewest(completion: { _ in })
        }
        let windowEntryId = addedFeedCacheEntryId(filterId: 0)
        self.fixture.eventually {
            let stored = self.fixture.transaction { $0.retrieveItemCacheEntry(id: windowEntryId)?.get(CachedAddedFeed.self)?.readMaxPosition }
            return (stored ?? nil) == self.position(5)
        }
        XCTAssertFalse(self.server.waitForRequest(self.readFeed, count: 1, timeout: 0.3), "the read went out before its interval: \(self.server.requestNames)")

        // The next launch: the stored window opens at the local mark, the server's first page at its older one.
        let services = self.services()
        let relaunchQueue = Queue()
        var relaunched: AddedFeedContextImpl?
        relaunchQueue.sync {
            relaunched = AddedFeedContextImpl(queue: relaunchQueue, services: services, filterId: 0, requestsHeld: false, readCommitInterval: 60.0)
        }
        XCTAssertTrue(self.server.waitForRequest(self.readFeed, count: 1), "the mark the server never got was not sent: \(self.server.requestNames)")
        XCTAssertEqual(self.sentReads.first, self.readPayload(self.position(5)))
        XCTAssertEqual(self.storedReadMark(), self.position(5))
        relaunchQueue.sync {
            withExtendedLifetime(relaunched) {}
            relaunched = nil
        }
        queue.sync {
            crashed = nil
        }
    }

    // A first page that carries the local mark sends nothing: the server has it.
    func testAFirstPageWithTheLocalMarkSendsNothing() {
        let queue = Queue()
        var feed = self.makeFeed(queue: queue, interval: 60.0, serverReadMark: self.position(3))
        guard let stateSignal = feed?.stateSignal else {
            XCTFail("no feed")
            return
        }
        let states = self.fixture.observe(stateSignal)
        states.wait { $0.contains(where: { $0.readMaxPosition == self.position(3) && !$0.isLoadingInitial }) }
        XCTAssertFalse(self.server.waitForRequest(self.readFeed, count: 1, timeout: 0.5), "a mark the server has was sent again: \(self.server.requestNames)")
        queue.sync {
            feed = nil
        }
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
