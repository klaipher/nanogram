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
            XCTAssertEqual(source.passed, 0)
            XCTAssertEqual(frames.take(draw: true)?.index, 3)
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
                // The loop ended: nothing is skipped after it, so the next loop starts at its first frame.
                frames.skipFrames(1)
                XCTAssertEqual(frames.take(draw: true)?.index, 0)
            }
        }
    }
}
