import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// `PostboxViewKey.linkedChatsSummary` (and `Transaction.linkedChatsSummary`): one view for what a collapsed community's
/// row reads, where the chat list made three views again on every update of the list (a peer view per community, a top
/// chat message view and an unread counts view over the linked chats). Its value must be what those three views, made at
/// the same moment, show; it must change when a transaction changes what they followed, and only then; and it must follow
/// another process's writes, which they read when they were made again.
final class LinkedChatsSummaryViewTests: XCTestCase {
    // Set in setUp, cleared in tearDown (one test class instance per test).
    // swiftlint:disable:next implicitly_unwrapped_optional
    private var world: LinkedChatsSummaryFixture!

    override func setUp() {
        super.setUp()
        self.world = LinkedChatsSummaryFixture(name: "LinkedChatsSummaryViewTests")
    }

    override func tearDown() {
        self.world?.close()
        self.world = nil
        super.tearDown()
    }

    private var communityIds: [PeerId] {
        return [self.world.community(0), self.world.community(1), self.world.community(2)]
    }

    private func assertViewIsWhatTheOldViewsShow(_ message: String, file: StaticString = #file, line: UInt = #line) {
        guard let view = self.world.readView(communityIds: self.communityIds), let old = self.world.freshOldSummaries(communityIds: self.communityIds) else {
            XCTFail("no value", file: file, line: line)
            return
        }
        XCTAssertEqual(LinkedChatsSummaryFixture.summaries(view: view, communityIds: self.communityIds), old, message, file: file, line: line)
    }

    /// Random stores (messages with authors, drafts that move a chat's list timestamp past its top message, read states,
    /// a forum's topics, chats linked to two communities, a community that names itself, links that change): a view read
    /// now shows each community's newest linked message and unread sum as the three old views made now do.
    func testAViewMadeNowShowsWhatTheOldViewsShow() {
        for seed in [UInt64(1), 7, 42, 1234] {
            self.world.close()
            self.world = LinkedChatsSummaryFixture(name: "LinkedChatsSummaryViewTests")
            var random = LinkedChatsSummaryRandom(seed: seed)
            self.world.seed(communityCount: 3, linkedCount: 7, rootCount: 3, links: [0: [0, 1, 2], 1: [2, 3, 6], 2: []])
            var nextId: [PeerId: Int32] = [:]
            for step in 0 ..< 40 {
                guard let world = self.world else {
            XCTFail("no store")
            return
        }
                world.fixture.transaction { transaction in
                    let linked = world.linked(random.next(7))
                    switch random.next(7) {
                    case 0, 1:
                        let id = (nextId[linked] ?? 0) + 1
                        nextId[linked] = id
                        world.addMessage(transaction, peerId: linked, id: id, timestamp: Int32(clamping: 1000 + step * 10 + random.next(5)), author: random.next(3))
                    case 2:
                        world.setUnread(transaction, peerId: linked, count: Int32(clamping: random.next(5)))
                    case 3:
                        // A draft moves the chat's list timestamp, not its top message.
                        transaction.setPeerChatInterfaceState(linked, state: StoredPeerChatInterfaceState(overrideChatTimestamp: Int32(clamping: 5000 + random.next(100)), historyScrollMessageIndex: nil, associatedMessageIds: [], data: Data([UInt8(truncatingIfNeeded: step & 0xff)])))
                    case 4:
                        let community = random.next(3)
                        world.setLinks(transaction, community: community, links: (0 ..< 7).filter { _ in random.next(3) == 0 }, includingItself: random.next(4) == 0)
                    case 5:
                        world.setForumTopicUnread(transaction, forum: world.linked(6), threadId: Int64(clamping: 1 + random.next(2)), count: Int32(clamping: random.next(3)))
                    default:
                        world.rename(transaction, author: random.next(3), title: "author \(step)")
                    }
                }
                self.assertViewIsWhatTheOldViewsShow("seed \(seed), step \(step)")
            }
        }
    }

