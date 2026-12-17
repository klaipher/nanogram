import Foundation
import XCTest
import SwiftSignalKit
@testable import AnimatedStickerNode

/// One timer for all playing stickers (owner decision 2026-12-02): each tick takes the due stickers' frames on the
/// decode queue and sends them to the main thread in one block, then decodes the next ones. A sticker that stops has no
/// more frames and, with none playing, nothing wakes; in the background nothing ticks.
final class AnimatedStickerFrameDriverTests: XCTestCase {
    private let background = Notification.Name("AnimatedStickerFrameDriverTests.background")
    private let foreground = Notification.Name("AnimatedStickerFrameDriverTests.foreground")

    private final class Log {
        private let lock = NSLock()
        private var frames: [Int: Int] = [:]
        private var prepared: [Int: Int] = [:]
        private var batches = Set<ObjectIdentifier>()
        private var batchesHeld: [AnimationRenderHopBatch] = []
        private var unbatchedMainWork = 0
        private var mainWorkOffMain = 0

        func frame(_ id: Int) {
            self.lock.lock()
            self.frames[id, default: 0] += 1
            self.lock.unlock()
        }

        func prepare(_ id: Int) {
            self.lock.lock()
            self.prepared[id, default: 0] += 1
            self.lock.unlock()
        }

        func mainWork(batch: AnimationRenderHopBatch?) {
            self.lock.lock()
            if !Thread.isMainThread {
                self.mainWorkOffMain += 1
            }
            if let batch {
                if self.batches.insert(ObjectIdentifier(batch)).inserted {
                    // Kept alive so an identifier is never reused.
                    self.batchesHeld.append(batch)
                }
            } else {
                self.unbatchedMainWork += 1
            }
            self.lock.unlock()
        }

        var snapshot: (frames: [Int: Int], prepared: [Int: Int], batches: Int, unbatched: Int, offMain: Int) {
            self.lock.lock()
            defer {
                self.lock.unlock()
            }
            return (self.frames, self.prepared, self.batches.count, self.unbatchedMainWork, self.mainWorkOffMain)
        }
    }

    /// The timer clock: these tests are the old behaviour, which `AnimatedStickerClock.timer` keeps.
    private func makeDriver(queue: Queue, center: NotificationCenter) -> AnimatedStickerFrameDriver {
        return AnimatedStickerFrameDriver(queue: queue, didEnterBackground: self.background, willEnterForeground: self.foreground, notificationCenter: center, clock: { .timer })
    }

    private func add(_ driver: AnimatedStickerFrameDriver, queue: Queue, id: Int, framesPerSecond: Int, repeats: Bool = true, log: Log) -> AnimatedStickerFrameDriver.Playback {
        var playback: AnimatedStickerFrameDriver.Playback?
        queue.sync {
            playback = driver.add(framesPerSecond: framesPerSecond, repeats: repeats, takeFrame: {
                log.frame(id)
                return { batch in
                    log.mainWork(batch: batch)
                }
            }, prepareNextFrame: {
                log.prepare(id)
            })
        }
        guard let playback else {
            preconditionFailure("queue.sync ran the block")
        }
        return playback
    }

    private func spin(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
    }

    func testOneTickPerFrameTimeForAllStickersAndOneMainBlockEach() {
        let queue = Queue(name: "AnimatedStickerFrameDriverTests.ticks")
        let center = NotificationCenter()
        let driver = self.makeDriver(queue: queue, center: center)
        let log = Log()
        var playbacks: [AnimatedStickerFrameDriver.Playback] = []
        for id in 0 ..< 8 {
            playbacks.append(self.add(driver, queue: queue, id: id, framesPerSecond: 30, log: log))
            Thread.sleep(forTimeInterval: 0.011)
        }
        self.spin(1.0)
        // Stop the stickers, then let a tick already running on the queue finish (it takes a frame before it decodes the
        // next one), so the counters are read between ticks.
        playbacks.forEach { $0.invalidate() }
        queue.sync {}
        let snapshot = log.snapshot
        for id in 0 ..< 8 {
            XCTAssertEqual(Double(snapshot.frames[id] ?? 0), 30.0, accuracy: 6.0, "sticker \(id) keeps its 30 fps")
            XCTAssertEqual(snapshot.frames[id], snapshot.prepared[id], "each frame taken has its next one decoded")
        }
        // Eight stickers started at different moments: about 30 main-thread blocks a second, not 8 x 30.
        XCTAssertLessThanOrEqual(snapshot.batches, 45)
        XCTAssertGreaterThanOrEqual(snapshot.batches, 20)
        XCTAssertEqual(snapshot.unbatched, 0)
        XCTAssertEqual(snapshot.offMain, 0, "frames reach their renderers on the main thread")
    }

