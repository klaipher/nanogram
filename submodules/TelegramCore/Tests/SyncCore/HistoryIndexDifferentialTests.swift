import XCTest
import Postbox
@testable import TelegramCore

/// Differential test 5 (phase C1 of the one two-way sync machine, design §7.5): the Lean history store (`HStore`,
/// `SyncCore/Model/HistoryWorld.lean`, run by `Model/HoleStoreRun.lean`) against Postbox's message history hole index
/// and anchor. Seeded random operations on one chat, each one Postbox transaction through the `Transaction` operation or
/// the TelegramCore helper the host uses; after every operation the chat's canonical text (its stored ids, its anchor,
/// the ids under a hole of the main history, of two tags and of two threads, the threads' fill marks, over ids 1…40) is
/// the Lean store's. A disagreement is fixed in `HStore` unless it is Postbox's defect.
final class HistoryIndexDifferentialTests: XCTestCase {
    private static let n: Int32 = 40
    private static let threads: [Int64] = [11, 12]

    private var fixture: StateSyncFixture!

    override func setUpWithError() throws {
        try super.setUpWithError()
        self.fixture = try StateSyncFixture(name: "history-index")
    }

    override func tearDown() {
        if let fixture = self.fixture {
            XCTAssertTrue(fixture.close(), "the Postbox was still retained at close")
        }
        self.fixture = nil
        super.tearDown()
    }

    /// SplitMix64, as the model's `Rng`.
    private struct Rng {
        var state: UInt64

        mutating func below(_ n: UInt64) -> UInt64 {
            self.state = self.state &+ 0x9E3779B97F4A7C15
            var z = self.state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z = z ^ (z >> 31)
            return n == 0 ? 0 : z % n
        }
    }

    /// The tag of the model's tag 1 and 2 (two of the seed's thirteen; messages carry no other).
    private static func messageTag(_ tag: UInt64) -> MessageTags {
        return tag == 1 ? .photoOrVideo : .file
    }

    /// The model's space `(thread, tag)` as Postbox addresses it.
    private static func space(thread: UInt64, tag: UInt64) -> (threadId: Int64?, space: MessageHistoryHoleOperationSpace) {
        if thread != 0 {
            return (Int64(thread), .everywhere)
        }
        return (nil, tag == 0 ? .everywhere : .tag(HistoryIndexDifferentialTests.messageTag(tag)))
    }