    /// A draft moves a linked chat's chat list index past its top message: the top message is still the newest stored
    /// one (the old view rendered each chat's message and took the highest message index), and a chat with only a draft
    /// has none.
    func testTheNewestStoredMessageWinsOverADraftsTimestamp() {
        self.world.seed(communityCount: 1, linkedCount: 3, rootCount: 1, links: [0: [0, 1, 2]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(0), id: 1, timestamp: 1000, text: "older")
            world.addMessage(transaction, peerId: world.linked(1), id: 1, timestamp: 2000, text: "newer")
            transaction.setPeerChatInterfaceState(world.linked(0), state: StoredPeerChatInterfaceState(overrideChatTimestamp: 9000, historyScrollMessageIndex: nil, associatedMessageIds: [], data: Data([1])))
            transaction.setPeerChatInterfaceState(world.linked(2), state: StoredPeerChatInterfaceState(overrideChatTimestamp: 9500, historyScrollMessageIndex: nil, associatedMessageIds: [], data: Data([1])))
        }
        let view = world.readView(communityIds: [world.community(0)])
        XCTAssertEqual(view?.entries[world.community(0)]?.topMessage?.text, "newer")
        XCTAssertEqual(view.map { LinkedChatsSummaryFixture.summaries(view: $0, communityIds: [world.community(0)]) }, world.freshOldSummaries(communityIds: [world.community(0)]))
    }

    /// Each kind of change the old views followed reaches the view, which then shows what views made now show.
    func testEveryChangeTheOldViewsFollowedReachesTheView() {
        self.world.seed(communityCount: 2, linkedCount: 4, rootCount: 1, links: [0: [0, 1], 1: [1, 3]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        let recorder = world.fixture.observe(.linkedChatsSummary(peerIds: self.communityIds), as: LinkedChatsSummaryView.self)
        recorder.waitForValues(count: 1)

        let changes: [(String, (Transaction) -> Void)] = [
            ("a message in a linked chat", { transaction in
                world.addMessage(transaction, peerId: world.linked(0), id: 1, timestamp: 1000, author: 0)
            }),
            ("a newer message in another linked chat", { transaction in
                world.addMessage(transaction, peerId: world.linked(1), id: 1, timestamp: 1100, author: 1)
            }),
            ("a linked chat's read state", { transaction in
                world.setUnread(transaction, peerId: world.linked(1), count: 3)
            }),
            ("a forum's topic", { transaction in
                world.setForumTopicUnread(transaction, forum: world.linked(3), threadId: 1, count: 2)
            }),
            ("the community's links", { transaction in
                world.setLinks(transaction, community: 0, links: [0, 2])
            }),
            ("the community itself", { transaction in
                transaction.updatePeersInternal([FixturePeer(id: world.community(0), title: "renamed")], update: { _, updated in updated })
            }),
            ("a linked chat's message removed", { transaction in
                transaction.deleteMessages([MessageId(peerId: world.linked(1), namespace: world.namespace, id: 1)], forEachMedia: nil)
            })
        ]
        for (index, (name, change)) in changes.enumerated() {
            world.fixture.transaction(change)
            let values = recorder.waitForValues(count: index + 2)
            XCTAssertEqual(values.count, index + 2, name)
            if let last = values.last {
                XCTAssertEqual(LinkedChatsSummaryFixture.summaries(view: last, communityIds: self.communityIds), world.freshOldSummaries(communityIds: self.communityIds), name)
                XCTAssertEqual(last.entries[world.community(0)]?.peer.map { ($0 as? FixturePeer)?.title }, index >= 5 ? "renamed" : "community 0", name)
            }
        }
    }

    /// The old views did not follow a rename of a message's author (the top chat message view re-reads a chat only on its
    /// history operations), and neither does this one: what the list shows between its updates stays the same.
    func testWhatTheOldViewsDidNotFollowDoesNotReachIt() {
        self.world.seed(communityCount: 1, linkedCount: 2, rootCount: 1, links: [0: [0, 1]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(0), id: 1, timestamp: 1000, author: 0)
        }
        let recorder = world.fixture.observe(.linkedChatsSummary(peerIds: [world.community(0)]), as: LinkedChatsSummaryView.self)
        let old = world.fixture.observe(world.oldSummaries(communityIds: [world.community(0)]))
        recorder.waitForValues(count: 1)
        old.waitForValues(count: 1)

        world.fixture.transaction { transaction in
            world.rename(transaction, author: 0, title: "Alicia")
        }
        world.settle()
        XCTAssertEqual(recorder.values.count, 1)
        XCTAssertEqual(old.values.count, 1)
        XCTAssertEqual((recorder.values.last?.entries[world.community(0)]?.topMessage?.author as? FixturePeer)?.title, "author 0")
        // A view made now reads the new name, as the old views made for the list's next update did.
        XCTAssertEqual((world.readView(communityIds: [world.community(0)])?.entries[world.community(0)]?.topMessage?.author as? FixturePeer)?.title, "Alicia")
    }

    /// Another process (the notification service, the share extension) writes a linked chat's message, its read state and
    /// the community's links: at the app's next transaction the view reads them all, where kept old views would not have
    /// (only views made again did).
    func testAnotherProcessesWritesReachTheViewAtTheAppsNextTransaction() {
        self.world.seed(communityCount: 1, linkedCount: 4, rootCount: 1, links: [0: [0, 1]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(2), id: 1, timestamp: 3000, text: "not linked yet")
        }
        let recorder = world.fixture.observe(.linkedChatsSummary(peerIds: [world.community(0)]), as: LinkedChatsSummaryView.self)
        recorder.waitForValues(count: 1)
        guard let other = world.fixture.openAnotherProcess() else {
            XCTFail("no value box")
            return
        }

        world.fixture.transaction(in: other) { transaction in
            world.addMessage(transaction, peerId: world.linked(0), id: 1, timestamp: 2000, text: "from the extension")
            world.setUnread(transaction, peerId: world.linked(0), count: 4)
        }
        world.fixture.transaction { _ in }
        var last = recorder.waitForValues(count: 2).last
        XCTAssertEqual(last?.entries[world.community(0)]?.topMessage?.text, "from the extension")
        XCTAssertEqual(last?.readStates[world.linked(0)]?.count, 4)

        world.fixture.transaction(in: other) { transaction in
            world.setLinks(transaction, community: 0, links: [0, 1, 2])
        }
        world.fixture.transaction { _ in }
        last = recorder.waitForValues(count: 3).last
        XCTAssertEqual(last?.entries[world.community(0)]?.linkedPeerIds, [world.linked(0), world.linked(1), world.linked(2)])
        XCTAssertEqual(last?.entries[world.community(0)]?.topMessage?.text, "not linked yet")

        // The chat linked by the other process is followed from now on.
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(2), id: 2, timestamp: 4000, text: "newest")
        }
        XCTAssertEqual(recorder.waitForValues(count: 4).last?.entries[world.community(0)]?.topMessage?.text, "newest")
    }

