import XCTest
import AVFoundation
import QuartzCore
@testable import ImmediateVideoRendering

final class ImmediateVideoRendererTests: XCTestCase {
    private func makeFrame() throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 32, 32, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer), kCVReturnSuccess)
        let pixels = try XCTUnwrap(buffer)
        let format = try CMVideoFormatDescription(imageBuffer: pixels)
        return try CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 15), presentationTimeStamp: .zero, decodeTimeStamp: .invalid))
    }

    func testImmediateDisplayKeepsTimingAndDoesNotMutateTheDecoderFrame() throws {
        let original = try self.makeFrame()
        let copy = try XCTUnwrap(ImmediateVideoRenderer.immediateCopy(try CMSampleBuffer(copying: original)))
        XCTAssertEqual(copy.presentationTimeStamp, original.presentationTimeStamp)
        XCTAssertEqual(copy.duration, original.duration)
        XCTAssertEqual(copy.sampleAttachments.first?[.displayImmediately] as? Bool, true)
        XCTAssertNotEqual(original.sampleAttachments.first?[.displayImmediately] as? Bool, true)
        try original.invalidate()
        XCTAssertNil(ImmediateVideoRenderer.immediateCopy(original))
    }

    @MainActor
    func testBothPathsResumeAfterFlushAndReleaseTheLayer() async throws {
        for useReceiver in [false, true] {
            weak var retained: AVSampleBufferDisplayLayer?
            try autoreleasepool {
                let layer = AVSampleBufferDisplayLayer()
                retained = layer
                let sink = ImmediateVideoRenderer(renderer: layer.sampleBufferRenderer, useReceiver: useReceiver)
                XCTAssertTrue(sink.enqueue(try self.makeFrame()))
                let pixels = try XCTUnwrap(self.makeFrame().imageBuffer)
                sink.flush()
                XCTAssertTrue(sink.enqueue(pixels))
                sink.flush()
                XCTAssertTrue(sink.enqueue(try self.makeFrame()))
            }
            CATransaction.flush()
            for _ in 0 ..< 100 {
                if retained == nil { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertNil(retained)
        }
    }
}
