import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// `linkedChatsSummaryPairing` with the list updates, the kept views and the reads in the test's hands: each is a signal
/// whose subscriber the test keeps and sends to when it likes, on any thread. Through a Postbox every one of them is sent
/// on the Postbox queue, after the transaction that started it; these cases are the orders that queue never makes, which
/// the pairing's state must still get right.
final class LinkedChatsSummaryPairingHarness {
    struct Update {
        let id: Int
        let peerIds: [PeerId]
    }

    /// What the pairing maps a view to: each requested peer's linked chats.
    typealias Value = [PeerId: Set<PeerId>]

    struct Output: Equatable, CustomStringConvertible {
        let updateId: Int
        let value: Value?
        let isFirst: Bool

        var description: String {
            let value = self.value.map { value in
                return value.sorted(by: { $0.key < $1.key }).map { "\($0.key.id._internalGetInt64Value()): \($0.value.map { $0.id._internalGetInt64Value() }.sorted())" }.joined(separator: ", ")
            } ?? "none"
            return "\(self.isFirst ? "first" : "later") \(self.updateId) {\(value)}"
        }
    }

    /// A kept view or a read the pairing started.
    final class Source {
        let peerIds: [PeerId]
        private let subscriber: Subscriber<LinkedChatsSummaryView, NoError>
        private let lock = NSLock()
        private var disposed = false

        init(peerIds: [PeerId], subscriber: Subscriber<LinkedChatsSummaryView, NoError>) {
            self.peerIds = peerIds
            self.subscriber = subscriber
        }

        /// Sends a view in which every peer of the source links the chat `linked`.
        func send(linked: Int64) {
            self.subscriber.putNext(LinkedChatsSummaryPairingHarness.view(peerIds: self.peerIds, linked: linked))
        }

        fileprivate func markDisposed() {
            self.lock.lock()
            self.disposed = true
            self.lock.unlock()
        }

        var isDisposed: Bool {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.disposed
        }
    }

    static func peer(_ i: Int64) -> PeerId {
        return MessageHistoryTableFixture.peerId(i)
    }

    static func view(peerIds: [PeerId], linked: Int64) -> LinkedChatsSummaryView {
        var entries: [PeerId: LinkedChatsSummaryView.Entry] = [:]
        for peerId in peerIds {
            entries[peerId] = LinkedChatsSummaryView.Entry(peer: nil, cachedData: nil, linkedPeerIds: [LinkedChatsSummaryPairingHarness.peer(linked)], topMessage: nil)
        }
        return LinkedChatsSummaryView(entries: entries, readStates: [:])
    }

    /// The value `view(peerIds:linked:)` maps to.
    static func value(peerIds: [PeerId], linked: Int64) -> Value {
        var result: Value = [:]
        for peerId in peerIds {
            result[peerId] = [LinkedChatsSummaryPairingHarness.peer(linked)]
        }
        return result
    }

    private let lock = NSLock()
    private var updatesSubscriber: Subscriber<Update, NoError>?
    private var startedLives: [Source] = []
    private var startedReads: [Source] = []
    private var recorded: [Output] = []
    private var subscription: Disposable?

    /// Called on the thread that starts a kept view or a read, inside the pairing, after it is recorded. Set before `start`.
    var liveStarted: ((Source) -> Void)?
    var readStarted: ((Source) -> Void)?
    /// Called with every output, after it is recorded, on the thread the pairing sends it on. Set before `start`.
    var received: ((Output) -> Void)?
    /// Called on the thread that disposes a kept view, inside its dispose. Set before `start`.
    var liveDisposed: ((Source) -> Void)?

    func start() {
        let updates = Signal<Update, NoError> { [weak self] subscriber in
            self?.withLock {
                self?.updatesSubscriber = subscriber
            }
            return EmptyDisposable
        }
        let paired = linkedChatsSummaryPairing(updates: updates, peerIds: { $0.peerIds }, value: { view -> Value in
            return view.entries.mapValues { $0.linkedPeerIds }
        }, live: { [weak self] peerIds in
            return Signal { subscriber in
                let source = Source(peerIds: peerIds, subscriber: subscriber)
                self?.withLock {
                    self?.startedLives.append(source)
                }
                self?.liveStarted?(source)
                return ActionDisposable { [weak self] in
                    source.markDisposed()
                    self?.liveDisposed?(source)
                }
            }
        }, read: { [weak self] peerIds in
            return Signal { subscriber in
                let source = Source(peerIds: peerIds, subscriber: subscriber)
                self?.withLock {
                    self?.startedReads.append(source)
                }
                self?.readStarted?(source)
                return ActionDisposable {
                    source.markDisposed()
                }
            }
        })
        let subscription = paired.start(next: { [weak self] paired in
            let output = Output(updateId: paired.update.id, value: paired.value, isFirst: paired.isFirst)
            self?.withLock {
                self?.recorded.append(output)
            }
            self?.received?(output)
        })
        self.withLock {
            self.subscription = subscription
        }
    }

