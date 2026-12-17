import Foundation
import XCTest
import SwiftSignalKit
@testable import AnimatedStickerNode

/// Dropping frames of a sticker (half rate under power saving, a late tick, a slow display link): the sources that can move
/// on without decoding do, the ones whose frames depend on the one before decode every frame they pass, and a frame that
/// ends the loop always reaches the node.
final class AnimatedStickerFrameQueueSkipTests: XCTestCase {
    private final class CountingSource: AnimatedStickerFrameSource {
        let frameRate = 30
        let frameCount: Int
        let skipsWithoutDecoding: Bool
        private(set) var next = 0
        private(set) var decoded: [Int] = []
        private(set) var passed = 0
        /// The frames of `decoded` that were decoded to keep the decoder in step and not handed out.
        private(set) var decodedWithoutOutput: [Int] = []

        init(frameCount: Int, skipsWithoutDecoding: Bool) {
            self.frameCount = frameCount
            self.skipsWithoutDecoding = skipsWithoutDecoding
        }

        var frameIndex: Int {
            return self.next % self.frameCount
        }

        func takeFrame(draw: Bool) -> AnimatedStickerFrame? {
            let index = self.next % self.frameCount
            self.next += 1
            if !draw {
                self.passed += 1
                return nil
            }
            self.decoded.append(index)
            return AnimatedStickerFrame(data: Data(count: 4), type: .argb, width: 1, height: 1, bytesPerRow: 4, index: index, isLastFrame: index == self.frameCount - 1, totalFrames: self.frameCount)
        }

        @discardableResult
        func passFrame() -> AnimatedStickerFrame? {
            let index = self.next % self.frameCount
            self.next += 1
            self.decoded.append(index)
            self.decodedWithoutOutput.append(index)
            return nil
        }

        func skipToEnd() {
        }

        func skipToFrameIndex(_ index: Int) {
            self.next = index
        }
    }

    private let queue = Queue(name: "AnimatedStickerFrameQueueSkipTests")

    /// The queue object lives on its queue, as the node's does (it asserts so when it goes).
    private func make(_ source: CountingSource) -> QueueLocalObject<AnimatedStickerFrameQueue> {
        let queue = self.queue
        return QueueLocalObject(queue: queue, generate: {
            return AnimatedStickerFrameQueue(queue: queue, length: 1, source: source)
        })
    }

    func testASourceThatCanSkipDoesNotDecodeTheFramesItDrops() {
        let source = CountingSource(frameCount: 100, skipsWithoutDecoding: true)
        let frames = self.make(source)
        frames.syncWith { frames in
            // Nothing decoded ahead: three frames are passed, the next one is shown.
            frames.skipFrames(3)
            XCTAssertEqual(source.decoded, [], "no frame was decoded to be dropped")
            XCTAssertEqual(source.passed, 3)
            XCTAssertEqual(frames.take(draw: true)?.index, 3)
            XCTAssertEqual(source.decoded, [3])
        }
    }

    func testTheFrameDecodedAheadIsTheFirstToGoThenTheSourceIsPassedOn() {
        let source = CountingSource(frameCount: 100, skipsWithoutDecoding: true)
        let frames = self.make(source)
        frames.syncWith { frames in
            frames.generateFramesIfNeeded()
            XCTAssertEqual(source.decoded, [0])
            frames.skipFrames(3)
            XCTAssertEqual(source.decoded, [0], "only the one that was already decoded")
            XCTAssertEqual(source.passed, 2)
            XCTAssertEqual(frames.take(draw: true)?.index, 3)
        }
    }

    func testASourceWhoseFramesDependOnTheOneBeforeDecodesEveryFrameItPasses() {
        let source = CountingSource(frameCount: 100, skipsWithoutDecoding: false)
        let frames = self.make(source)
        frames.syncWith { frames in
            frames.skipFrames(3)
            XCTAssertEqual(source.decoded, [0, 1, 2])
            XCTAssertEqual(source.decodedWithoutOutput, [0, 1, 2], "decoded to keep the decoder in step, none handed out")
            XCTAssertEqual(source.passed, 0)
            XCTAssertEqual(frames.take(draw: true)?.index, 3)
        }
    }

    func testTheLoopsLastFrameIsDecodedForRealEvenWhenAMustDecodeSourceSkips() {
        let source = CountingSource(frameCount: 5, skipsWithoutDecoding: false)
        let frames = self.make(source)
        frames.syncWith { frames in
            frames.skipFrames(10)
            XCTAssertEqual(source.decodedWithoutOutput, [0, 1, 2, 3], "frames before the last one are decoded without output")
            XCTAssertEqual(source.decoded, [0, 1, 2, 3, 4], "the last one reaches the node")
            XCTAssertEqual(frames.take(draw: true)?.isLastFrame, true)
        }
    }

    func testTheFrameThatEndsTheLoopIsNeverDropped() {
        for skips in [true, false] {
            let source = CountingSource(frameCount: 10, skipsWithoutDecoding: skips)
            let frames = self.make(source)
            frames.syncWith { frames in
                source.skipToFrameIndex(7)
                frames.skipFrames(5)
                let frame = frames.take(draw: true)
                XCTAssertEqual(frame?.index, 9, "skips = \(skips): stops at the last frame")
                XCTAssertEqual(frame?.isLastFrame, true)
                // The frames that skip could not pass (3 of the 5) come after it, with the next skip (1): the next loop
                // goes on at the position it would have been at (7 + 1 + 5 + 1 = frame 4 of the next loop), not from its
                // first frame.
                frames.skipFrames(1)
                XCTAssertEqual(frames.take(draw: true)?.index, 4, "skips = \(skips)")
            }
        }
    }

