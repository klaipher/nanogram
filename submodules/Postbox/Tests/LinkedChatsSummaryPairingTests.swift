import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// `Postbox.linkedChatsSummaries(pairedWith:peerIds:value:)` against the composition the chat list had: `mapToSignal` of
/// every list update to new summary views (`LinkedChatsSummaryFixture.oldPipeline`, ChatListNodeLocation before P6).
/// After every scripted change, once the Postbox queue has run what it queued, both show the same rows with the same
/// summaries, and the new one sends no output pairing a list with a summary from before the list's own transaction.
///
/// The cases are the ones that made the first P6 (e9583fade, reverted in 95f7cece6) wrong: a transaction that changes the
/// list and a summary, one that changes the list and a community's links, another process's writes, and a rename the kept
/// top message view would not have followed.
final class LinkedChatsSummaryPairingTests: XCTestCase {
    // Set in setUp, cleared in tearDown (one test class instance per test).
    // swiftlint:disable:next implicitly_unwrapped_optional
    private var world: LinkedChatsSummaryFixture!

    override func setUp() {
        super.setUp()
        self.world = LinkedChatsSummaryFixture(name: "LinkedChatsSummaryPairingTests")
    }

    override func tearDown() {
        self.world?.close()
        self.world = nil
        super.tearDown()
    }

    private struct Session {
        let old: PostboxFixture.Recorder<LinkedChatsSummaryFixture.Output>
        let new: PostboxFixture.Recorder<LinkedChatsSummaryFixture.Output>
        let oldCounters: LinkedChatsSummaryFixture.Counters
        let newCounters: LinkedChatsSummaryFixture.Counters
    }

    private func start(communities: Set<PeerId>) -> Session {
        let oldCounters = LinkedChatsSummaryFixture.Counters()
        let newCounters = LinkedChatsSummaryFixture.Counters()
        let old = self.world.fixture.observe(self.world.oldPipeline(self.world.listUpdates(communities: communities), counters: oldCounters))
        let new = self.world.fixture.observe(self.world.newPipeline(self.world.listUpdates(communities: communities), counters: newCounters))
        self.world.settle()
        return Session(old: old, new: new, oldCounters: oldCounters, newCounters: newCounters)
    }

    /// What a list and summary views made now show.
    private func expected(communities: Set<PeerId>) -> LinkedChatsSummaryFixture.Output? {
        let list = self.world.fixture.observe(self.world.listUpdates(communities: communities) |> take(1))
        guard let update = list.waitForValues(count: 1).first else {
            return nil
        }
        if update.communityIds.isEmpty {
            return LinkedChatsSummaryFixture.Output(rows: update.rows, summaries: nil, isFirst: true)
        }
        return LinkedChatsSummaryFixture.Output(rows: update.rows, summaries: self.world.freshOldSummaries(communityIds: update.communityIds), isFirst: true)
    }

    private func assertSame(_ session: Session, communities: Set<PeerId>, _ message: String, file: StaticString = #file, line: UInt = #line) {
        let expected = self.expected(communities: communities)
        XCTAssertEqual(session.new.values.last?.rows, expected?.rows, "new rows: " + message, file: file, line: line)
        XCTAssertEqual(session.new.values.last?.summaries, expected?.summaries, "new summaries: " + message, file: file, line: line)
        XCTAssertEqual(session.old.values.last?.rows, session.new.values.last?.rows, "old and new rows: " + message, file: file, line: line)
        XCTAssertEqual(session.old.values.last?.summaries, session.new.values.last?.summaries, "old and new summaries: " + message, file: file, line: line)
    }

    /// Every output of the new composition since `count` pairs its list with the summary of that list's moment: the first
    /// output for a list update is never followed by a correction with the same rows from the same change.
    private func newOutputs(_ session: Session, since count: Int) -> [LinkedChatsSummaryFixture.Output] {
        return Array(session.new.values.dropFirst(count))
    }

    private var communities: Set<PeerId> {
        return [self.world.community(0), self.world.community(1)]
    }

    // MARK: - One transaction, the list and a summary

