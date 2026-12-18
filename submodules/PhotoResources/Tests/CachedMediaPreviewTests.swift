import Foundation
import XCTest
import CoreGraphics
import ImageIO
import Postbox
import SwiftSignalKit
@testable import PhotoResources

final class CachedMediaPreviewTests: XCTestCase {
    private func makeImage() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        self.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let context = try XCTUnwrap(CGContext(data: nil, width: 128, height: 96, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func render(_ preview: CachedMediaPreview, from url: URL) -> [String] {
        let done = expectation(description: "preview request completed")
        let paths = Atomic<[String]>(value: [])
        let request = preview.render(path: url.path).start(next: { result in
            guard case let .temporaryPath(path) = result else {
                return XCTFail("Unexpected cache event")
            }
            let _ = paths.modify { $0 + [path] }
        }, completed: {
            done.fulfill()
        })
        wait(for: [done], timeout: 5)
        request.dispose()
        let output = paths.with { $0 }
        self.addTeardownBlock {
            for path in output { try? FileManager.default.removeItem(atPath: path) }
        }
        return output
    }

    func testMissingAndInvalidBytesCompleteWithoutPublishingAFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let effects: [CachedMediaPreview] = [.scaledVideoFrame(CGSize(width: 40, height: 32)), .blurredWallpaper]
        for effect in effects {
            XCTAssertTrue(self.render(effect, from: url).isEmpty)
        }
        try Data([0xff, 0xd8]).write(to: url)
        for effect in effects {
            XCTAssertTrue(self.render(effect, from: url).isEmpty)
        }
    }

    func testInvalidTargetSizesCompleteWithoutAllocatingABitmap() throws {
        let url = try self.makeImage()
        for width in [CGFloat.zero, -1, .nan, .infinity, 1_000_000] {
            XCTAssertTrue(self.render(.scaledVideoFrame(CGSize(width: width, height: 32)), from: url).isEmpty)
        }
    }

    func testSuccessPublishesExactlyOneJPEGOfTheRequestedSize() throws {
        let url = try self.makeImage()
        let size = CGSize(width: 40, height: 32)
        let cases: [(CachedMediaPreview, CGSize)] = [(.scaledVideoFrame(size), size), (.blurredWallpaper, CGSize(width: 128, height: 96))]
        for (effect, expected) in cases {
            let paths = self.render(effect, from: url)
            XCTAssertEqual(paths.count, 1)
            let output = URL(fileURLWithPath: try XCTUnwrap(paths.first))
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.jpeg")
            let result = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(CGSize(width: result.width, height: result.height), expected)
        }
    }
}
