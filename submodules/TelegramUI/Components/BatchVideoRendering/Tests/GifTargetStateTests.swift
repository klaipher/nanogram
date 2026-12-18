import XCTest
import CoreMedia
import CoreVideo
@testable import BatchVideoRendering

/// The samples a GIF tile shows: decoded frames may be dropped when they are late, compressed ones (MPEG-4 Part 2, decoded
/// by the display layer, each depending on the ones before it) may not.
final class GifTargetStateTests: XCTestCase {
    private func timing(_ index: Int, fps: Double) -> CMSampleTimingInfo {
        let duration = CMTime(seconds: 1.0 / fps, preferredTimescale: 600_000)
        return CMSampleTimingInfo(duration: duration, presentationTimeStamp: CMTime(seconds: Double(index) / fps, preferredTimescale: 600_000), decodeTimeStamp: .invalid)
    }
    
    private func decodedSample(_ index: Int, fps: Double) throws -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32BGRA, nil, &pixelBuffer), kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixelBuffer)
        var format: CMVideoFormatDescription?
        XCTAssertEqual(CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format), 0)
        var timing = self.timing(index, fps: fps)
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: try XCTUnwrap(format), sampleTiming: &timing, sampleBufferOut: &sample), 0)
        return try XCTUnwrap(sample)
    }
    
    private func compressedSample(_ index: Int, fps: Double) throws -> CMSampleBuffer {
        var format: CMVideoFormatDescription?
        XCTAssertEqual(CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_MPEG4Video, width: 16, height: 16, extensions: nil, formatDescriptionOut: &format), 0)
        var block: CMBlockBuffer?
        XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: 8, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: 8, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block), kCMBlockBufferNoErr)
        let data = try XCTUnwrap(block)
        XCTAssertEqual(CMBlockBufferFillDataBytes(with: 0, blockBuffer: data, offsetIntoDestination: 0, dataLength: 8), kCMBlockBufferNoErr)
        var timing = self.timing(index, fps: fps)
        var size = 8
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: data, formatDescription: try XCTUnwrap(format), sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample), 0)
        return try XCTUnwrap(sample)
    }
    
    /// 60 fps frames on callbacks 1/30 s apart, two frames ready; returns the pts of what is shown.
    private func shownPts(passthrough: Bool) throws -> [Double] {
        let state = BatchVideoRenderingContext.TargetState()
        var next = 0
        var shown: [Double] = []
        for n in 0 ..< 60 {
            while state.sampleBuffers.count < 3 {
                let sample: CMSampleBuffer
                if passthrough {
                    sample = try self.compressedSample(next, fps: 60.0)
                } else {
                    sample = try self.decodedSample(next, fps: 60.0)
                }
                state.addSampleBuffers(sampleBuffers: [sample])
                next += 1
            }
            if let sample = state.render(at: 10.0 + Double(n) / 30.0, linkInterval: 1.0 / 30.0) {
                shown.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
            }
        }
        return shown
    }
    
    func testDecodedFramesThatAreLateAreDropped() throws {
        let shown = try self.shownPts(passthrough: false)
        // Every callback finds two frames due: one is shown, one dropped (30 shown frames per second of 60 fps content).
        XCTAssertGreaterThan(shown.count, 50)
        XCTAssertEqual(shown.last ?? 0.0, 59.0 / 30.0, accuracy: 0.1, "speed kept: the content is where the time is")
    }
    
    func testCompressedSamplesAreAllShownInOrder() throws {
        let shown = try self.shownPts(passthrough: true)
        XCTAssertGreaterThan(shown.count, 50)
        for (i, pts) in shown.enumerated() {
            XCTAssertEqual(pts, Double(i) / 60.0, accuracy: 1e-4, "frame \(i): none skipped")
        }
    }
    
    /// A 30 fps clip with real decoded samples on a link of `linkRate` Hz. `shiftOf(tick)` is added to the tick's time: the
    /// target timestamp is within a fraction of a millisecond, the time a decode completion runs at 8 +- 4 ms after it.
    /// Returns how many ticks showed nothing after the first frame (held) and how many frames were dropped.
    private func heldAndDropped(linkRate: Double, shiftOf: (Int) -> Double) throws -> (held: Int, dropped: Int, shown: Int) {
        let state = BatchVideoRenderingContext.TargetState()
        var next = 0
        var held = 0
        var dropped = 0
        var shown = 0
        var lastShownIndex = -1
        var started = false
        for n in 0 ..< 600 {
            let tick = 100.0 + Double(n) / linkRate + shiftOf(n)
            if let sample = state.render(at: tick, linkInterval: 1.0 / linkRate) {
                let index = Int((CMSampleBufferGetPresentationTimeStamp(sample).seconds * 30.0).rounded())
                if lastShownIndex >= 0 {
                    dropped += index - lastShownIndex - 1
                }
                lastShownIndex = index
                shown += 1
                started = true
            } else if started && linkRate == 30.0 {
                held += 1
            }
            // The decode refills the buffer after the tick, as `BatchVideoRenderingContext` does.
            while state.sampleBuffers.count < 2 {
                state.addSampleBuffers(sampleBuffers: [try self.decodedSample(next, fps: 30.0)])
                next += 1
            }
        }
        return (held, dropped, shown)
    }
    
    private struct Jitter {
        var seed: UInt64 = 11
        mutating func next(_ range: ClosedRange<Double>) -> Double {
            self.seed = self.seed &* 6364136223846793005 &+ 1442695040888963407
            return range.lowerBound + (range.upperBound - range.lowerBound) * Double(self.seed >> 33) / Double(1 << 31)
        }
    }
    
    func testThirtyFpsOnAThirtyHertzLinkHoldsAndDropsNothingAtTheTargetTimestamp() throws {
        var jitter = Jitter()
        let result = try self.heldAndDropped(linkRate: 30.0, shiftOf: { _ in jitter.next(-0.0005 ... 0.0005) })
        XCTAssertEqual(result.held, 0)
        XCTAssertEqual(result.dropped, 0)
        XCTAssertGreaterThanOrEqual(result.shown, 598, "every tick after the first shows a frame")
    }
    
    func testThirtyFpsOnAThirtyHertzLinkSurvivesALateRunOfTheTick() throws {
        // Even when the time the tick is judged on is 8 +- 4 ms late (the old decode-completion time), a frame is not
        // held for a refresh: the tolerance is a share of the link interval.
        var jitter = Jitter()
        let result = try self.heldAndDropped(linkRate: 30.0, shiftOf: { _ in 0.008 + jitter.next(-0.004 ... 0.004) })
        XCTAssertEqual(result.held, 0)
        XCTAssertEqual(result.dropped, 0)
    }
    
    func testThirtyFpsOnASixtyHertzLinkDropsNothing() throws {
        var jitter = Jitter()
        let result = try self.heldAndDropped(linkRate: 60.0, shiftOf: { _ in jitter.next(-0.0005 ... 0.0005) })
        XCTAssertEqual(result.dropped, 0)
        XCTAssertEqual(Double(result.shown), 300.0, accuracy: 2.0, "every other refresh shows a new frame")
    }
    
    func testToleranceIsAShareOfTheLinkInterval() {
        XCTAssertEqual(GifPlaybackTimeline.tolerance(linkInterval: 1.0 / 30.0), 0.4 / 30.0, accuracy: 1e-9)
        XCTAssertEqual(GifPlaybackTimeline.tolerance(linkInterval: 1.0 / 120.0), 0.4 / 120.0, accuracy: 1e-9)
        XCTAssertEqual(GifPlaybackTimeline.tolerance(linkInterval: .nan), GifPlaybackTimeline.tolerance)
        XCTAssertEqual(GifPlaybackTimeline.tolerance(linkInterval: 0.0), GifPlaybackTimeline.tolerance)
    }

    func testWaitingTileRequestsNeitherTicksNorRefillsUntilItsReaderExists() {
        let state = BatchVideoRenderingContext.TargetState()
        XCTAssertFalse(state.needsDisplayLink(hasReader: false))
        XCTAssertEqual(state.refillCount(hasReader: false), 0)
        XCTAssertTrue(state.needsDisplayLink(hasReader: true))
        XCTAssertEqual(state.refillCount(hasReader: true), 2)
    }

    func testFailedReaderDrainsRemainingFramesWithoutRefillingThenStops() throws {
        for passthrough in [false, true] {
            let state = BatchVideoRenderingContext.TargetState()
            let sample = try passthrough ? self.compressedSample(0, fps: 30) : self.decodedSample(0, fps: 30)
            state.addSampleBuffers(sampleBuffers: [sample])
            XCTAssertEqual(state.refillCount(hasReader: true), 1)
            XCTAssertTrue(state.needsDisplayLink(hasReader: false))
            XCTAssertEqual(state.refillCount(hasReader: false), 0)
            XCTAssertTrue(state.render(at: 1, linkInterval: 1.0 / 30.0) === sample)
            XCTAssertFalse(state.needsDisplayLink(hasReader: false))
            XCTAssertEqual(state.refillCount(hasReader: false), 0)
        }
    }

    func testReleasedHandleDropsQueuedFramesBeforeAsyncRemovalEvenWhenTileIsReused() throws {
        final class Tile: BatchVideoRenderingContext.Target {
            func setSampleBuffer(sampleBuffer: CMSampleBuffer) {
            }
        }
        let tile = Tile()
        var previous: BatchVideoRenderingContext.TargetHandle? = .init(target: tile, onRemove: {})
        weak let oldState = previous?.state
        oldState?.addSampleBuffers(sampleBuffers: [try self.decodedSample(0, fps: 30)])
        XCTAssertEqual(oldState?.sampleBuffers.count, 1)
        previous = nil
        let next = BatchVideoRenderingContext.TargetHandle(target: tile, onRemove: {})
        XCTAssertNil(oldState)
        XCTAssertTrue(next.state.sampleBuffers.isEmpty)
        XCTAssertTrue(next.target === tile)
    }
}
