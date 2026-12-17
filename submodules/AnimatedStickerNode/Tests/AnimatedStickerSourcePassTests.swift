import Foundation
import XCTest
import Compression
import SwiftSignalKit
@testable import AnimatedStickerNode

/// Passing frames of the real frame sources: the delta-coded cache decodes a frame it passes but does not copy it out, and
/// a video sticker passes frames for free once its cache holds the whole loop. Real sources and real cache data here.
final class AnimatedStickerSourcePassTests: XCTestCase {
    private let queue = Queue(name: "AnimatedStickerSourcePassTests")

    /// The bytes of an `AnimatedStickerCachedFrameSource` file: the header (rate, count, width, height, bytes per row), then
    /// every frame as its length and the LZFSE of its difference to the frame before.
    private func makeCachedStickerData(frameCount: Int, width: Int, height: Int) -> (data: Data, frames: [Data]) {
        let bytesPerRow = width * 4
        let frameLength = bytesPerRow * height
        var output = Data()
        for value in [30, frameCount, width, height, bytesPerRow] {
            var value = Int32(value)
            withUnsafeBytes(of: &value) { output.append(contentsOf: $0) }
        }
        var frames: [Data] = []
        var previous = [UInt8](repeating: 0, count: frameLength)
        var seed: UInt64 = 5
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: compression_encode_scratch_buffer_size(COMPRESSION_LZFSE), alignment: 16)
        defer {
            scratch.deallocate()
        }
        for _ in 0 ..< frameCount {
            var current = previous
            for i in 0 ..< frameLength where i % 7 == 0 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                current[i] = UInt8(truncatingIfNeeded: seed >> 33)
            }
            frames.append(Data(current))
            let delta = zip(current, previous).map { $0 ^ $1 }
            var compressed = [UInt8](repeating: 0, count: frameLength * 2)
            let compressedLength = compression_encode_buffer(&compressed, compressed.count, delta, delta.count, scratch, COMPRESSION_LZFSE)
            var length = Int32(compressedLength)
            withUnsafeBytes(of: &length) { output.append(contentsOf: $0) }
            output.append(contentsOf: compressed[0 ..< compressedLength])
            previous = current
        }
        return (output, frames)
    }

    func testPassingAFrameOfTheDeltaCacheKeepsTheDecoderInStepAndMakesNoOutput() {
        let (data, frames) = self.makeCachedStickerData(frameCount: 8, width: 8, height: 8)
        let queue = self.queue
        queue.sync {
            guard let passing = AnimatedStickerCachedFrameSource(queue: queue, data: data, complete: true, notifyUpdated: {}),
                  let taking = AnimatedStickerCachedFrameSource(queue: queue, data: data, complete: true, notifyUpdated: {}) else {
                return XCTFail("no source")
            }
            for index in 0 ..< 8 {
                let frame = taking.takeFrame(draw: true)
                XCTAssertEqual(frame?.data, frames[index], "the source decodes the frames it was given")
                if index < 5 {
                    passing.passFrame()
                    XCTAssertEqual(passing.frameIndex, index + 1)
                }
            }
            // After five passed frames the next one is the sixth, exactly as after five frames that were taken.
            let sixth = passing.takeFrame(draw: true)
            XCTAssertEqual(sixth?.index, 5)
            XCTAssertEqual(sixth?.data, frames[5])
            XCTAssertEqual(passing.takeFrame(draw: true)?.data, frames[6])
        }
    }

    func testAMustDecodeCachedStickerSkipsThroughTheQueueWithTheSameFramesAsDecodingThemAll() {
        let (data, frames) = self.makeCachedStickerData(frameCount: 12, width: 8, height: 8)
        let queue = self.queue
        queue.sync {
            guard let source = AnimatedStickerCachedFrameSource(queue: queue, data: data, complete: true, notifyUpdated: {}) else {
                return XCTFail("no source")
            }
            XCTAssertFalse(source.skipsWithoutDecoding)
            let frameQueue = AnimatedStickerFrameQueue(queue: queue, length: 1, source: source)
            frameQueue.skipFrames(4)
            XCTAssertEqual(source.frameIndex, 4)
            let frame = frameQueue.take(draw: true)
            XCTAssertEqual(frame?.index, 4)
            XCTAssertEqual(frame?.data, frames[4], "the delta chain survived the passed frames")
        }
    }

    /// The data of a cached sticker ends before the header's frame count says (a header that disagrees with its data): the
    /// frame that ends the data ends the loop, and a skip through the queue keeps it, so a one-shot or counted playback
    /// still completes.
    func testAPassThatReachesTheEndOfTheDataKeepsThatFrameAsTheLoopsLast() {
        var (data, frames) = self.makeCachedStickerData(frameCount: 6, width: 8, height: 8)
        // The header claims 20 frames; the file holds 6.
        var claimed = Int32(20)
        withUnsafeBytes(of: &claimed) { bytes in
            data.replaceSubrange(4 ..< 8, with: bytes)
        }
        let queue = self.queue
        queue.sync {
            guard let source = AnimatedStickerCachedFrameSource(queue: queue, data: data, complete: true, notifyUpdated: {}) else {
                return XCTFail("no source")
            }
            for _ in 0 ..< 5 {
                XCTAssertNil(source.passFrame())
            }
            let last = source.passFrame()
            XCTAssertEqual(last?.isLastFrame, true, "the sixth frame ends the data")
            XCTAssertEqual(last?.data, frames[5], "and it is made for real")
            XCTAssertEqual(source.frameIndex, 0, "the loop starts over")

            let frameQueue = AnimatedStickerFrameQueue(queue: queue, length: 1, source: source)
            frameQueue.skipFrames(10)
            let kept = frameQueue.take(draw: true)
            XCTAssertEqual(kept?.isLastFrame, true, "a skip over the end keeps the loop's last frame to be shown")
            XCTAssertEqual(kept?.data, frames[5])
        }
    }

    private func fixturePath(_ name: String, _ type: String) -> String? {
        let bundles = [Bundle(for: AnimatedStickerSourcePassTests.self), Bundle.main] + Bundle.allBundles
        return bundles.lazy.compactMap({ $0.path(forResource: name, ofType: type) }).first
    }

    func testAVideoStickerPassesFramesForFreeOnlyOnceItsCacheHoldsTheWholeLoop() throws {
        let path = try XCTUnwrap(self.fixturePath("sticker_vp9", "webm"))
        let prefix = NSTemporaryDirectory() + "/passtest-\(UUID().uuidString)"
        defer {
            let directory = (prefix as NSString).deletingLastPathComponent
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] where (directory + "/" + name).hasPrefix(prefix) {
                try? FileManager.default.removeItem(atPath: directory + "/" + name)
            }
        }
        let queue = self.queue
        var isFree = false
        var source: VideoStickerDirectFrameSource?
        queue.sync {
            source = VideoStickerDirectFrameSource(queue: queue, path: path, width: 64, height: 64, cachePathPrefix: prefix, unpremultiplyAlpha: false)
            XCTAssertNotNil(source)
            XCTAssertEqual(source?.skipsWithoutDecoding, false, "the first loop decodes")
        }
        // Each loop is read in full; the cache stores in the background, so give it a moment between loops.
        for _ in 0 ..< 40 where !isFree {
            queue.sync {
                guard let source else {
                    return
                }
                var count = 0
                while count < 2000, let _ = source.takeFrame(draw: true) {
                    count += 1
                    if source.frameCount > 0 && source.frameIndex == 0 {
                        break
                    }
                }
            }
            Thread.sleep(forTimeInterval: 0.25)
            queue.sync {
                isFree = source?.skipsWithoutDecoding ?? false
            }
        }
        XCTAssertTrue(isFree, "the cache became complete and the sticker passes frames for free")
        queue.sync {
            guard let source else {
                return
            }
            let opens = videoStickerReaderOpenCount.with { $0 }
            let before = source.frameIndex
            XCTAssertNil(source.takeFrame(draw: false))
            XCTAssertEqual(source.frameIndex, (before + 1) % max(1, source.frameCount))
            XCTAssertEqual(videoStickerReaderOpenCount.with { $0 }, opens, "passing a frame opened no decoder")
            XCTAssertNotNil(source.takeFrame(draw: true), "a frame is read from the cache after the passed one")
        }
        // The source goes on its own queue, as its deinit asserts.
        queue.sync {
            source = nil
        }
    }
}