    func send(_ id: Int, _ peerIds: [PeerId]) {
        let subscriber = self.withLock { self.updatesSubscriber }
        subscriber?.putNext(Update(id: id, peerIds: peerIds))
    }

    func dispose() {
        let subscription = self.withLock { self.subscription }
        subscription?.dispose()
    }

    var lives: [Source] {
        return self.withLock { self.startedLives }
    }

    var reads: [Source] {
        return self.withLock { self.startedReads }
    }

    var outputs: [Output] {
        return self.withLock { self.recorded }
    }

    private func withLock<T>(_ f: () -> T) -> T {
        self.lock.lock()
        defer { self.lock.unlock() }
        return f()
    }
}

final class LinkedChatsSummaryPairingStateTests: XCTestCase {
    private typealias Harness = LinkedChatsSummaryPairingHarness

    private let a = LinkedChatsSummaryPairingHarness.peer(1)
    private let b = LinkedChatsSummaryPairingHarness.peer(2)

    // MARK: - A read for a replaced update

    /// The read for an update showing A arrives after the next update, showing A and B, was taken in and before that read
    /// was disposed (here while B's view starts, inside the pairing; a read sent from another thread at that moment does
    /// the same). It is for A alone: it must not go out as the new update's first output (B's row would have no summary),
    /// and it must not use up the new update's own read, which carries both.
    func testAReadForAReplacedUpdateIsDroppedWhenItArrivesLate() {
        let harness = Harness()
        let a = self.a
        let b = self.b
        harness.liveStarted = { [weak harness] source in
            guard let harness, Set(source.peerIds) == [a, b] else {
                return
            }
            // The first update's read, still pending, sends now.
            harness.reads.first?.send(linked: 10)
        }
        harness.start()
        harness.send(0, [a])
        harness.send(1, [a, b])
        XCTAssertEqual(harness.reads.count, 2)
        harness.reads.last?.send(linked: 11)

        let outputs = harness.outputs
        XCTAssertEqual(outputs, [Harness.Output(updateId: 1, value: Harness.value(peerIds: [a, b], linked: 11), isFirst: true)])
        // The first output for the update showing A and B carries both.
        let firstForBoth = outputs.first(where: { $0.updateId == 1 })
        XCTAssertEqual(firstForBoth?.value.map { Set($0.keys) }, [a, b], "\(outputs)")
        XCTAssertEqual(harness.reads.first?.isDisposed, true)
    }

    /// The same for the kept view: after the update showing A and B was taken in and its read shown (here the read
    /// answers as it starts), the view kept for A alone sends before it is disposed. Its value is for A alone and must
    /// not go out with the new update.
    func testAReplacedKeptViewsValueIsDroppedWhenItArrivesLate() {
        let harness = Harness()
        let a = self.a
        let b = self.b
        harness.readStarted = { [weak harness] source in
            guard let harness, Set(source.peerIds) == [a, b] else {
                return
            }
            source.send(linked: 11)
            // The view kept for A, replaced but not disposed yet, sends now.
            harness.lives.first?.send(linked: 12)
        }
        harness.start()
        harness.send(0, [a])
        harness.reads.last?.send(linked: 10)
        harness.send(1, [a, b])

        XCTAssertEqual(harness.outputs, [
            Harness.Output(updateId: 0, value: Harness.value(peerIds: [a], linked: 10), isFirst: true),
            Harness.Output(updateId: 1, value: Harness.value(peerIds: [a, b], linked: 11), isFirst: true)
        ])
        XCTAssertEqual(harness.lives.first?.isDisposed, true)
        XCTAssertEqual(harness.lives.last?.isDisposed, false)
    }

    // MARK: - A kept view that sends as it starts