    func testAStoppedStickerGetsNoMoreFrames() {
        let queue = Queue(name: "AnimatedStickerFrameDriverTests.stop")
        let center = NotificationCenter()
        let driver = self.makeDriver(queue: queue, center: center)
        let log = Log()
        let first = self.add(driver, queue: queue, id: 1, framesPerSecond: 60, log: log)
        let second = self.add(driver, queue: queue, id: 2, framesPerSecond: 60, log: log)
        self.spin(0.3)
        first.invalidate()
        queue.sync {}
        let stoppedAt = log.snapshot.frames[1] ?? 0
        self.spin(0.3)
        XCTAssertEqual(log.snapshot.frames[1] ?? 0, stoppedAt, "no frame after invalidate")
        XCTAssertGreaterThan(log.snapshot.frames[2] ?? 0, stoppedAt, "the other one plays on")
        second.invalidate()
        queue.sync {}
        let total = log.snapshot.frames.values.reduce(0, +)
        self.spin(0.2)
        XCTAssertEqual(log.snapshot.frames.values.reduce(0, +), total, "nothing plays: nothing ticks")
    }

    // Review W1: a sticker node that goes before its queued play() block runs never invalidates the playback that block
    // registers (the block holds the node's playback holder, not the node). The driver must not be what keeps such a
    // playback, its frame queue and its decoder alive: a playback nobody holds gets no more frames, and with none left
    // the clock parks.
    func testAPlaybackNobodyHoldsGetsNoMoreFramesAndTheClockParks() {
        let queue = Queue(name: "AnimatedStickerFrameDriverTests.dropped")
        let center = NotificationCenter()
        let driver = self.makeDriver(queue: queue, center: center)
        let log = Log()
        var playback: AnimatedStickerFrameDriver.Playback? = self.add(driver, queue: queue, id: 1, framesPerSecond: 60, log: log)
        withExtendedLifetime(playback) {
            self.spin(0.2)
        }
        XCTAssertGreaterThan(log.snapshot.frames[1] ?? 0, 5)
        // Released without `invalidate`, as the holder of a node that is gone is.
        playback = nil
        queue.sync {}
        let droppedAt = log.snapshot
        self.spin(0.3)
        XCTAssertEqual(log.snapshot.frames[1] ?? 0, droppedAt.frames[1] ?? 0, "no frame taken for a playback nobody holds")
        XCTAssertEqual(log.snapshot.prepared[1] ?? 0, droppedAt.prepared[1] ?? 0, "and no next frame decoded")
        var isArmed = true
        queue.sync {
            isArmed = driver.isArmedForTesting
        }
        XCTAssertFalse(isArmed, "nothing plays: the clock is parked")
    }

    func testAFirstFrameOnlyPlaybackFiresOnce() {
        let queue = Queue(name: "AnimatedStickerFrameDriverTests.once")
        let center = NotificationCenter()
        let driver = self.makeDriver(queue: queue, center: center)
        let log = Log()
        let playback = self.add(driver, queue: queue, id: 1, framesPerSecond: 30, repeats: false, log: log)
        self.spin(0.4)
        XCTAssertEqual(log.snapshot.frames[1], 1)
        playback.invalidate()
    }

    func testNothingTicksInTheBackgroundAndPlaybackGoesOnAfter() {
        let queue = Queue(name: "AnimatedStickerFrameDriverTests.background")
        let center = NotificationCenter()
        let driver = self.makeDriver(queue: queue, center: center)
        let log = Log()
        let playback = self.add(driver, queue: queue, id: 1, framesPerSecond: 60, log: log)
        self.spin(0.2)
        center.post(name: self.background, object: nil)
        queue.sync {}
        let atBackground = log.snapshot.frames[1] ?? 0
        XCTAssertGreaterThan(atBackground, 5)
        self.spin(0.3)
        XCTAssertEqual(log.snapshot.frames[1] ?? 0, atBackground, "no frames decoded for nobody")
        let resumedAt = DispatchTime.now().uptimeNanoseconds
        center.post(name: self.foreground, object: nil)
        self.spin(0.3)
        queue.sync {}
        // Measured over the time that really passed: a loaded machine runs a 0.3 s spin for longer, and a timer that is
        // starved takes fewer frames, never more than the rate allows. A burst of the frames missed in the background
        // (0.5 s = 30 frames) would break the upper bound at once; playing on is the lower one.
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - resumedAt) / 1e9
        let resumed = Double((log.snapshot.frames[1] ?? 0) - atBackground)
        XCTAssertLessThanOrEqual(resumed, 60.0 * elapsed + 3.0, "no burst of missed frames: at most the 60 fps rate over the time that passed")
        XCTAssertGreaterThanOrEqual(resumed, 3.0, "playback goes on after the foreground")
        playback.invalidate()
    }

    func testTheRenderBatchRunsItsWorkOffMainAndItsCompletionsInOrderOnMain() {
        let queue = Queue(name: "AnimatedStickerFrameDriverTests.batch")
        let batch = AnimationRenderHopBatch()
        var order: [Int] = []
        var ranOnQueue = 0
        let lock = NSLock()
        for i in 0 ..< 5 {
            batch.add(queue: queue) {
                lock.lock()
                if queue.isCurrent() {
                    ranOnQueue += 1
                }
                lock.unlock()
                return {
                    XCTAssertTrue(Thread.isMainThread)
                    order.append(i)
                }
            }
        }
        self.spin(0.05)
        XCTAssertEqual(order, [], "nothing goes before the flush")
        batch.flush()
        self.spin(0.2)
        XCTAssertEqual(order, [0, 1, 2, 3, 4])
        XCTAssertEqual(ranOnQueue, 5)
    }
}
