import Foundation
import UIKit
import XCTest
import AnimationCache
@testable import DCTMultiAnimationRendererImpl

// r1215 device build 202612170103: the 64x64 frames' 16 384 byte buffers (exactly one 16 KB page, page aligned) stayed
// alive after their images were freed, their data providers held +2 by Core Animation (~2960 of ~2976 made); frames of
// every other size (112x112, 96x96, 160x160: page aligned, not a whole number of pages) were released. The simulator
// does not reproduce the hold, so these pin what the fix relies on: no frame image's buffer is a whole number of pages,
// sizes that never were keep their rows, and the pixels shown do not change.
final class FrameBufferPageLengthTests: XCTestCase {
    private let pageSize = Int(getpagesize())

    private func rgbaFrame(side: Int, bytesPerRow: Int? = nil) -> (AnimationCacheItemFrame, Data) {
        let rowBytes = bytesPerRow ?? side * 4
        var data = Data(count: rowBytes * side)
        for y in 0 ..< side {
            for x in 0 ..< side {
                let offset = y * rowBytes + x * 4
                // Premultiplied BGRA: colour never above alpha.
                let alpha = UInt8(truncatingIfNeeded: 64 + (x * 3 + y * 5) % 192)
                data[offset + 0] = alpha / 2
                data[offset + 1] = UInt8(truncatingIfNeeded: (x + y) % Int(alpha))
                data[offset + 2] = alpha / 3
                data[offset + 3] = alpha
            }
        }
        return (AnimationCacheItemFrame(format: .rgba(data: data, width: side, height: side, bytesPerRow: rowBytes), duration: 1.0 / 30.0), data)
    }