    private static func message(_ m: SyncModelHoleMsg, peerId: PeerId) -> StoreMessage {
        var tags: MessageTags = []
        if m.tag1 {
            tags.insert(.photoOrVideo)
        }
        if m.tag2 {
            tags.insert(.file)
        }
        // Dates rise with ids: Postbox orders a chat by date, the model by id.
        return StoreMessage(id: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: Int32(m.id)), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: m.thread == 0 ? nil : Int64(m.thread), timestamp: 1_000_000 + Int32(m.id) * 10, flags: [.Incoming], tags: tags, globalTags: [], localTags: [], forwardInfo: nil, authorId: peerId, text: "m\(m.id)", attributes: [], media: [])
    }

    /// Each id's spaces, fixed for the seed: a thread at most (of `threads`), tags of the two.
    private static func randomMessages(_ rng: inout Rng) -> [SyncModelHoleMsg] {
        return (1 ... UInt64(HistoryIndexDifferentialTests.n)).map { id in
            let thread: UInt64
            switch rng.below(4) {
            case 2:
                thread = 11
            case 3:
                thread = 12
            default:
                thread = 0
            }
            return SyncModelHoleMsg(id: id, thread: thread, tag1: rng.below(3) == 0, tag2: rng.below(3) == 0)
        }
    }

    /// A range of a few ids inside `1…n`.
    private static func randomRange(_ rng: inout Rng) -> (UInt64, UInt64) {
        let n = UInt64(HistoryIndexDifferentialTests.n)
        let lo = 1 + rng.below(n)
        return (lo, min(n, lo + rng.below(10)))
    }

    private static func randomSpace(_ rng: inout Rng) -> (thread: UInt64, tag: UInt64) {
        switch rng.below(6) {
        case 0:
            return (11, 0)
        case 1:
            return (12, 0)
        case 2:
            return (0, 1)
        case 3:
            return (0, 2)
        default:
            return (0, 0)
        }
    }

    /// An op; never one that stores an id stored before (`used`) and deleted since, nor one stored again out of order or
    /// in order, which Postbox takes as the same message and the model as a new one (a fill's page may hold stored ids:
    /// both take them as stored).
    private static func randomOp(_ rng: inout Rng, messages: [SyncModelHoleMsg], channel: Bool, used: inout Set<UInt64>, stored: inout Set<UInt64>) -> SyncModelHoleOp {
        let n = UInt64(HistoryIndexDifferentialTests.n)
        let fresh = (1 ... n).filter { !used.contains($0) }
        while true {
            switch rng.below(24) {
            case 0 ..< 4:
                guard !fresh.isEmpty else {
                    continue
                }
                let id = fresh[Int(rng.below(UInt64(fresh.count)))]
                used.insert(id)
                stored.insert(id)
                return .random(id: id)
            case 4 ..< 7:
                guard !fresh.isEmpty else {
                    continue
                }
                var ids = Set<UInt64>()
                for _ in 0 ... rng.below(3) {
                    ids.insert(fresh[Int(rng.below(UInt64(fresh.count)))])
                }
                used.formUnion(ids)
                stored.formUnion(ids)
                return .inOrder(ids: ids.sorted())
            case 7 ..< 9:
                guard !fresh.isEmpty else {
                    continue
                }
                let id = fresh[Int(rng.below(UInt64(fresh.count)))]
                used.insert(id)
                stored.insert(id)
                return .upper(top: id)
            case 9 ..< 11:
                let (lo, hi) = randomRange(&rng)
                return .holeEvery(lo: lo, hi: hi)
            case 11 ..< 13:
                let sp = randomSpace(&rng)
                let (lo, hi) = randomRange(&rng)
                return .addHole(thread: sp.thread, tag: sp.tag, lo: lo, hi: hi)
            case 13 ..< 16:
                let sp = randomSpace(&rng)
                let (lo, hi) = randomRange(&rng)
                return .removeHole(thread: sp.thread, tag: sp.tag, lo: lo, hi: hi)
            case 16 ..< 18:
                let candidates = stored.sorted()
                let id = candidates.isEmpty ? 1 + rng.below(n) : candidates[Int(rng.below(UInt64(candidates.count)))]
                stored.remove(id)
                return .delete(id: id)
            case 18:
                return .setAnchor(set: rng.below(4) != 0, anchor: 1 + rng.below(n))
            case 19:
                return .fillToTop(n: 1 + rng.below(n))
            case 20:
                return .dialogAnchor(top: 1 + rng.below(n))
            default:
                // A fill of one space over a few ids: its page some of the space's ids there (fresh or stored), the
                // confirmation's gone (a private chat's only) some stored ids of the space there it left out, the space's
                // proven top at the send nothing or any id.
                let sp = randomSpace(&rng)
                let (lo, hi) = randomRange(&rng)
                let inSpace: (UInt64) -> Bool = { id in
                    let m = messages[Int(id) - 1]
                    if sp.thread != 0 {
                        return m.thread == sp.thread
                    }
                    switch sp.tag {
                    case 1:
                        return m.tag1
                    case 2:
                        return m.tag2
                    default:
                        return true
                    }
                }
                var page: [UInt64] = []
                for id in lo ... hi where inSpace(id) && (!used.contains(id) || stored.contains(id)) {
                    if rng.below(2) == 0 {
                        page.append(id)
                    }
                }
                var gone: [UInt64] = []
                if !channel {
                    for id in stored.sorted() where lo <= id && id <= hi && inSpace(id) && !page.contains(id) {
                        if rng.below(2) == 0 {
                            gone.append(id)
                        }
                    }
                }
                used.formUnion(page)
                stored.formUnion(page)
                stored.subtract(gone)
                let sent = rng.below(2) == 0 ? 0 : 1 + rng.below(n)
                return .fill(thread: sp.thread, tag: sp.tag, page: page, gone: gone, lo: lo, hi: hi, sent: sent)
            }
        }
    }

    /// The reads that write (a chat's first hole read seeds its hole index, a thread's too; the first anchor read stores
    /// the seed's initial anchor), done once before the ops, so every read after them is pure.
    private func setUp(peerId: PeerId) {
        let _ = self.fixture.transaction { transaction -> Void in
            let _ = transaction.getHoles(peerId: peerId, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, in: 1 ... HistoryIndexDifferentialTests.n)
            let _ = transaction.getMessageHistoryAnchor(peerId: peerId, namespace: Namespaces.Message.Cloud)
            for threadId in HistoryIndexDifferentialTests.threads {
                let _ = transaction.getHoles(peerId: peerId, threadId: threadId, namespace: Namespaces.Message.Cloud, space: .everywhere, in: 1 ... HistoryIndexDifferentialTests.n)
            }
        }
    }

    private func apply(_ op: SyncModelHoleOp, peerId: PeerId, messages: [SyncModelHoleMsg]) {
        let namespace = Namespaces.Message.Cloud
        let store: (UInt64) -> StoreMessage = { id in
            HistoryIndexDifferentialTests.message(messages[Int(id) - 1], peerId: peerId)
        }
        let _ = self.fixture.transaction { transaction -> Void in
            switch op {
            case let .random(id):
                let _ = transaction.addMessages([store(id)], location: .Random)
            case let .inOrder(ids):
                let _ = transaction.addMessages(ids.map(store), location: .InOrder)
            case let .upper(top):
                let _ = transaction.addMessages([store(top)], location: .UpperHistoryBlock)
            case let .holeEvery(lo, hi):
                transaction.addHoleInEverySpace(peerId: peerId, namespace: namespace, range: Int32(lo) ... Int32(hi))
            case let .addHole(thread, tag, lo, hi):
                let sp = HistoryIndexDifferentialTests.space(thread: thread, tag: tag)
                transaction.addHole(peerId: peerId, threadId: sp.threadId, namespace: namespace, space: sp.space, range: Int32(lo) ... Int32(hi))
            case let .removeHole(thread, tag, lo, hi):
                let sp = HistoryIndexDifferentialTests.space(thread: thread, tag: tag)
                transaction.removeHole(peerId: peerId, threadId: sp.threadId, namespace: namespace, space: sp.space, range: Int32(lo) ... Int32(hi))
            case let .delete(id):
                transaction.deleteMessages([MessageId(peerId: peerId, namespace: namespace, id: Int32(id))], forEachMedia: nil)
            case let .setAnchor(set, anchor):
                transaction.setMessageHistoryAnchor(peerId: peerId, namespace: namespace, anchor: set ? .id(Int32(anchor)) : .none)
            case let .fillToTop(n):
                raiseHistoryAnchorOverMainHoles(transaction: transaction, peerId: peerId, to: Int32(n))
            case let .dialogAnchor(top):
                setHistoryAnchorFromDialogTop(transaction: transaction, peerId: peerId, topMessageId: Int32(top))
            case let .fill(thread, tag, page, gone, lo, hi, sent):
                // `historyFillStore`'s writes for a `.direct` fill: the page stored as a fill of its space, the
                // confirmation's gone deleted, the range closed but for the holes kept below a newer message, a thread's
                // fill mark raised (a channel's only: `raiseHistoryThreadFillMark` checks).
                let sp = HistoryIndexDifferentialTests.space(thread: thread, tag: tag)
                let closedRange = Int32(lo) ... Int32(hi)
                let _ = transaction.addMessages(page.map(store), location: .Fill(sp.space, threadId: sp.threadId, range: closedRange))
                if !gone.isEmpty {
                    transaction.deleteMessages(gone.map { MessageId(peerId: peerId, namespace: namespace, id: Int32($0)) }, forEachMedia: nil)
                }
                let answerIds = page.map { Int32($0) }
                let kept = historyFillHolesKeptBelowNewerStore(transaction: transaction, peerId: peerId, threadId: sp.threadId, namespace: namespace, space: sp.space, answerIds: answerIds, closedRange: closedRange, newestAtSend: sent == 0 ? nil : Int32(sent))
                let closed = IndexSet(integersIn: Int(lo) ... Int(hi)).subtracting(kept)
                for part in closed.rangeView {
                    transaction.removeHole(peerId: peerId, threadId: sp.threadId, namespace: namespace, space: sp.space, range: Int32(part.lowerBound) ... Int32(part.upperBound - 1))
                }
                if !kept.isEmpty {
                    self.fillsKeeping += 1
                }
                if let threadId = sp.threadId {
                    let before = transaction.getMessageHistoryThreadFillMark(peerId: peerId, threadId: threadId, namespace: namespace)
                    raiseHistoryThreadFillMark(transaction: transaction, peerId: peerId, threadId: threadId, closed: closed, answerIds: answerIds)
                    if transaction.getMessageHistoryThreadFillMark(peerId: peerId, threadId: threadId, namespace: namespace) != before {
                        self.marksRaised += 1
                    }
                }
            }
        }
    }

    /// Fills that kept holes below a newer message (I-2) and fills that raised a thread's fill mark, over the run.
    private var fillsKeeping = 0
    private var marksRaised = 0

    private static func ids(_ set: IndexSet) -> String {
        return "[" + set.map { "\($0)" }.joined(separator: ",") + "]"
    }

    /// `HoleRunConfig.canonical`'s text, read from Postbox.
    private func canonical(peerId: PeerId) -> String {
        let n = HistoryIndexDifferentialTests.n
        let namespace = Namespaces.Message.Cloud
        return self.fixture.transaction { transaction -> String in
            let stored = transaction.messageIdsInRange(peerId: peerId, namespace: namespace, range: 1 ... n, limit: 1000).map { $0.id }.sorted()
            let anchor: String
            if case let .id(id)? = transaction.getMessageHistoryAnchor(peerId: peerId, namespace: namespace) {
                anchor = "\(id)"
            } else {
                anchor = "-"
            }
            let holes: (Int64?, MessageHistoryHoleSpace) -> String = { threadId, space in
                HistoryIndexDifferentialTests.ids(transaction.getHoles(peerId: peerId, threadId: threadId, namespace: namespace, space: space, in: 1 ... n))
            }
            var text = "stored=[\(stored.map { "\($0)" }.joined(separator: ","))] anchor=\(anchor) main=\(holes(nil, .everywhere)) t1=\(holes(nil, .tag(.photoOrVideo))) t2=\(holes(nil, .tag(.file)))"
            for threadId in HistoryIndexDifferentialTests.threads {
                let mark = transaction.getMessageHistoryThreadFillMark(peerId: peerId, threadId: threadId, namespace: namespace) ?? 0
                text += " th\(threadId)=\(holes(threadId, .everywhere)) mark\(threadId)=\(mark)"
            }
            return text
        } ?? "no transaction"
    }

    func testHoleOperationsMatchTheModel() {
        var counts: [String: Int] = [:]
        defer {
            print("HistoryIndexDifferentialTests: ops \(counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")); fills keeping holes \(self.fillsKeeping), thread marks raised \(self.marksRaised)")
        }
        for seed in UInt64(1) ... 200 {
            var rng = Rng(state: seed)
            let channel = seed % 2 == 0
            let peerId = channel ? StateSyncFixture.channelPeerId(Int64(30_000 + seed)) : StateSyncFixture.userPeerId(Int64(30_000 + seed))
            let messages = HistoryIndexDifferentialTests.randomMessages(&rng)
            var used = Set<UInt64>()
            var stored = Set<UInt64>()
            let ops = (0 ..< 40).map { _ in HistoryIndexDifferentialTests.randomOp(&rng, messages: messages, channel: channel, used: &used, stored: &stored) }
            let cfg = SyncModelHoleRunConfig(channel: channel, threads: HistoryIndexDifferentialTests.threads.map { UInt64($0) }, msgs: messages)
            let expected = syncModelHoleStoreRun(cfg: cfg, ops: ops, n: UInt64(HistoryIndexDifferentialTests.n))
            XCTAssertEqual(expected.count, ops.count)
            self.setUp(peerId: peerId)
            for step in 0 ..< ops.count {
                counts["\(ops[step])".prefix(while: { $0 != "(" }).components(separatedBy: ".").last ?? "?", default: 0] += 1
                self.apply(ops[step], peerId: peerId, messages: messages)
                let postbox = self.canonical(peerId: peerId)
                if postbox != expected[step] {
                    XCTFail("seed \(seed) (\(channel ? "channel" : "user")), op \(step) \(ops[step]):\n Postbox \(postbox)\n Lean    \(expected[step])\n ops \(ops.prefix(step + 1))\n spaces \(messages.filter { $0.thread != 0 || $0.tag1 || $0.tag2 }.map { "\($0.id):\($0.thread)\($0.tag1 ? "a" : "")\($0.tag2 ? "b" : "")" })")
                    break
                }
            }
        }
    }
}