    /// The kept top chat message view named the linked chats among the chats open views hold
    /// (`Transaction.openViewReferences`: the stored feed post cleanup keeps those chats' posts); this view names them too,
    /// as its links change, and nothing once it is closed.
    func testTheLinkedChatsAreAmongTheChatsOpenViewsHold() {
        self.world.seed(communityCount: 2, linkedCount: 4, rootCount: 1, links: [0: [0, 1], 1: [1, 2]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        func openPeerIds() -> Set<PeerId>? {
            return world.fixture.transaction { transaction in
                return transaction.openViewReferences().peerIds
            }
        }
        let topMessageKey: PostboxViewKey = .topChatMessage(peerIds: [world.linked(0), world.linked(1), world.linked(2)])
        let old = world.postbox.combinedView(keys: [topMessageKey]).start()
        world.settle()
        let heldByTheOldView = openPeerIds()
        old.dispose()
        world.settle()
        XCTAssertEqual(openPeerIds(), [])

        let opened = DispatchSemaphore(value: 0)
        let view = world.postbox.combinedView(keys: [.linkedChatsSummary(peerIds: [world.community(0), world.community(1)])]).start(next: { _ in
            opened.signal()
        })
        XCTAssertEqual(opened.wait(timeout: .now() + 10.0), .success)
        XCTAssertEqual(openPeerIds(), heldByTheOldView)

        world.fixture.transaction { transaction in
            world.setLinks(transaction, community: 1, links: [3])
        }
        XCTAssertEqual(openPeerIds(), [world.linked(0), world.linked(1), world.linked(3)])

        view.dispose()
        world.settle()
        XCTAssertEqual(openPeerIds(), [])
    }
}

/// SplitMix64, for repeatable random sessions.
struct LinkedChatsSummaryRandom {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next(_ bound: Int) -> Int {
        self.state &+= 0x9E3779B97F4A7C15
        var z = self.state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        return Int(truncatingIfNeeded: z % UInt64(truncatingIfNeeded: max(1, bound)))
    }
}
