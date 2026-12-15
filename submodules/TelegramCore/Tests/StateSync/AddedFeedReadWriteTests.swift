import Foundation
import XCTest
import SwiftSignalKit
import Postbox
import TelegramApi
@testable import TelegramCore

#if TELEGRAM_NEWS_FEED_API
/// What a read of Added writes (Nanogram). Upstream stored the whole window again (up to 200 entries) at every read
/// commit, up to twice a second while the user read, only to move its mark; now a commit writes the small read state
/// and the window's read folds that mark in (`addedFeedSnapshotReadMark`).
final class AddedFeedReadWriteTests: StateSyncTestCase {
    private let channel = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(77))

    private func emptyPage() -> ScriptedAnswer {
        return .result(Api.feed.FeedMessages.feedMessages(.init(flags: 0, settings: .feedSettings(.init(flags: 0, filterIds: [], forYouTranslateToLang: nil, forYouDoNotTranslateLangs: nil)), maxPosition: nil, minPosition: nil, readMaxPosition: nil, messages: [], chats: [], users: [])))
    }

    func testAReadCommitStoresTheReadStateButNotTheWindowAgain() {
        self.fixture.seedAccount(state: self.state(pts: 100))
        let page = self.emptyPage()
        self.server.always("feed.getFeed", { _ in page })
        self.server.always("feed.readFeed", { _ in .hold })
        let services = AddedFeedServices(postbox: self.fixture.postbox, network: self.network, accountPeerId: StateSyncFixture.accountPeerId, addUpdates: { _ in })
        let windowEntryId = addedFeedCacheEntryId(filterId: 0)
        let readStateEntryId = feedReadStateEntryId(filterId: 0)
        let read = EngineFeedPosition(date: self.baseDate, peerId: self.channel, id: 5)

        let queue = Queue()
        var feed: AddedFeedContextImpl?
        queue.sync {
            // A short interval: the commit's writes are what this checks, not its 3 s timer (AddedFeedReadCoalescingTests).
            feed = AddedFeedContextImpl(queue: queue, services: services, filterId: 0, requestsHeld: false, readCommitInterval: 0.1)
        }
        // The first page (empty) is stored as the window.
        self.fixture.eventually {
            return self.fixture.transaction { $0.retrieveItemCacheEntry(id: windowEntryId) != nil } ?? false
        }
        let windowBefore = self.fixture.transaction { $0.retrieveItemCacheEntry(id: windowEntryId)?.data }

        queue.async {
            feed?.markRead(upTo: read)
        }
        // The commit applies the mark locally, then sends it.
        XCTAssertTrue(self.server.waitForRequest("feed.readFeed", count: 1), "the read was not sent: \(self.server.requestNames)")
        // Transactions run in order, so one queued now runs after anything the commit queued.
        let readState = self.fixture.transaction { $0.retrieveItemCacheEntry(id: readStateEntryId)?.get(FeedReadState.self) }
        XCTAssertEqual(readState??.maxPosition, read)
        let windowAfter = self.fixture.transaction { $0.retrieveItemCacheEntry(id: windowEntryId)?.data }
        XCTAssertNotNil(windowBefore ?? nil)
        XCTAssertEqual(windowAfter ?? nil, windowBefore ?? nil, "the read commit stored the window again")

        queue.sync {
            feed = nil
        }

        // A feed opened later starts at the read state's mark, as it did when the window carried it.
        let reopenQueue = Queue()
        var reopened: AddedFeedContextImpl?
        reopenQueue.sync {
            reopened = AddedFeedContextImpl(queue: reopenQueue, services: services, filterId: 0, requestsHeld: true)
        }
        guard let stateSignal = reopened?.stateSignal else {
            XCTFail("no feed")
            return
        }
        let states = self.fixture.observe(stateSignal)
        states.wait { $0.contains(where: { $0.didLoadSnapshot && $0.windowReadMarkPosition == read && $0.readMaxPosition == read }) }
        reopenQueue.sync {
            reopened = nil
        }
        // The feed's end does not cancel its read in flight (Nanogram): answer it, or it keeps the Postbox.
        XCTAssertTrue(self.server.release("feed.readFeed", with: .result(Api.Updates.updatesTooLong)))
    }
}
#endif