    /// The speed at a halved rate across the loop boundary: a loop of any length takes exactly its length in content
    /// intervals (it was two more: the loop-ending frame was shown and nothing skipped after it).
    func testTheLoopBoundaryCostsNoTime() {
        for skips in [true, false] {
            for frameCount in [29, 30, 31, 60] {
                for divisor in [1, 2, 3] {
                    let source = CountingSource(frameCount: frameCount, skipsWithoutDecoding: skips)
                    let frames = self.make(source)
                    frames.syncWith { frames in
                        var loops = 0
                        var position = 0
                        var previous = -1
                        let ticks = 10 * frameCount / divisor
                        frames.generateFramesIfNeeded()
                        for tick in 1 ... ticks {
                            // The driver's tick: the frame decoded ahead, the divisor's own skip, the next frame decoded.
                            guard let frame = frames.take(draw: true) else {
                                return XCTFail("a frame")
                            }
                            position = loops * frameCount + frame.index
                            XCTAssertGreaterThan(position, previous, "never goes back")
                            previous = position
                            if frame.isLastFrame {
                                loops += 1
                            }
                            frames.skipFrames(divisor - 1)
                            frames.generateFramesIfNeeded()
                            // The tick's exact position is (tick - 1) * divisor; a loop-ending frame that stands in for a
                            // skipped one is up to divisor - 1 early, and the next tick makes it up: no drift over 10 loops.
                            XCTAssertLessThanOrEqual(abs(position - (tick - 1) * divisor), divisor - 1, "skips = \(skips), \(frameCount) frames, divisor \(divisor), tick \(tick)")
                        }
                    }
                }
            }
        }
    }

    /// A frame that ends the loop reaches the node whatever the stride.
    func testEveryLoopShowsItsEndingFrame() {
        for frameCount in [29, 30, 60] {
            let source = CountingSource(frameCount: frameCount, skipsWithoutDecoding: false)
            let frames = self.make(source)
            frames.syncWith { frames in
                var ended = 0
                frames.generateFramesIfNeeded()
                for _ in 0 ..< 10 * frameCount / 2 {
                    if frames.take(draw: true)?.isLastFrame == true {
                        ended += 1
                    }
                    frames.skipFrames(1)
                    frames.generateFramesIfNeeded()
                }
                XCTAssertGreaterThanOrEqual(ended, 9, "\(frameCount) frames")
            }
        }
    }

    /// The driver's tick for one sticker: what the schedule says is due, the catch-up skip, the frame, the divisor's skip.
    private func tick(schedule: inout AnimatedStickerFrameSchedule, frames: AnimatedStickerFrameQueue, divisor: Int, now: UInt64) {
        for due in schedule.takeDueFrames(now: now) {
            if due.repeats && due.advance > divisor {
                frames.skipFrames(due.advance - divisor)
            }
            let _ = frames.take(draw: true)
            frames.skipFrames(divisor - 1)
            frames.generateFramesIfNeeded()
        }
    }

    /// A 0.9 s hitch of the clock: a source that has to decode to skip decodes no more than the divisor's frames and one more in that tick
    /// (it decoded all 27 in one block on the shared decode queue), and the following ticks are normal ones.
    func testAHitchDoesNotMakeAMustDecodeSourceDecodeABurst() {
        for divisor in [1, 2] {
            let source = CountingSource(frameCount: 300, skipsWithoutDecoding: false)
            let frames = self.make(source)
            frames.syncWith { frames in
                var schedule = AnimatedStickerFrameSchedule()
                schedule.catchesUp = true
                let second: UInt64 = 1_000_000_000
                let start = 10 * second
                schedule.setRateDivisor(divisor, now: start)
                schedule.add(id: 1, framesPerSecond: 30, repeats: true, canCatchUp: source.skipsWithoutDecoding, now: start)
                frames.generateFramesIfNeeded()
                var now = start
                // Two seconds of 60 Hz ticks, then the hitch, then two more seconds.
                var maxPerTick = 0
                for step in 0 ..< 240 {
                    now += 16_666_667
                    if step == 120 {
                        now += 900_000_000
                    }
                    let before = source.decoded.count
                    self.tick(schedule: &schedule, frames: frames, divisor: divisor, now: now)
                    maxPerTick = max(maxPerTick, source.decoded.count - before)
                }
                XCTAssertLessThanOrEqual(maxPerTick, divisor + AnimatedStickerFrameSchedule.boundedExtra, "divisor \(divisor): at most the divisor's frames and one more decoded in any tick")
            }
        }
    }

    /// The same hitch for a source that passes frames for free still catches up, with nothing decoded for the dropped ones.
    func testAHitchStillCatchesUpAFreeToSkipSource() {
        let source = CountingSource(frameCount: 300, skipsWithoutDecoding: true)
        let frames = self.make(source)
        frames.syncWith { frames in
            var schedule = AnimatedStickerFrameSchedule()
            schedule.catchesUp = true
            let start: UInt64 = 10_000_000_000
            schedule.add(id: 1, framesPerSecond: 30, repeats: true, canCatchUp: true, now: start)
            frames.generateFramesIfNeeded()
            let before = source.decoded.count
            self.tick(schedule: &schedule, frames: frames, divisor: 1, now: start + 900_000_000)
            XCTAssertLessThanOrEqual(source.decoded.count - before, 2, "one shown, one decoded ahead")
            XCTAssertGreaterThanOrEqual(source.passed, 20, "the late frames were passed without decoding")
        }
    }
}
