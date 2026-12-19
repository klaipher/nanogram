import CoreVideo
import Foundation
import XCTest
@testable import MediaEditorScreen

final class StickerCutoutOutlineTests: XCTestCase {
    func testRejectedComponentsCanBeFollowedByAFullMask() throws {
        var created: CVPixelBuffer?
        let result = CVPixelBufferCreate(kCFAllocatorDefault, 8, 8, kCVPixelFormatType_OneComponent8, nil, &created)
        XCTAssertEqual(result, kCVReturnSuccess)
        let buffer = try XCTUnwrap(created)

        func fill(whitePixels: Int) throws {
            guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
                XCTFail("Could not lock the reused mask for writing")
                return
            }
            defer {
                XCTAssertEqual(CVPixelBufferUnlockBaseAddress(buffer, []), kCVReturnSuccess)
            }
            let address = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0 ..< 8 {
                for x in 0 ..< 8 {
                    let value: UInt8 = y * 8 + x < whitePixels ? 255 : 0
                    address.storeBytes(of: value, toByteOffset: y * stride + x, as: UInt8.self)
                }
            }
        }

        for count in [0, 1, 60] {
            try fill(whitePixels: count)
            XCTAssertTrue(findEdgePoints(in: buffer).isEmpty)
        }
        try fill(whitePixels: 64)
        let points = findEdgePoints(in: buffer)
        XCTAssertEqual(points.count, 28)
        XCTAssertTrue(points.allSatisfy { $0.x == 0 || $0.y == 0 || $0.x == 7 || $0.y == 7 })
        XCTAssertEqual(findEdgePoints(in: buffer), points)
    }
}