    /// A kept view that sends its value while it is started (a view that answers synchronously) sends it before the
    /// update's read: it must wait for that read, which is the update's first output, as every kept-view value does
    /// while the read is pending. Also when the communities change after a read was shown.
    func testAKeptViewThatSendsAsItStartsWaitsForTheRead() {
        let harness = Harness()
        let a = self.a
        let b = self.b
        harness.liveStarted = { source in
            source.send(linked: 20)
        }
        harness.start()
        harness.send(0, [a])
        XCTAssertEqual(harness.outputs, [], "nothing before the update's read")
        harness.reads.last?.send(linked: 21)
        XCTAssertEqual(harness.outputs, [Harness.Output(updateId: 0, value: Harness.value(peerIds: [a], linked: 21), isFirst: true)])

        harness.send(1, [a, b])
        XCTAssertEqual(harness.lives.count, 2)
        XCTAssertEqual(harness.outputs.count, 1, "nothing for the new update before its read: \(harness.outputs)")
        harness.reads.last?.send(linked: 22)
        XCTAssertEqual(harness.outputs.last, Harness.Output(updateId: 1, value: Harness.value(peerIds: [a, b], linked: 22), isFirst: true))

        // The kept view's later values go out as later ones.
        harness.lives.last?.send(linked: 23)
        XCTAssertEqual(harness.outputs.last, Harness.Output(updateId: 1, value: Harness.value(peerIds: [a, b], linked: 23), isFirst: false))
        XCTAssertEqual(harness.outputs.count, 3)
    }

    // MARK: - Sending outside the lock

    /// The downstream, handling an output, waits for another thread that disposes the subscription. Sent under the
    /// pairing's lock, the dispose waited for that lock and the downstream for the dispose: a deadlock (here a timeout).
    func testADownstreamWaitingForADisposeOnAnotherThreadDoesNotDeadlock() {
        self.runDownstreamWaitingForADispose(readAnswersAsItStarts: false)
    }

    /// The same with a read that answers while it is started (a Postbox whose queue is the main queue runs the
    /// transaction inline): its output is decided inside the update's own `perform` and must still be sent after the
    /// lock is released.
    func testADownstreamWaitingForADisposeOnAnotherThreadDoesNotDeadlockWithAnInlineRead() {
        self.runDownstreamWaitingForADispose(readAnswersAsItStarts: true)
    }

    private func runDownstreamWaitingForADispose(readAnswersAsItStarts: Bool, file: StaticString = #file, line: UInt = #line) {
        let harness = Harness()
        let a = self.a
        if readAnswersAsItStarts {
            harness.readStarted = { source in
                source.send(linked: 1)
            }
        }
        let disposed = DispatchSemaphore(value: 0)
        let result = Atomic<DispatchTimeoutResult?>(value: nil)
        harness.received = { [weak harness] _ in
            guard let harness, result.with({ $0 }) == nil else {
                return
            }
            DispatchQueue.global().async {
                harness.dispose()
                disposed.signal()
            }
            let waited = disposed.wait(timeout: .now() + 2.0)
            let _ = result.swap(waited)
        }
        harness.start()
        harness.send(0, [a])
        if !readAnswersAsItStarts {
            harness.reads.last?.send(linked: 1)
        }
        XCTAssertEqual(result.with { $0 }, .success, "the dispose waited for the output to be handled", file: file, line: line)
        if result.with({ $0 }) == .timedOut {
            // Let the dispose finish before the harness goes.
            let _ = disposed.wait(timeout: .now() + 10.0)
        }
        XCTAssertEqual(harness.lives.first?.isDisposed, true, file: file, line: line)
        XCTAssertEqual(harness.outputs, [Harness.Output(updateId: 0, value: Harness.value(peerIds: [a], linked: 1), isFirst: true)], file: file, line: line)
    }

    /// The downstream, handling an output, waits for another thread that sends a kept-view value. That value's output is
    /// sent after the one being handled, and the other thread does not wait for it.
    func testADownstreamWaitingForAValueFromAnotherThreadGetsItAfter() {
        let harness = Harness()
        let a = self.a
        let sent = DispatchSemaphore(value: 0)
        let result = Atomic<DispatchTimeoutResult?>(value: nil)
        let depth = Atomic<Int>(value: 0)
        let maxDepth = Atomic<Int>(value: 0)
        harness.received = { [weak harness] _ in
            let current = depth.modify { $0 + 1 }
            let _ = maxDepth.modify { max($0, current) }
            defer {
                let _ = depth.modify { $0 - 1 }
            }
            guard let harness, result.with({ $0 }) == nil, let live = harness.lives.first else {
                return
            }
            DispatchQueue.global().async {
                live.send(linked: 2)
                sent.signal()
            }
            let waited = sent.wait(timeout: .now() + 2.0)
            let _ = result.swap(waited)
        }
        harness.start()
        harness.send(0, [a])
        harness.reads.last?.send(linked: 1)
        XCTAssertEqual(result.with { $0 }, .success, "the other thread's value waited for the output to be handled")
        if result.with({ $0 }) == .timedOut {
            let _ = sent.wait(timeout: .now() + 10.0)
        }
        XCTAssertEqual(harness.outputs, [
            Harness.Output(updateId: 0, value: Harness.value(peerIds: [a], linked: 1), isFirst: true),
            Harness.Output(updateId: 0, value: Harness.value(peerIds: [a], linked: 2), isFirst: false)
        ])
        XCTAssertEqual(maxDepth.with { $0 }, 1, "an output was sent while another was being handled")
    }

