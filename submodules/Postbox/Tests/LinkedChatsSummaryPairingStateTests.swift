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
                return ActionDisposable {
                    source.markDisposed()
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
}
