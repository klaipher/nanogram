import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// The nightly cleanup task asks Postbox to VACUUM through `optimizeStorageIfNeeded`. It used to run straight on
/// the Postbox queue, so pausing transactions (the app is about to be suspended) queued behind a running VACUUM and
/// the app could be suspended with the file locked. It now goes through the same gate as transactions.
final class PostboxStorageOptimizationGateTests: XCTestCase {
    private var fixture: PostboxFixture!

    override func setUp() {
        super.setUp()
        self.fixture = PostboxFixture(name: "PostboxStorageOptimizationGateTests")
    }

    override func tearDown() {
        self.fixture.close()
        self.fixture = nil
        super.tearDown()
    }

    private func setCanBeginTransactions(_ value: Bool) {
        let paused = DispatchSemaphore(value: 0)
        self.fixture.postbox.setCanBeginTransactions(value, afterTransactionIfRunning: {
            paused.signal()
        })
        XCTAssertEqual(paused.wait(timeout: .now() + 10.0), .success)
    }

    func testCheckWaitsWhileTransactionsArePausedAndRunsWhenTheyAreEnabled() {
        self.setCanBeginTransactions(false)

        let delivered = DispatchSemaphore(value: 0)
        let disposable = self.fixture.postbox.optimizeStorageIfNeeded().start(completed: {
            delivered.signal()
        })
        XCTAssertEqual(delivered.wait(timeout: .now() + 0.4), .timedOut, "a paused database must not start maintenance")

        self.setCanBeginTransactions(true)
        XCTAssertEqual(delivered.wait(timeout: .now() + 10.0), .success, "the queued check runs once transactions are enabled")
        disposable.dispose()
    }

    func testDisposedCheckNeverRuns() {
        self.setCanBeginTransactions(false)

        let ran = Atomic<Bool>(value: false)
        let disposable = self.fixture.postbox.optimizeStorageIfNeeded(shouldProceed: {
            let _ = ran.swap(true)
            return true
        }).start(completed: {
        })
        disposable.dispose()
        self.setCanBeginTransactions(true)

        // A round trip through the Postbox queue: the queued closure has run (and was cancelled) by now.
        XCTAssertNotNil(self.fixture.transaction({ _ in 0 }))
        XCTAssertFalse(ran.with { $0 })
    }

    func testInterruptingWithoutMaintenanceDoesNothing() {
        self.fixture.postbox.interruptMaintenance()
        XCTAssertNotNil(self.fixture.transaction({ _ in 0 }), "ordinary transactions are not affected")
    }

    /// 14 Dec 2026, 0xdead10cc: the transactions queued while writes were paused (each can be a chat-list refresh
    /// reading cold pages) used to run in one queue block, so a pause that came during the flush waited for all of them
    /// and the app was suspended inside one. The flush now runs one per queue turn: a pause enqueued from another
    /// thread while the first one runs stops the flush after it, and the rest runs, in order, once writes are enabled.
    func testAPauseFromAnotherThreadDuringTheFlushStopsAfterTheRunningTransaction() {
        self.setCanBeginTransactions(false)

        let postbox: Postbox = self.fixture.postbox
        let ran = Atomic<[Int]>(value: [])
        let firstStarted = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        var disposables: [Disposable] = []
        for index in 0 ..< 3 {
            disposables.append(postbox.transaction({ _ in
                let _ = ran.modify { $0 + [index] }
                if index == 0 {
                    firstStarted.signal()
                    let _ = releaseFirst.wait(timeout: .now() + 10.0)
                }
            }).start())
        }
        // All three are queued behind the pause (a round trip through the Postbox queue).
        self.fixture.queue.sync {
        }
        XCTAssertEqual(ran.with { $0 }, [])

        // Enable from another thread; the flush starts and blocks inside the first transaction.
        postbox.setCanBeginTransactions(true)
        XCTAssertEqual(firstStarted.wait(timeout: .now() + 10.0), .success)

        // The pause arrives from this thread as its own queue block behind the running transaction.
        let pausedAgain = DispatchSemaphore(value: 0)
        postbox.setCanBeginTransactions(false, afterTransactionIfRunning: {
            pausedAgain.signal()
        })
        releaseFirst.signal()
        XCTAssertEqual(pausedAgain.wait(timeout: .now() + 10.0), .success)
        self.fixture.queue.sync {
        }
        XCTAssertEqual(ran.with { $0 }, [0], "the pause stops the flush after the transaction that was running")

        self.setCanBeginTransactions(true)
        let finished = DispatchSemaphore(value: 0)
        disposables.append(postbox.transaction({ _ in 0 }).start(next: { _ in
            finished.signal()
        }))
        XCTAssertEqual(finished.wait(timeout: .now() + 10.0), .success)
        XCTAssertEqual(ran.with { $0 }, [0, 1, 2], "the rest runs in the order it was submitted, ahead of a later transaction")
        disposables.forEach { $0.dispose() }
    }
}