    /// A replaced kept view whose dispose waits for another thread that sends to the pairing (here the new view's value).
    /// Disposed under the pairing's lock, the other thread waited for that lock and the dispose for the other thread.
    func testAReplacedViewsDisposeWaitingForAnotherThreadDoesNotDeadlock() {
        let harness = Harness()
        let a = self.a
        let b = self.b
        let sent = DispatchSemaphore(value: 0)
        let result = Atomic<DispatchTimeoutResult?>(value: nil)
        harness.liveDisposed = { [weak harness] source in
            guard let harness, source.peerIds == [a], let newLive = harness.lives.last, newLive !== source else {
                return
            }
            DispatchQueue.global().async {
                newLive.send(linked: 3)
                sent.signal()
            }
            let _ = result.swap(sent.wait(timeout: .now() + 2.0))
        }
        harness.start()
        harness.send(0, [a])
        harness.reads.last?.send(linked: 1)
        harness.send(1, [a, b])
        XCTAssertEqual(result.with { $0 }, .success, "the other thread waited for the dispose")
        if result.with({ $0 }) == .timedOut {
            let _ = sent.wait(timeout: .now() + 10.0)
        }
        // The new view's value came while the update's read was pending: held back, the read's value is the first.
        harness.reads.last?.send(linked: 4)
        XCTAssertEqual(harness.outputs, [
            Harness.Output(updateId: 0, value: Harness.value(peerIds: [a], linked: 1), isFirst: true),
            Harness.Output(updateId: 1, value: Harness.value(peerIds: [a, b], linked: 4), isFirst: true)
        ])
    }

    /// The downstream, handling an output, sends the next list update itself (synchronously, on the same thread). That
    /// update's output goes out after the one being handled returns, not inside it.
    func testAnOutputQueuedWhileAnotherIsHandledGoesOutAfterIt() {
        let harness = Harness()
        let a = self.a
        let depth = Atomic<Int>(value: 0)
        let maxDepth = Atomic<Int>(value: 0)
        harness.received = { [weak harness] output in
            let current = depth.modify { $0 + 1 }
            let _ = maxDepth.modify { max($0, current) }
            if output.updateId == 0 {
                harness?.send(1, [])
            }
            let _ = depth.modify { $0 - 1 }
        }
        harness.start()
        harness.send(0, [a])
        harness.reads.last?.send(linked: 1)
        XCTAssertEqual(harness.outputs, [
            Harness.Output(updateId: 0, value: Harness.value(peerIds: [a], linked: 1), isFirst: true),
            Harness.Output(updateId: 1, value: nil, isFirst: true)
        ])
        XCTAssertEqual(maxDepth.with { $0 }, 1, "the second output was sent inside the first")
    }

    /// List updates on one thread, kept-view values on another, each update's read answering as it starts: whatever the
    /// interleaving, the outputs go out in the order the pairing decided them (never an older update's after a newer
    /// one's, and each update's first output before its later ones). The old code held its lock while sending; this
    /// keeps a version that sends outside the lock from reordering.
    func testOutputsFromTwoThreadsKeepTheirOrder() {
        let harness = Harness()
        let a = self.a
        harness.readStarted = { source in
            source.send(linked: 0)
        }
        harness.start()
        harness.send(0, [a])
        guard let live = harness.lives.first else {
            XCTFail("no kept view")
            return
        }
        let count = 2000
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            for i in 1 ... count {
                harness.send(i, [a])
            }
        }
        DispatchQueue.global().async(group: group) {
            for j in 1 ... count {
                live.send(linked: Int64(j))
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 30.0), .success)

        let outputs = harness.outputs
        var violations: [String] = []
        var lastId = -1
        for (i, output) in outputs.enumerated() {
            if output.updateId < lastId {
                violations.append("\(i): \(output) after update \(lastId)")
            } else if output.updateId > lastId && !output.isFirst {
                violations.append("\(i): \(output) before the update's first")
            }
            lastId = output.updateId
        }
        XCTAssertEqual(violations.prefix(5), [], "\(violations.count) out of order")
        XCTAssertEqual(Set(outputs.filter { $0.isFirst }.map { $0.updateId }), Set(0 ... count))
    }
}