    /// A getDifference batch: a message in a root chat (the list changes) and one in a linked chat (the summary changes).
    /// The first P6 sent the new list with the old summary, then a correction; both compositions send one output.
    func testAListAndASummaryChangedInOneTransactionGoOutTogether() {
        self.world.seed(communityCount: 1, linkedCount: 2, rootCount: 2, links: [0: [0, 1]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(0), id: 1, timestamp: 1000, text: "L1")
        }
        let session = self.start(communities: self.communities)
        self.assertSame(session, communities: self.communities, "start")
        let oldCount = session.old.values.count
        let newCount = session.new.values.count

        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.root(0), id: 2, timestamp: 2000)
            world.addMessage(transaction, peerId: world.linked(0), id: 2, timestamp: 2001, text: "L2")
        }
        world.settle()
        self.assertSame(session, communities: self.communities, "after the batch")
        let outputs = self.newOutputs(session, since: newCount)
        XCTAssertEqual(outputs.count, 1, "one output: \(outputs)")
        XCTAssertEqual(outputs.first?.isFirst, true)
        XCTAssertEqual(outputs.first?.summaries?[world.community(0)]?.topText, "L2")
        XCTAssertEqual(session.old.values.count - oldCount, 1)
    }

    /// The list changes in the transaction that changes a community's links (the second half of CL-64): the new links'
    /// newest message goes out with the new list.
    func testLinksChangedWithTheListInOneTransaction() {
        self.world.seed(communityCount: 1, linkedCount: 4, rootCount: 2, links: [0: [0, 1]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(0), id: 1, timestamp: 1000, text: "L0")
            world.addMessage(transaction, peerId: world.linked(2), id: 1, timestamp: 3000, text: "L2")
            world.setUnread(transaction, peerId: world.linked(2), count: 5)
        }
        let session = self.start(communities: self.communities)
        let newCount = session.new.values.count

        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.root(1), id: 2, timestamp: 2000)
            world.setLinks(transaction, community: 0, links: [0, 1, 2])
        }
        world.settle()
        self.assertSame(session, communities: self.communities, "after the links changed")
        let outputs = self.newOutputs(session, since: newCount)
        XCTAssertEqual(outputs.count, 1, "\(outputs)")
        XCTAssertEqual(outputs.first?.summaries?[world.community(0)]?.topText, "L2")
        XCTAssertEqual(outputs.first?.summaries?[world.community(0)]?.unreadCount, 5)
    }

    /// The list changes in the transaction that renames the author of a community's newest message. Kept, the top chat
    /// message view would still hold the message with the old name (it re-reads a chat only on that chat's history
    /// operations); the views made for the update read the new name, and so does the new composition.
    func testARenameWithTheListShowsTheNewName() {
        self.world.seed(communityCount: 1, linkedCount: 2, rootCount: 2, links: [0: [0, 1]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(0), id: 1, timestamp: 1000, author: 0, text: "hi")
        }
        let session = self.start(communities: self.communities)
        XCTAssertEqual(session.new.values.last?.summaries?[world.community(0)]?.topAuthor, "author 0")

        world.fixture.transaction { transaction in
            world.rename(transaction, author: 0, title: "Alicia")
            world.addMessage(transaction, peerId: world.root(0), id: 2, timestamp: 2000)
        }
        world.settle()
        self.assertSame(session, communities: self.communities, "after the rename")
        XCTAssertEqual(session.new.values.last?.summaries?[world.community(0)]?.topAuthor, "Alicia")
    }

    /// A rename alone changes neither the list nor what the old views followed: neither composition sends anything, as
    /// before, and the next update of the list shows the new name in both.
    func testARenameAloneWaitsForTheListAsBefore() {
        self.world.seed(communityCount: 1, linkedCount: 2, rootCount: 2, links: [0: [0, 1]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(0), id: 1, timestamp: 1000, author: 0, text: "hi")
        }
        let session = self.start(communities: self.communities)
        let oldCount = session.old.values.count
        let newCount = session.new.values.count

        world.fixture.transaction { transaction in
            world.rename(transaction, author: 0, title: "Alicia")
        }
        world.settle()
        XCTAssertEqual(session.old.values.count, oldCount)
        XCTAssertEqual(session.new.values.count, newCount)

        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.root(0), id: 2, timestamp: 2000)
        }
        world.settle()
        self.assertSame(session, communities: self.communities, "after the next list update")
        XCTAssertEqual(session.new.values.last?.summaries?[world.community(0)]?.topAuthor, "Alicia")
    }

    // MARK: - Changes of the summary alone

    /// A read or a message in a linked chat changes no row of the list: both compositions send the new summary with the
    /// same list, as a later output.
    func testChangesOfALinkedChatAloneUpdateTheRowAsBefore() {
        self.world.seed(communityCount: 1, linkedCount: 3, rootCount: 2, links: [0: [0, 1, 2]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(2), id: 1, timestamp: 900, text: "topic", threadId: 1)
        }
        let session = self.start(communities: self.communities)

        let changes: [(String, (Transaction) -> Void)] = [
            ("a message", { world.addMessage($0, peerId: world.linked(1), id: 1, timestamp: 1500, text: "m") }),
            ("a read state", { world.setUnread($0, peerId: world.linked(1), count: 2) }),
            ("a forum topic", { world.setForumTopicUnread($0, forum: world.linked(2), threadId: 1, count: 1) }),
            ("the links", { world.setLinks($0, community: 0, links: [0, 2]) })
        ]
        for (name, change) in changes {
            let newCount = session.new.values.count
            world.fixture.transaction(change)
            world.settle()
            self.assertSame(session, communities: self.communities, name)
            let outputs = self.newOutputs(session, since: newCount)
            XCTAssertEqual(outputs.count, 1, "\(name): \(outputs)")
            XCTAssertEqual(outputs.first?.isFirst, false, name)
        }
    }

    /// The kept view reads everything again on a change that leaves the summaries as they are (a linked chat's own peer
    /// record changes, an older message comes into a linked chat) and sends that value: equal to the one shown, it adds no
    /// output, as the old composition's `distinctUntilChanged` sent none (an extra one would be a `.Generic` update of
    /// the whole list for nothing).
    func testTheKeptViewsUnchangedValueAddsNoOutput() {
        self.world.seed(communityCount: 1, linkedCount: 2, rootCount: 2, links: [0: [0, 1]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(0), id: 5, timestamp: 1000, author: 0, text: "hi")
            world.setUnread(transaction, peerId: world.linked(1), count: 2)
        }
        let session = self.start(communities: self.communities)
        XCTAssertEqual(session.new.values.last?.summaries?[world.community(0)]?.topText, "hi")

        let changes: [(String, (Transaction) -> Void)] = [
            ("a linked chat's own peer record (its newest message has another author)", { world.renameLinked($0, 0, title: "linked 0, renamed") }),
            ("an older message in a linked chat", { world.addMessage($0, peerId: world.linked(0), id: 2, timestamp: 900, text: "older") })
        ]
        for (name, change) in changes {
            let oldCount = session.old.values.count
            let newCount = session.new.values.count
            let liveValues = session.newCounters.value("liveValue")
            world.fixture.transaction(change)
            world.settle()
            // The kept view did send a value: what kept it out is that it equals the one shown.
            XCTAssertGreaterThan(session.newCounters.value("liveValue"), liveValues, "\(name): the kept view sent nothing, the case tests nothing")
            XCTAssertEqual(session.new.values.count, newCount, "\(name): \(self.newOutputs(session, since: newCount))")
            XCTAssertEqual(session.old.values.count, oldCount, name)
            self.assertSame(session, communities: self.communities, name)
        }
    }

    // MARK: - Another process

    /// The notification service writes a message in a linked chat; the share extension sends to a root chat. At the app's
    /// next transaction its chat list view is refreshed (it always sends then) and both compositions read what was written.
    func testAnotherProcessesWritesAreShownAtTheAppsNextTransaction() {
        self.world.seed(communityCount: 1, linkedCount: 4, rootCount: 2, links: [0: [0, 1]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(2), id: 1, timestamp: 3000, text: "not linked yet")
        }
        let session = self.start(communities: self.communities)
        guard let other = world.fixture.openAnotherProcess() else {
            XCTFail("no value box")
            return
        }

        let newCount = session.new.values.count
        world.fixture.transaction(in: other) { transaction in
            world.addMessage(transaction, peerId: world.linked(0), id: 1, timestamp: 2000, text: "from the extension")
            world.setUnread(transaction, peerId: world.linked(0), count: 1)
        }
        world.fixture.transaction { _ in }
        world.settle()
        self.assertSame(session, communities: self.communities, "a linked chat written by another process")
        XCTAssertEqual(session.new.values.last?.summaries?[world.community(0)]?.topText, "from the extension")
        // The refreshed list goes out once, with what was written (the summary view's own refresh adds nothing).
        let outputs = self.newOutputs(session, since: newCount)
        XCTAssertEqual(outputs.count, 1, "\(outputs)")
        XCTAssertEqual(outputs.first?.isFirst, true)

        world.fixture.transaction(in: other) { transaction in
            world.addMessage(transaction, peerId: world.root(0), id: 2, timestamp: 2500)
            world.setLinks(transaction, community: 0, links: [0, 1, 2])
        }
        world.fixture.transaction { _ in }
        world.settle()
        self.assertSame(session, communities: self.communities, "links written by another process")
        XCTAssertEqual(session.new.values.last?.summaries?[world.community(0)]?.topText, "not linked yet")

        // The chat the other process linked is followed here from now on, as the views made for the refreshed list did.
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(2), id: 2, timestamp: 4000, text: "newest")
        }
        world.settle()
        self.assertSame(session, communities: self.communities, "a message in the chat another process linked")
        XCTAssertEqual(session.new.values.last?.summaries?[world.community(0)]?.topText, "newest")
    }

    // MARK: - The communities shown

    /// Communities come into the list and leave it; with none left the list goes out at once without summaries.
    func testCommunitiesComingAndGoing() {
        self.world.seed(communityCount: 2, linkedCount: 3, rootCount: 2, links: [0: [0], 1: [1, 2]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(1), id: 1, timestamp: 1000, text: "B's")
            transaction.updatePeerChatListInclusion(world.community(1), inclusion: .notIncluded)
        }
        let session = self.start(communities: self.communities)
        self.assertSame(session, communities: self.communities, "one community")

        world.fixture.transaction { transaction in
            transaction.updatePeerChatListInclusion(world.community(1), inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: 700))
        }
        world.settle()
        self.assertSame(session, communities: self.communities, "two communities")
        XCTAssertEqual(session.new.values.last?.summaries?[world.community(1)]?.topText, "B's")

        world.fixture.transaction { transaction in
            transaction.updatePeerChatListInclusion(world.community(0), inclusion: .notIncluded)
            transaction.updatePeerChatListInclusion(world.community(1), inclusion: .notIncluded)
        }
        world.settle()
        self.assertSame(session, communities: self.communities, "none")
        XCTAssertNil(session.new.values.last?.summaries)
        XCTAssertEqual(session.new.values.last?.isFirst, true)
    }

    /// Two transactions queued back to back, nothing run in between: the first changes the list (A is still the only
    /// community shown), the second brings B in. The first update's read (for A alone) is queued behind the second
    /// transaction, so it comes after the update showing A and B: it is dropped, and that update's first output carries
    /// both summaries. Through a Postbox the replaced read's subscription is disposed before it runs; the generation
    /// check for a read that arrives anyway is `LinkedChatsSummaryPairingStateTests`'.
    ///
    /// The Postbox queue is held while both transactions are queued. `Postbox.transaction` reaches the queue in two
    /// hops (`impl.with`, then `justDispatch`). Without the hold, the queue can run the first transaction's second hop,
    /// and then the transaction, before the second one is queued; the first update's read then runs ahead of the second
    /// transaction, and the order this test is about does not happen.
    func testTwoUpdatesQueuedBackToBackTheSecondBringingACommunity() {
        self.world.seed(communityCount: 2, linkedCount: 3, rootCount: 2, links: [0: [0], 1: [1, 2]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(0), id: 1, timestamp: 1000, text: "A's")
            world.addMessage(transaction, peerId: world.linked(2), id: 1, timestamp: 1100, text: "B's")
            world.setUnread(transaction, peerId: world.linked(1), count: 3)
            transaction.updatePeerChatListInclusion(world.community(1), inclusion: .notIncluded)
        }
        let session = self.start(communities: self.communities)
        XCTAssertEqual(session.new.values.last?.rows.contains(world.community(1)), false)
        let newCount = session.new.values.count

        let postbox = world.postbox
        let done = DispatchSemaphore(value: 0)
        // Holds the Postbox queue until both transactions are queued behind it (see above).
        let gate = DispatchSemaphore(value: 0)
        world.fixture.queue.justDispatch {
            gate.wait()
        }
        let first = postbox.transaction { transaction in
            world.addMessage(transaction, peerId: world.root(0), id: 2, timestamp: 2000)
        }.start(completed: {
            done.signal()
        })
        let second = postbox.transaction { transaction in
            transaction.updatePeerChatListInclusion(world.community(1), inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: 700))
        }.start(completed: {
            done.signal()
        })
        gate.signal()
        for _ in 0 ..< 2 {
            let _ = done.wait(timeout: .now() + 10.0)
        }
        world.settle()
        first.dispose()
        second.dispose()

        self.assertSame(session, communities: self.communities, "after both")
        let outputs = self.newOutputs(session, since: newCount)
        let withB = outputs.first(where: { $0.rows.contains(world.community(1)) })
        XCTAssertEqual(withB?.isFirst, true, "\(outputs)")
        XCTAssertEqual(withB?.summaries?[world.community(0)]?.topText, "A's", "\(outputs)")
        XCTAssertEqual(withB?.summaries?[world.community(1)]?.topText, "B's", "\(outputs)")
        XCTAssertEqual(withB?.summaries?[world.community(1)]?.unreadCount, 3, "\(outputs)")
        // The first update's read was replaced before it ran: one output, for the update showing both.
        XCTAssertEqual(outputs.count, 1, "\(outputs)")
    }

    /// Updates sent in a burst: a read for an update a newer one replaced is dropped, and what is shown at the end is the
    /// last list with its summary.
    func testABurstEndsWithTheLastListAndItsSummary() {
        self.world.seed(communityCount: 1, linkedCount: 2, rootCount: 3, links: [0: [0, 1]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        let session = self.start(communities: self.communities)
        let postbox = world.postbox
        var disposables: [Disposable] = []
        let done = DispatchSemaphore(value: 0)
        for i in 0 ..< 10 {
            disposables.append(postbox.transaction { transaction in
                world.addMessage(transaction, peerId: world.root(i % 3), id: Int32(clamping: 10 + i), timestamp: Int32(clamping: 3000 + i))
                world.addMessage(transaction, peerId: world.linked(i % 2), id: Int32(clamping: 10 + i), timestamp: Int32(clamping: 3000 + i), text: "burst \(i)")
            }.start(completed: {
                done.signal()
            }))
        }
        for _ in 0 ..< 10 {
            let _ = done.wait(timeout: .now() + 10.0)
        }
        world.settle()
        self.assertSame(session, communities: self.communities, "after the burst")
        XCTAssertEqual(session.new.values.last?.summaries?[world.community(0)]?.topText, "burst 9")
        for disposable in disposables {
            disposable.dispose()
        }
    }

    // MARK: - Cost

    /// The old composition made a peer view, a top chat message view and an unread counts view for every update of the
    /// list; the new one keeps one view while the list shows the same communities and reads once per update.
    func testNoViewIsMadeForAnUpdateThatShowsTheSameCommunities() {
        self.world.seed(communityCount: 1, linkedCount: 2, rootCount: 2, links: [0: [0, 1]])
        guard let world = self.world else {
            XCTFail("no store")
            return
        }
        world.fixture.transaction { transaction in
            world.addMessage(transaction, peerId: world.linked(0), id: 1, timestamp: 1000)
        }
        let session = self.start(communities: self.communities)
        XCTAssertEqual(session.newCounters.value("live"), 1)
        XCTAssertEqual(session.newCounters.value("read"), 1)
        let oldPeerViews = session.oldCounters.value("peer")

        for i in 0 ..< 5 {
            world.fixture.transaction { transaction in
                world.addMessage(transaction, peerId: world.root(i % 2), id: Int32(clamping: 10 + i), timestamp: Int32(clamping: 2000 + i))
            }
            world.settle()
        }
        self.assertSame(session, communities: self.communities, "after five updates")
        XCTAssertEqual(session.oldCounters.value("peer") - oldPeerViews, 5)
        XCTAssertEqual(session.oldCounters.value("topMessage"), session.oldCounters.value("peer"))
        XCTAssertEqual(session.oldCounters.value("unreadCounts"), session.oldCounters.value("peer"))
        XCTAssertEqual(session.newCounters.value("live"), 1, "no view is made again")
        XCTAssertEqual(session.newCounters.value("read"), 6, "one read per update")
    }

    // MARK: - Random sessions

    /// Random sessions of the changes above, in-process and from another process: after each one both compositions show
    /// the list and the summaries views made now show.
    func testRandomSessionsShowWhatViewsMadeNowShow() {
        for seed in [UInt64(3), 11, 29] {
            self.world.close()
            self.world = LinkedChatsSummaryFixture(name: "LinkedChatsSummaryPairingTests")
            guard let world = self.world else {
            XCTFail("no store")
            return
        }
            var random = LinkedChatsSummaryRandom(seed: seed)
            world.seed(communityCount: 2, linkedCount: 5, rootCount: 3, links: [0: [0, 1, 2], 1: [2, 3, 4]])
            let session = self.start(communities: self.communities)
            guard let other = world.fixture.openAnotherProcess() else {
                XCTFail("no value box")
                return
            }
            var nextId: [PeerId: Int32] = [:]
            func nextMessageId(_ peerId: PeerId) -> Int32 {
                let id = (nextId[peerId] ?? 1) + 1
                nextId[peerId] = id
                return id
            }
            for step in 0 ..< 40 {
                let kind = random.next(9)
                let process = kind == 8 ? other : world.postbox
                let a = random.next(5)
                let b = random.next(3)
                let c = random.next(4)
                world.fixture.transaction(in: process) { transaction in
                    switch kind {
                    case 0:
                        world.addMessage(transaction, peerId: world.root(b), id: nextMessageId(world.root(b)), timestamp: Int32(clamping: 1000 + step * 10))
                    case 1:
                        world.addMessage(transaction, peerId: world.linked(a), id: nextMessageId(world.linked(a)), timestamp: Int32(clamping: 1000 + step * 10), author: b, text: "s\(step)")
                    case 2:
                        world.setUnread(transaction, peerId: world.linked(a), count: Int32(clamping: c))
                    case 3:
                        world.setLinks(transaction, community: b % 2, links: (0 ..< 5).filter { _ in random.next(2) == 0 })
                    case 4:
                        // A batch: the list, a summary and a rename at once.
                        world.addMessage(transaction, peerId: world.root(b), id: nextMessageId(world.root(b)), timestamp: Int32(clamping: 1000 + step * 10))
                        world.addMessage(transaction, peerId: world.linked(a), id: nextMessageId(world.linked(a)), timestamp: Int32(clamping: 1001 + step * 10), author: c % 3, text: "b\(step)")
                        world.rename(transaction, author: c % 3, title: "author \(step)")
                    case 5:
                        world.setForumTopicUnread(transaction, forum: world.linked(4), threadId: Int64(clamping: 1 + c % 2), count: Int32(clamping: b))
                    case 6:
                        transaction.updatePeerChatListInclusion(world.community(b % 2), inclusion: c == 0 ? .notIncluded : .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: Int32(clamping: 500 + step)))
                    case 7:
                        transaction.setPeerChatInterfaceState(world.linked(a), state: StoredPeerChatInterfaceState(overrideChatTimestamp: Int32(clamping: 9000 + step), historyScrollMessageIndex: nil, associatedMessageIds: [], data: Data([UInt8(truncatingIfNeeded: step)])))
                    default:
                        // Another process: a message in a linked chat, now and then a root chat too.
                        world.addMessage(transaction, peerId: world.linked(a), id: nextMessageId(world.linked(a)), timestamp: Int32(clamping: 1000 + step * 10), text: "x\(step)")
                        if c == 0 {
                            world.addMessage(transaction, peerId: world.root(b), id: nextMessageId(world.root(b)), timestamp: Int32(clamping: 1000 + step * 10))
                        }
                    }
                }
                world.fixture.transaction { _ in }
                world.settle()
                self.assertSame(session, communities: self.communities, "seed \(seed), step \(step), kind \(kind)")
            }
        }
    }
}
