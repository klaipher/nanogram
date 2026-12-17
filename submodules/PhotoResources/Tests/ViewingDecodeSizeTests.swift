import XCTest
import UIKit
import ImageIO
@testable import PhotoResources

final class ViewingDecodeSizeTests: XCTestCase {
    private func makeJPEG(width: Int, height: Int) throws -> CGImageSource {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    }

    // S3: a small grid tile decodes the pixels it covers, not the fixed 400.
    func testSmallTileDecodesFewerPixelsThanTheOldFixedSize() throws {
        let source = try makeJPEG(width: 2000, height: 1500)
        let maxPixelSize = mediaGridThumbnailMaxPixelSize(imageSource: source, drawingSize: CGSize(width: 60.0, height: 60.0), scale: 2.0)
        // Aspect-filled 60 pt square: 80 x 60 pt, 160 px on the long side at 2x.
        XCTAssertEqual(maxPixelSize, 160)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixelSize]
        let thumbnail = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary))
        XCTAssertEqual(max(thumbnail.width, thumbnail.height), 160)
        XCTAssertGreaterThanOrEqual(thumbnail.height, 120)
    }

    // S3: News expanded and VideoAd draw larger than 400 px; they keep the old cap.
    func testLargeDrawIsCappedAt400() throws {
        let source = try makeJPEG(width: 2000, height: 1500)
        XCTAssertEqual(mediaGridThumbnailMaxPixelSize(imageSource: source, drawingSize: CGSize(width: 390.0, height: 390.0), scale: 3.0), 400)
    }

    func testDegenerateDrawingSizeKeepsTheCap() throws {
        let source = try makeJPEG(width: 400, height: 300)
        XCTAssertEqual(mediaGridThumbnailMaxPixelSize(imageSource: source, drawingSize: .zero, scale: 2.0), 400)
    }

    // S-L6: a large web picture is decoded near the screen pixels it fills; the fitted rect still follows the source axes.
    func testWebFileDecodesNearDisplaySizeAndKeepsSourceSize() throws {
        let source = try makeJPEG(width: 4000, height: 3000)
        let decoded = try XCTUnwrap(webFileDisplayDecodedImage(imageSource: source, boundingSize: CGSize(width: 200.0, height: 150.0), scale: 2.0))
        XCTAssertEqual(decoded.sourceSize, CGSize(width: 4000.0, height: 3000.0))
        XCTAssertGreaterThanOrEqual(decoded.image.width, 400)
        XCTAssertGreaterThanOrEqual(decoded.image.height, 300)
        XCTAssertLessThan(decoded.image.width, 1000)
    }

    func testSmallWebFileIsDecodedAtItsFullSize() throws {
        let source = try makeJPEG(width: 300, height: 200)
        let decoded = try XCTUnwrap(webFileDisplayDecodedImage(imageSource: source, boundingSize: CGSize(width: 200.0, height: 150.0), scale: 2.0))
        XCTAssertEqual(decoded.image.width, 300)
        XCTAssertEqual(decoded.image.height, 200)
        XCTAssertEqual(decoded.sourceSize, CGSize(width: 300.0, height: 200.0))
    }
}
