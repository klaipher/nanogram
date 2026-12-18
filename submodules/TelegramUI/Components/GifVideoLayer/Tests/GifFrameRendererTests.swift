import XCTest
import AVFoundation
@testable import GifVideoLayer

final class GifFrameRendererTests: XCTestCase {
    private func makeFrame() throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 32, 32, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer), kCVReturnSuccess)
        let pixels = try XCTUnwrap(buffer)
        let format = try CMVideoFormatDescription(imageBuffer: pixels)
        return try CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 15), presentationTimeStamp: .zero, decodeTimeStamp: .invalid))
    }

    func testImmediateDisplayKeepsTimingAndDoesNotMutateTheDecoderFrame() throws {
        let original = try self.makeFrame()
        let copy = try XCTUnwrap(GifFrameRenderer.immediateCopy(original))
        XCTAssertEqual(copy.presentationTimeStamp, original.presentationTimeStamp)
        XCTAssertEqual(copy.duration, original.duration)
        XCTAssertEqual(copy.sampleAttachments.first?[.displayImmediately] as? Bool, true)
        XCTAssertNotEqual(original.sampleAttachments.first?[.displayImmediately] as? Bool, true)
        try original.invalidate()
        XCTAssertNil(GifFrameRenderer.immediateCopy(original))
    }

    func testBothPathsResumeAfterFlushAndReleaseTheLayer() throws {
        for useReceiver in [false, true] {
            weak var retained: AVSampleBufferDisplayLayer?
            try autoreleasepool {
                let layer = AVSampleBufferDisplayLayer()
                retained = layer
                let sink = GifFrameRenderer(renderer: layer.sampleBufferRenderer, useReceiver: useReceiver)
                let frame = try self.makeFrame()
                XCTAssertTrue(sink.enqueue(frame))
                sink.flush()
                XCTAssertTrue(sink.enqueue(frame))
            }
            XCTAssertNil(retained)
        }
    }
}
