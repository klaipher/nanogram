import Foundation
import XCTest
import ImageIO
import CoreGraphics
@testable import PhotoResources

final class MediaPreviewTests: XCTestCase {
    func testOrientedPhotoHasBoundedPreviewAndPreservesDisplaySize() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
        let context = try XCTUnwrap(CGContext(data: nil, width: 2400, height: 1600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let preview = try XCTUnwrap(mediaPhotoPreview(path: file.path))
        XCTAssertEqual(preview.originalSize, CGSize(width: 1600, height: 2400))
        XCTAssertEqual(preview.image.height, 320)
        XCTAssertEqual(Double(preview.image.width), 213.0, accuracy: 1.0)
    }

    func testMissingPhotoDoesNotProduceAThumbnail() {
        XCTAssertNil(mediaPhotoPreview(path: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path))
    }
}
