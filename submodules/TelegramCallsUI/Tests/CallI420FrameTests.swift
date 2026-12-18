import CoreVideo
import Foundation
import TelegramVoip
import XCTest
@testable import TelegramCallsUI

final class CallI420FrameTests: XCTestCase {
    private func buffer(width: Int = 4, height: Int = 4, y: Int = 16, strideY: Int = 4, u: Int = 4, strideU: Int = 2, v: Int = 4, strideV: Int = 2) throws -> OngoingGroupCallContext.VideoFrameData.I420Buffer {
        let frame = OngoingGroupCallContext.VideoFrameData(
            i420Width: width, height: height,
            y: Data(repeating: 91, count: y), strideY: strideY,
            u: Data(repeating: 32, count: u), strideU: strideU,
            v: Data(repeating: 203, count: v), strideV: strideV,
            rotation: 0
        )
        guard case let .i420(buffer) = frame.buffer else { throw CocoaError(.coderInvalidValue) }
        return buffer
    }

    func testTruncatedOrOverlappingRowsAreRejectedBeforeConversion() throws {
        for input in try [
            self.buffer(y: 15), self.buffer(u: 3), self.buffer(v: 3),
            self.buffer(strideY: 3), self.buffer(strideU: 1), self.buffer(strideV: -1),
            self.buffer(width: 0), self.buffer(height: 0),
            self.buffer(width: Int.max), self.buffer(strideY: Int.max),
            self.buffer(width: 3, height: 3, u: 2)
        ] {
            XCTAssertNil(CallI420Frame(input))
        }
    }

    func testOddDimensionsAndFinalRowWithoutPadding() throws {
        let input = try self.buffer(width: 3, height: 3, y: 13, strideY: 5, u: 6, strideU: 4, v: 5, strideV: 3)
        XCTAssertNotNil(CallI420Frame(input))
        XCTAssertNil(CallI420Frame(try self.buffer(width: 3, height: 3, y: 12, strideY: 5)))
    }

    func testPoolKeepsTheUVOrderAndRecoversWhenFramesAreReleased() throws {
        let pool = CallVideoBufferPool()
        let frame = try XCTUnwrap(CallI420Frame(self.buffer()))
        var retained = try (0 ..< 5).map { _ in try XCTUnwrap(pool.convert(frame)) }
        XCTAssertNil(pool.convert(frame))
        let pixels = retained.removeLast()
        retained.removeAll()
        XCTAssertNotNil(pool.convert(frame))
        XCTAssertEqual(CVPixelBufferLockBaseAddress(pixels, .readOnly), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let y = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(pixels, 0))
        let uv = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(pixels, 1))
        XCTAssertEqual(y.load(as: UInt8.self), 91)
        XCTAssertEqual(uv.load(as: UInt8.self), 32)
        XCTAssertEqual(uv.load(fromByteOffset: 1, as: UInt8.self), 203)
        let resized = try XCTUnwrap(CallI420Frame(self.buffer(width: 2, height: 2)))
        let smaller = try XCTUnwrap(pool.convert(resized))
        XCTAssertEqual(CVPixelBufferGetWidth(smaller), 2)
        XCTAssertFalse(resized.copy(to: pixels))
    }
}
