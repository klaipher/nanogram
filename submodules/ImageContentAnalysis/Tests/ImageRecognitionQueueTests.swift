import Foundation
import XCTest
@testable import ImageContentAnalysis

/// The gallery's text recognition, one at a time and cancellable before it starts (`ImageRecognitionQueue`).
final class ImageRecognitionQueueTests: XCTestCase {
    func testWorkRuns() {
        let queue = ImageRecognitionQueue(queue: DispatchQueue(label: "test"))
        let ran = expectation(description: "ran")
        let _ = queue.enqueue { isCancelled in
            XCTAssertFalse(isCancelled())
            ran.fulfill()
        }
        wait(for: [ran], timeout: 2.0)
    }

    /// A photo swiped past before its turn: its recognition never starts.
    func testWorkCancelledBeforeItsTurnNeverRuns() {
        let dispatchQueue = DispatchQueue(label: "test")
        let queue = ImageRecognitionQueue(queue: dispatchQueue)
        let gate = DispatchSemaphore(value: 0)
        let _ = queue.enqueue { _ in
            gate.wait()
        }
        var ranCancelled = false
        let cancel = queue.enqueue { _ in
            ranCancelled = true
        }
        cancel()
        gate.signal()
        dispatchQueue.sync {}
        XCTAssertFalse(ranCancelled)
    }

    /// A recognition cancelled while it runs sees it (and keeps its result out of the cache).
    func testRunningWorkSeesItsCancellation() {
        let queue = ImageRecognitionQueue(queue: DispatchQueue(label: "test"))
        let started = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let finished = expectation(description: "finished")
        var sawCancellation = false
        let cancel = queue.enqueue { isCancelled in
            started.signal()
            proceed.wait()
            sawCancellation = isCancelled()
            finished.fulfill()
        }
        started.wait()
        cancel()
        proceed.signal()
        wait(for: [finished], timeout: 2.0)
        XCTAssertTrue(sawCancellation)
    }

    /// Never two at once: twenty photos queued run one after another, on one thread at a time.
    func testWorkRunsOneAtATime() {
        let queue = ImageRecognitionQueue(queue: DispatchQueue(label: "test"))
        let lock = NSLock()
        var running = 0
        var maximum = 0
        let done = expectation(description: "done")
        done.expectedFulfillmentCount = 20
        for _ in 0 ..< 20 {
            let _ = queue.enqueue { _ in
                lock.lock()
                running += 1
                maximum = max(maximum, running)
                lock.unlock()
                Thread.sleep(forTimeInterval: 0.002)
                lock.lock()
                running -= 1
                lock.unlock()
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 5.0)
        XCTAssertEqual(maximum, 1)
    }
}
