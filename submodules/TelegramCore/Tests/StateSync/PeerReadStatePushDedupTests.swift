import Foundation
import XCTest
import SwiftSignalKit
import Postbox
import TelegramApi
@testable import TelegramCore

/// The read-state sync sends a push once: two `Push` operations that differ only in what the server never sees (the top
/// known id, the outgoing read id, the unread count) make one `messages.readHistory`, and a push the server answered is
/// not repeated; a new maximum read id, or a push that was not answered, is still sent.
final class PeerReadStatePushDedupTests: StateSyncTestCase {
    private let readHistoryName = "messages.readHistory"
    private let getHistoryName = "messages.getHistory"
    private var syncDisposable: Disposable?

    override func tearDown() {
        self.syncDisposable?.dispose()
        self.syncDisposable = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func idBased(_ maxRead: Int32, known: Int32, count: Int32, outgoing: Int32 = 0, markedUnread: Bool = false) -> CombinedPeerReadState {
        return CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: maxRead, maxOutgoingReadId: outgoing, maxKnownId: known, count: count, markedUnread: markedUnread))])
    }

    private func readHistoryCount() -> Int {
        return self.server.requests.filter({ $0.name == self.readHistoryName }).count
    }

    /// A private chat with messages `1 ... 5` stored, 2 of them unread (read mark 5 left over from a stale count), the
    /// state manager idle, the synchronizer running and every request it can send answered. The server's dialog reports
    /// the highest read mark it accepted (5 before any push), as a real server does: a validation after a push (the
    /// read reached over a hole, so it is queued to sync) finds the server at the pushed mark, not behind it. A server
    /// stuck behind would make the core path push the mark again (its machine turns a validation that finds the server
    /// behind into a push), which is right for such a server and not what these tests are about.
    private func startSynchronizer(userId: Int64) -> PeerId {
        let peer = self.seedUserChat(userId)
        for id in 1 ... 5 as ClosedRange<Int32> {
            self.fixture.storeMessage(peerId: peer, id: id, timestamp: self.baseDate + id, authorId: peer, text: "m\(id)")
        }
        self.fixture.seedReadState(peerId: peer, maxIncomingReadId: 5, maxOutgoingReadId: 0, maxKnownId: 5, count: 2)
        self.launchIdle()
        let serverReadMark = Atomic<Int32>(value: 5)
        self.server.always(self.readHistoryName, { request in
            // `messages.readHistory`'s last field is `max_id`.
            let payload = request.payload
            if payload.count >= 4 {
                let maxId = payload.suffix(4).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
                let _ = serverReadMark.modify { max($0, maxId) }
            }
            return .result(Api.messages.AffectedMessages.affectedMessages(.init(pts: 100, ptsCount: 0)))
        })
        self.server.always(self.getHistoryName, { _ in
            return .result(StateSyncApi.messages([StateSyncApi.privateMessage(id: 5, peerUserId: userId, fromUserId: userId, date: Int32(clamping: Int64(self.baseDate) + 5))]))
        })
        self.server.always(StateSyncRequestName.getPeerDialogs, { _ in
            let readMark = serverReadMark.with { $0 }
            return .result(StateSyncApi.peerDialogs(dialogs: [StateSyncApi.dialog(peer: StateSyncApi.peerUser(userId), topMessage: max(5, readMark), readInboxMaxId: readMark, unreadCount: 0)], state: StateSyncApi.state(pts: 100, qts: 5, date: self.baseDate, seq: 10)))
        })
        self.syncDisposable = managedSynchronizePeerReadStates(network: self.network, postbox: self.fixture.postbox, stateManager: self.stateManager).start()
        return peer
    }

    private func readInteractively(_ peer: PeerId, upTo id: Int32) {
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.applyInteractiveReadMaxIndex(MessageIndex(id: MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: id), timestamp: self.baseDate + id))
        }
    }

    private func waitUntilSynchronized(_ peer: PeerId) {
        self.fixture.eventually {
            let operation = self.fixture.wait(self.fixture.postbox.synchronizePeerReadStatesView() |> map { $0.operations[peer] }) ?? nil
            return operation == nil
        }
        self.drainOperationQueue()
    }

    // MARK: - Payload

    func testPushesDifferingOnlyInLocalBookkeepingHaveTheSamePayload() {
        let a = PeerReadStateSynchronizationOperation.Push(state: self.idBased(5, known: 5, count: 0), thenSync: false)
        let b = PeerReadStateSynchronizationOperation.Push(state: self.idBased(5, known: 9, count: 4, outgoing: 3), thenSync: false)
        XCTAssertEqual(a.syncPayload, b.syncPayload)
        XCTAssertNotEqual(a, b)
    }

    func testPushesDifferingInWhatIsSentHaveDifferentPayloads() {
        let base = PeerReadStateSynchronizationOperation.Push(state: self.idBased(5, known: 5, count: 0), thenSync: false)
        XCTAssertNotEqual(base.syncPayload, PeerReadStateSynchronizationOperation.Push(state: self.idBased(6, known: 6, count: 0), thenSync: false).syncPayload)
        XCTAssertNotEqual(base.syncPayload, PeerReadStateSynchronizationOperation.Push(state: self.idBased(5, known: 5, count: 0, markedUnread: true), thenSync: false).syncPayload)
        XCTAssertNotEqual(base.syncPayload, PeerReadStateSynchronizationOperation.Push(state: self.idBased(5, known: 5, count: 0), thenSync: true).syncPayload)
        XCTAssertNotEqual(base.syncPayload, PeerReadStateSynchronizationOperation.Validate.syncPayload)
    }

    // MARK: - Ledger

    func testLedgerDropsAPushTheServerDisagreesWith() {
        let ledger = PeerReadStatePushLedger()
        let peer = StateSyncFixture.userPeerId(2100)
        let payload = PeerReadStatePushLedger.Payload(maxIncomingReadId: 5, markedUnread: false)
        ledger.record(peerId: peer, payload: payload, generation: ledger.generation(peerId: peer))
        XCTAssertEqual(ledger.lastPush(peerId: peer), payload)

        ledger.note(peerId: peer, serverMaxIncomingReadId: 5, serverMarkedUnread: false)
        XCTAssertEqual(ledger.lastPush(peerId: peer), payload, "the server agrees")
        ledger.note(peerId: peer, serverMaxIncomingReadId: 9, serverMarkedUnread: false)
        XCTAssertEqual(ledger.lastPush(peerId: peer), payload, "the server is ahead")
        ledger.note(peerId: peer, serverMaxIncomingReadId: nil, serverMarkedUnread: true)
        XCTAssertNil(ledger.lastPush(peerId: peer), "another device marked the chat unread")

        ledger.record(peerId: peer, payload: payload, generation: ledger.generation(peerId: peer))
        ledger.note(peerId: peer, serverMaxIncomingReadId: 3, serverMarkedUnread: false)
        XCTAssertNil(ledger.lastPush(peerId: peer), "the server is behind")
    }

    func testLedgerIgnoresAPushThatWasInFlightWhenTheServerReported() {
        let ledger = PeerReadStatePushLedger()
        let peer = StateSyncFixture.userPeerId(2101)
        let generation = ledger.generation(peerId: peer)
        ledger.note(peerId: peer, serverMaxIncomingReadId: 2, serverMarkedUnread: true)
        ledger.record(peerId: peer, payload: PeerReadStatePushLedger.Payload(maxIncomingReadId: 5, markedUnread: false), generation: generation)
        XCTAssertNil(ledger.lastPush(peerId: peer))
    }

    // MARK: - Scripted

    /// Two pushes of the same read mark whose read states differ in the top known id and the unread count: one request.
    func testTwoPushesDifferingOnlyInTopKnownIdAndCountSendOneReadHistory() {
        let peer = self.startSynchronizer(userId: 2001)

        self.readInteractively(peer, upTo: 5)
        self.waitUntilSynchronized(peer)
        XCTAssertEqual(self.readHistoryCount(), 1)

        // Same read mark, other top known id and count.
        self.fixture.seedReadState(peerId: peer, maxIncomingReadId: 5, maxOutgoingReadId: 0, maxKnownId: 6, count: 3)
        self.readInteractively(peer, upTo: 5)
        self.waitUntilSynchronized(peer)

        XCTAssertEqual(self.readHistoryCount(), 1, "requests: \(self.server.requestNames)")
    }

    /// A read mark above the pushed one is pushed.
    func testANewMaxReadIdIsStillPushed() {
        let peer = self.startSynchronizer(userId: 2002)

        self.readInteractively(peer, upTo: 5)
        self.waitUntilSynchronized(peer)
        XCTAssertEqual(self.readHistoryCount(), 1)

        for id in 6 ... 7 as ClosedRange<Int32> {
            self.fixture.storeMessage(peerId: peer, id: id, timestamp: self.baseDate + id, authorId: peer, text: "m\(id)")
        }
        self.readInteractively(peer, upTo: 7)
        self.waitUntilSynchronized(peer)

        let reads = self.server.requests.filter({ $0.name == self.readHistoryName })
        XCTAssertEqual(reads.count, 2, "requests: \(self.server.requestNames)")
        let expected = Api.functions.messages.readHistory(peer: .inputPeerUser(.init(userId: peer.id._internalGetInt64Value(), accessHash: 1)), maxId: 7).1.makeData()
        XCTAssertEqual(reads.last?.payload, expected)
    }

    /// A rejected push is not remembered as accepted. A second local read sends the same mark.
    func testAPushTheServerRejectedIsSentAgain() {
        let peer = self.seedUserChat(2003)
        for id in 1 ... 5 as ClosedRange<Int32> {
            self.fixture.storeMessage(peerId: peer, id: id, timestamp: self.baseDate + id, authorId: peer, text: "m\(id)")
        }
        self.fixture.seedReadState(peerId: peer, maxIncomingReadId: 5, maxOutgoingReadId: 0, maxKnownId: 5, count: 2)
        self.launchIdle()
        self.server.always(self.readHistoryName, { _ in
            return .result(Api.messages.AffectedMessages.affectedMessages(.init(pts: 100, ptsCount: 0)))
        })
        self.server.always(self.getHistoryName, { _ in
            return .result(StateSyncApi.messages([StateSyncApi.privateMessage(id: 5, peerUserId: 2003, fromUserId: 2003, date: Int32(clamping: Int64(self.baseDate) + 5))]))
        })
        let marker: Int32 = StateSyncFixture.useLeanSyncCore ? 0 : 1
        self.server.always(StateSyncRequestName.getPeerDialogs, { _ in
            return .result(StateSyncApi.peerDialogs(dialogs: [StateSyncApi.dialog(peer: StateSyncApi.peerUser(2003), topMessage: 5, readInboxMaxId: 5, readOutboxMaxId: marker, unreadCount: 0)], state: StateSyncApi.state(pts: 100, qts: 5, date: self.baseDate, seq: 10)))
        })
        self.syncDisposable = managedSynchronizePeerReadStates(network: self.network, postbox: self.fixture.postbox, stateManager: self.stateManager).start()

        // An empty Postbox slot alone cannot identify which read was processed.
        // Keep each request in flight until the scripted server has observed it.
        func read(_ attempt: Int, answer: ScriptedAnswer) -> Bool {
            self.server.on(self.readHistoryName, .hold)
            self.readInteractively(peer, upTo: 5)
            guard self.server.waitForRequest(self.readHistoryName, count: attempt) else {
                XCTFail("missing readHistory #\(attempt): \(self.server.requestNames)")
                return false
            }
            guard self.server.release(self.readHistoryName, with: answer) else {
                XCTFail("readHistory #\(attempt) was not pending")
                return false
            }
            if attempt == 1 && !StateSyncFixture.useLeanSyncCore {
                // The old path removes the rejected push before the validation commits.
                // Wait for its outgoing marker so the reply cannot overwrite the next seed.
                let key = PostboxViewKey.combinedReadState(peerId: peer, handleThreads: false)
                let applied = self.fixture.wait(self.fixture.postbox.combinedView(keys: [key])
                |> filter { view in
                    let state = (view.views[key] as? CombinedReadStateView)?.state
                    guard case let .idBased(_, outgoing, _, _, _)? = state?.states.first(where: { $0.0 == Namespaces.Message.Cloud })?.1 else {
                        return false
                    }
                    return outgoing == marker
                }
                |> map { _ in true })
                guard applied == true else {
                    XCTFail("validation did not commit its outgoing mark")
                    return false
                }
            }
            let synchronized = self.fixture.wait(self.fixture.postbox.synchronizePeerReadStatesView()
            |> filter { $0.operations[peer] == nil }
            |> map { _ in true })
            guard synchronized == true else {
                XCTFail("readHistory #\(attempt) did not settle")
                return false
            }
            self.drainOperationQueue()
            return true
        }

        guard read(1, answer: .error(code: 400, text: "MESSAGE_ID_INVALID")) else { return }
        XCTAssertEqual(self.readHistoryCount(), 1)

        self.fixture.seedReadState(peerId: peer, maxIncomingReadId: 5, maxOutgoingReadId: 0, maxKnownId: 6, count: 3)
        guard read(2, answer: .result(Api.messages.AffectedMessages.affectedMessages(.init(pts: 100, ptsCount: 0)))) else { return }

        XCTAssertEqual(self.readHistoryCount(), 2, "requests: \(self.server.requestNames)")
        let expected = Api.functions.messages.readHistory(peer: .inputPeerUser(.init(userId: peer.id._internalGetInt64Value(), accessHash: 1)), maxId: 5).1.makeData()
        XCTAssertEqual(self.server.requests.filter { $0.name == self.readHistoryName }.map(\.payload), [expected, expected])
    }

    // MARK: - Ledger and upstream's keep-and-push (R-2)

    /// A recorded push, then a validation that finds the server behind it (another device, or a push the server lost):
    /// the validation drops the recorded push from the ledger, keeps the local mark and queues a push (upstream 13.5's
    /// R-2, which replaced our retry), and that push sends the read mark again instead of skipping it as accepted.
    func testAValidationThatFindsTheServerBehindARecordedPushSendsItAgain() {
        let userId: Int64 = 2004
        let peer = self.seedUserChat(userId)
        for id in 1 ... 5 as ClosedRange<Int32> {
            self.fixture.storeMessage(peerId: peer, id: id, timestamp: self.baseDateOffset(by: Int64(id)), authorId: peer, text: "m\(id)")
        }
        self.fixture.seedReadState(peerId: peer, maxIncomingReadId: 5, maxOutgoingReadId: 0, maxKnownId: 5, count: 0)
        self.launchIdle()
        self.server.always(self.readHistoryName, { _ in
            return .result(Api.messages.AffectedMessages.affectedMessages(.init(pts: 100, ptsCount: 0)))
        })
        self.server.always(self.getHistoryName, { _ in
            return .result(StateSyncApi.messages([StateSyncApi.privateMessage(id: 5, peerUserId: userId, fromUserId: userId, date: Int32(clamping: Int64(self.baseDate) + 5))]))
        })
        // The server's read mark is at 3 with 2 unread: behind the local and the recorded mark of 5.
        self.server.always(StateSyncRequestName.getPeerDialogs, { _ in
            return .result(StateSyncApi.peerDialogs(dialogs: [StateSyncApi.dialog(peer: StateSyncApi.peerUser(userId), topMessage: 5, readInboxMaxId: 3, unreadCount: 2)], state: StateSyncApi.state(pts: 100, qts: 5, date: self.baseDate, seq: 10)))
        })
        let ledger = PeerReadStatePushLedger()
        let payload = PeerReadStatePushLedger.Payload(maxIncomingReadId: 5, markedUnread: false)
        ledger.record(peerId: peer, payload: payload, generation: ledger.generation(peerId: peer))

        XCTAssertTrue(self.runOnce(peer, push: true, validate: true, ledger: ledger), "keep-and-push completes the validation")
        XCTAssertEqual(self.readHistoryCount(), 0, "the recorded push is taken as accepted")
        XCTAssertNil(ledger.lastPush(peerId: peer), "the server is behind the recorded push")
        let queued = self.fixture.wait(self.fixture.postbox.synchronizePeerReadStatesView() |> map { $0.operations[peer] }) ?? nil
        if case .Push? = queued {
        } else {
            XCTFail("the kept local mark is queued as a push, found \(String(describing: queued))")
        }

        XCTAssertTrue(self.runOnce(peer, push: true, validate: false, ledger: ledger))
        XCTAssertEqual(self.readHistoryCount(), 1, "requests: \(self.server.requestNames)")
        XCTAssertEqual(ledger.lastPush(peerId: peer), payload)
    }

    /// Runs one read-state operation outside the manager; true when it completed, false when it asked to retry.
    private func runOnce(_ peer: PeerId, push: Bool, validate: Bool, ledger: PeerReadStatePushLedger) -> Bool {
        let done = DispatchSemaphore(value: 0)
        let completed = Atomic<Bool>(value: false)
        let disposable = synchronizePeerReadState(network: self.network, postbox: self.fixture.postbox, stateManager: self.stateManager, peerId: peer, push: push, validate: validate, ledger: ledger).start(error: { _ in
            done.signal()
        }, completed: {
            let _ = completed.swap(true)
            done.signal()
        })
        if done.wait(timeout: .now() + 10.0) == .timedOut {
            XCTFail("the operation did not finish")
        }
        disposable.dispose()
        self.drainOperationQueue()
        return completed.with { $0 }
    }
}
