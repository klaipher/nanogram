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
            if let sample = state.render(at: 10.0 + Double(n) / 30.0) {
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
}