    private func bgraBytes(_ image: CGImage) -> [UInt8] {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
                return
            }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }

    // The cache frame's bytes as an image with the frame image's colour space and layout flags, read back the same way.
    private func referenceBytes(_ data: Data, side: Int, bytesPerRow: Int, like image: CGImage) -> [UInt8]? {
        guard let provider = CGDataProvider(data: data as CFData), let space = image.colorSpace, let reference = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow, space: space, bitmapInfo: image.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            return nil
        }
        return self.bgraBytes(reference)
    }

    private func assertNotWholePages(_ image: CGImage, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let length = image.bytesPerRow * image.height
        XCTAssertNotEqual(length % self.pageSize, 0, "\(label): the image's buffer is \(length) bytes, \(length / self.pageSize) whole pages", file: file, line: line)
    }

    func testPageIsSixteenKilobytes() {
        // The arithmetic below assumes the arm64 page; a 4 KB page would make other sizes whole pages.
        XCTAssertEqual(self.pageSize, 16384)
    }

    // The leaking size on device: 64x64, 256 bytes a row, 16 384 bytes.
    func testA64PixelFrameIsNotOnePage() throws {
        let (source, data) = self.rgbaFrame(side: 64)
        let frame = try XCTUnwrap(ItemAnimationContext.Frame(frame: source))
        let image = try XCTUnwrap(frame.contentsAsImage?.cgImage)
        self.assertNotWholePages(image, "64x64")
        XCTAssertEqual(image.bytesPerRow % 64, 0, "rows keep the 64 byte alignment")
        XCTAssertEqual(image.width, 64)
        XCTAssertEqual(image.height, 64)
        // The same pixels as the cache frame.
        XCTAssertEqual(self.bgraBytes(image), try XCTUnwrap(self.referenceBytes(data, side: 64, bytesPerRow: 256, like: image)))
    }

    // 128x128 is four pages: the same shape, not seen piling up on device but covered by the same rule.
    func testA128PixelFrameIsNotWholePages() throws {
        let (source, data) = self.rgbaFrame(side: 128)
        let frame = try XCTUnwrap(ItemAnimationContext.Frame(frame: source))
        let image = try XCTUnwrap(frame.contentsAsImage?.cgImage)
        self.assertNotWholePages(image, "128x128")
        XCTAssertEqual(self.bgraBytes(image), try XCTUnwrap(self.referenceBytes(data, side: 128, bytesPerRow: 512, like: image)))
    }

    // A cache frame with padded rows of its own keeps its pixels.
    func testAPaddedSourceRowIsCopiedRowByRow() throws {
        let (source, _) = self.rgbaFrame(side: 64, bytesPerRow: 256)
        let (padded, _) = self.rgbaFrame(side: 64, bytesPerRow: 320)
        let expected = self.bgraBytes(try XCTUnwrap(ItemAnimationContext.Frame(frame: source)?.contentsAsImage?.cgImage))
        let image = try XCTUnwrap(ItemAnimationContext.Frame(frame: padded)?.contentsAsImage?.cgImage)
        XCTAssertEqual(image.bytesPerRow, 320, "already not whole pages: the cache's rows are kept")
        XCTAssertEqual(self.bgraBytes(image), expected)
    }

    // Sizes that never were whole pages are made exactly as before.
    func testOtherSizesKeepTheirRows() throws {
        for side in [20, 48, 72, 80, 96, 100, 112, 160] {
            let (source, _) = self.rgbaFrame(side: side)
            let image = try XCTUnwrap(ItemAnimationContext.Frame(frame: source)?.contentsAsImage?.cgImage)
            XCTAssertEqual(image.bytesPerRow, side * 4, "\(side)x\(side)")
        }
    }

    // A masked target (contentsSwizzle "AAAA") shown a YUVA frame gets an image made from it: not whole pages either.
    func testTheImageFromAYuvaFrameIsNotOnePage() throws {
        let side = 64
        let luma = Data(repeating: 100, count: side * side)
        let alpha = Data(repeating: 200, count: side * side)
        let chroma = Data(repeating: 128, count: side / 2 * side / 2)
        let format = AnimationCacheItemFrame.Format.yuva(
            y: AnimationCacheItemFrame.Plane(data: luma, width: side, height: side, bytesPerRow: side),
            u: AnimationCacheItemFrame.Plane(data: chroma, width: side / 2, height: side / 2, bytesPerRow: side / 2),
            v: AnimationCacheItemFrame.Plane(data: chroma, width: side / 2, height: side / 2, bytesPerRow: side / 2),
            a: AnimationCacheItemFrame.Plane(data: alpha, width: side, height: side, bytesPerRow: side)
        )
        let frame = try XCTUnwrap(ItemAnimationContext.Frame(frame: AnimationCacheItemFrame(format: format, duration: 1.0 / 30.0)))
        let contents = try XCTUnwrap(frame.contents(alphaIsMask: true))
        XCTAssertEqual(CFGetTypeID(contents), CGImage.typeID)
        let image = unsafeDowncast(contents, to: CGImage.self)
        self.assertNotWholePages(image, "64x64 from YUVA")
        let bytes = self.bgraBytes(image)
        XCTAssertEqual(bytes[3], 200, "alpha kept")
    }

    // The rule itself, for heights where a 64 byte pad alone would still give whole pages.
    func testRowBytesForAwkwardHeights() {
        let page = 16384
        XCTAssertEqual(dctFrameImageBytesPerRow(minimum: 256, height: 64, pageSize: page), 320)
        XCTAssertEqual(dctFrameImageBytesPerRow(minimum: 448, height: 112, pageSize: page), 448)
        XCTAssertEqual(dctFrameImageBytesPerRow(minimum: 512, height: 128, pageSize: page), 576)
        for height in [32, 64, 128, 256, 512, 1024, 2048] {
            for minimum in stride(from: 64, through: 2048, by: 64) {
                let result = dctFrameImageBytesPerRow(minimum: minimum, height: height, pageSize: page)
                XCTAssertGreaterThanOrEqual(result, minimum)
                XCTAssertLessThanOrEqual(result, minimum + 64)
                XCTAssertEqual(result % 4, 0)
                XCTAssertNotEqual((result * height) % page, 0, "\(minimum) x \(height)")
            }
        }
        // No 4 byte pixel row fixes a height of 4096: the row is kept as it is.
        XCTAssertEqual(dctFrameImageBytesPerRow(minimum: 256, height: 4096, pageSize: page), 256)
        XCTAssertEqual(dctFrameImageBytesPerRow(minimum: 0, height: 64, pageSize: page), 0)
        XCTAssertEqual(dctFrameImageBytesPerRow(minimum: Int.max / 2, height: 64, pageSize: page), Int.max / 2)
    }
}
