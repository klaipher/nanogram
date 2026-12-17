import Foundation
import UIKit
import XCTest
import Accelerate
import CoreVideo
import IOSurface
import SwiftSignalKit
import AsyncDisplayKit
import Display
import YuvConversion
@testable import AnimatedStickerNode

// A premultiplied BGRA frame with soft edges: an opaque coloured disc fading out, as a sticker is.
private func makePremultipliedBgra(width: Int, height: Int, seed: Int, smooth: Bool = false) -> [UInt8] {
    var result = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0 ..< height {
        for x in 0 ..< width {
            let dx = x - width / 2, dy = y - height / 2
            let distance = (dx * dx + dy * dy)
            let alpha = max(0, min(255, 255 - (distance - 600) / 4))
            let r: Int, g: Int, b: Int
            if smooth {
                r = 60 + x * 150 / width + seed * 4
                g = 200 - y * 120 / height
                b = 90 + (x + y) * 60 / (width + height)
            } else {
                r = (x * 5 + seed * 13) & 255
                g = (y * 7 + seed * 3 + 40) & 255
                b = ((x + y) * 3 + 90) & 255
            }
            let p = (y * width + x) * 4
            result[p] = UInt8(b * alpha / 255)
            result[p + 1] = UInt8(g * alpha / 255)
            result[p + 2] = UInt8(r * alpha / 255)
            result[p + 3] = UInt8(alpha)
        }
    }
    return result
}

// The bytes of a sticker's YUVA frame (what the frame source hands to the renderer).
private func makeYuvaFrame(width: Int, height: Int, seed: Int, smooth: Bool = false) -> Data {
    var bgra = makePremultipliedBgra(width: width, height: height, seed: seed, smooth: smooth)
    var yuva = Data(count: yuvaStickerFrameLength(width: width, height: height))
    yuva.withUnsafeMutableBytes { out in
        bgra.withUnsafeMutableBytes { input in
            encodeRGBAToYUVA(out.baseAddress!.assumingMemoryBound(to: UInt8.self), input.baseAddress!.assumingMemoryBound(to: UInt8.self), Int32(width), Int32(height), Int32(width * 4), true, true)
        }
    }
    return yuva
}

private func bgraBytes(of image: CGImage) -> [UInt8] {
    let width = image.width, height = image.height
    var result = [UInt8](repeating: 0, count: width * height * 4)
    result.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.setBlendMode(.copy)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return result
}

private func isSurface(_ value: Any?) -> Bool {
    guard let value else {
        return false
    }
    return CFGetTypeID(value as CFTypeRef) == IOSurfaceGetTypeID()
}

private func isImage(_ value: Any?) -> Bool {
    guard let value else {
        return false
    }
    return CFGetTypeID(value as CFTypeRef) == CGImage.typeID
}

final class SoftwareAnimationSurfaceTests: XCTestCase {
    private let queue = Queue(name: "SoftwareAnimationSurfaceTests")
    private let width = 96
    private let height = 80

    override func setUp() {
        super.setUp()
        SoftwareAnimationSurfaceSettings.usesSurfaceContents = true
    }

    override func tearDown() {
        SoftwareAnimationSurfaceSettings.usesSurfaceContents = true
        super.tearDown()
    }

    private func render(_ renderer: SoftwareAnimationRenderer, data: Data, width: Int? = nil, height: Int? = nil, averageColor: ((UIColor) -> Void)? = nil) {
        var completed = false
        let width = width ?? self.width
        renderer.render(queue: self.queue, width: width, height: height ?? self.height, bytesPerRow: width, data: data, type: .yuva, mulAlpha: false, completion: {
            completed = true
        }, averageColor: averageColor)
        let deadline = Date().addingTimeInterval(10.0)
        while !completed && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertTrue(completed)
    }

    private func makeRenderer() -> SoftwareAnimationRenderer {
        let renderer = SoftwareAnimationRenderer(templateImageSupport: true)
        renderer.frame = CGRect(x: 0, y: 0, width: 48, height: 40)
        renderer.view.layoutIfNeeded()
        return renderer
    }

    // MARK: pool

    func testPoolStaysBoundedOverManyFrames() throws {
        var inUse = Set<ObjectIdentifier>()
        let pool = SoftwareFrameSurfacePool(isInUse: { inUse.contains(ObjectIdentifier($0)) })
        var previous: SoftwareFrameSurfacePool.Slot?
        var written = Set<ObjectIdentifier>()
        for _ in 0 ..< 600 {
            let slot = try XCTUnwrap(pool.acquire(width: 64, height: 48))
            written.insert(ObjectIdentifier(slot.surface))
            // The render server holds the surface of the frame just shown until it has the next one.
            if let previous {
                inUse.remove(ObjectIdentifier(previous.surface))
            }
            inUse.insert(ObjectIdentifier(slot.surface))
            pool.show(slot)
            previous = slot
        }
        XCTAssertLessThanOrEqual(pool.bufferCount, SoftwareFrameSurfacePool.normalBufferCount)
        XCTAssertLessThanOrEqual(written.count, SoftwareFrameSurfacePool.normalBufferCount)
    }

    func testNoBufferIsWrittenWhileItIsTheLayersContentsOrInUse() throws {
        var inUse = Set<ObjectIdentifier>()
        let pool = SoftwareFrameSurfacePool(isInUse: { inUse.contains(ObjectIdentifier($0)) })
        var shown: SoftwareFrameSurfacePool.Slot?
        var held: [SoftwareFrameSurfacePool.Slot] = []
        for index in 0 ..< 300 {
            guard let slot = pool.acquire(width: 32, height: 32) else {
                // Everything busy: nothing is written, nothing is lost.
                XCTAssertEqual(pool.bufferCount, SoftwareFrameSurfacePool.maximumBufferCount)
                continue
            }
            XCTAssertTrue(slot !== shown, "the shown buffer was handed out")
            XCTAssertFalse(inUse.contains(ObjectIdentifier(slot.surface)), "a buffer in use was handed out")
            XCTAssertFalse(held.contains(where: { $0 === slot }), "a reserved buffer was handed out twice")
            if index % 5 == 0 {
                // A frame that was never shown (the renderer went away): back to the pool.
                pool.discard(slot)
            } else if index % 7 == 0 {
                // Frame in flight while the next one is made.
                held.append(slot)
            } else {
                pool.show(slot)
                shown = slot
                // Sometimes the server keeps a surface for long.
                if index % 3 == 0 {
                    inUse.insert(ObjectIdentifier(slot.surface))
                }
            }
            if index % 11 == 0 {
                for slot in held {
                    pool.show(slot)
                    shown = slot
                }
                held.removeAll()
            }
            if index % 4 == 0 {
                inUse.removeAll()
            }
        }
        XCTAssertLessThanOrEqual(pool.bufferCount, SoftwareFrameSurfacePool.maximumBufferCount)
    }

    func testPoolWithEveryBufferBusyGivesNothingAndDoesNotGrow() {
        let pool = SoftwareFrameSurfacePool(isInUse: { _ in true })
        var slots: [SoftwareFrameSurfacePool.Slot] = []
        for _ in 0 ..< 20 {
            if let slot = pool.acquire(width: 40, height: 40) {
                slots.append(slot)
                pool.show(slot)
            }
        }
        XCTAssertEqual(slots.count, SoftwareFrameSurfacePool.maximumBufferCount)
        XCTAssertEqual(pool.bufferCount, SoftwareFrameSurfacePool.maximumBufferCount)
    }

    func testPoolStartsOverWhenTheSizeChanges() throws {
        let pool = SoftwareFrameSurfacePool(isInUse: { _ in false })
        let first = try XCTUnwrap(pool.acquire(width: 40, height: 40))
        pool.show(first)
        let second = try XCTUnwrap(pool.acquire(width: 64, height: 64))
        XCTAssertEqual(CVPixelBufferGetWidth(second.buffer), 64)
        XCTAssertEqual(pool.bufferCount, 1)
    }

    func testSurfaceIsVideoRangeWithAlphaAndTheMatrix() throws {
        let pool = SoftwareFrameSurfacePool(isInUse: { _ in false })
        let slot = try XCTUnwrap(pool.acquire(width: self.width, height: self.height))
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(slot.buffer), kCVPixelFormatType_420YpCbCr8VideoRange_8A_TriPlanar)
        XCTAssertNotNil(CVPixelBufferGetIOSurface(slot.buffer))
        XCTAssertEqual(CVBufferCopyAttachment(slot.buffer, kCVImageBufferYCbCrMatrixKey, nil) as? String, kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
    }

    // MARK: renderer

    func testYuvaFramesGoIntoPooledSurfaces() throws {
        let renderer = self.makeRenderer()
        var surfaces = Set<IOSurfaceID>()
        let before = SoftwareAnimationSurfaceDiagnostics.snapshot
        for index in 0 ..< 40 {
            self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: index))
            let contents = renderer.layer.contents
            XCTAssertTrue(isSurface(contents), "frame \(index)")
            if let contents, isSurface(contents) {
                surfaces.insert(IOSurfaceGetID(unsafeBitCast(contents as AnyObject, to: IOSurface.self)))
            }
        }
        XCTAssertLessThanOrEqual(surfaces.count, SoftwareFrameSurfacePool.maximumBufferCount)
        XCTAssertGreaterThan(surfaces.count, 1, "frames rotate through the buffers")
        let after = SoftwareAnimationSurfaceDiagnostics.snapshot
        XCTAssertLessThanOrEqual(after.made - before.made, SoftwareFrameSurfacePool.maximumBufferCount)
        XCTAssertGreaterThanOrEqual(after.surfaceFrames - before.surfaceFrames, 40)
    }

    func testFlagOffIsTheBitmapPath() throws {
        SoftwareAnimationRenderer.usesSurfaceContents = false
        let renderer = self.makeRenderer()
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 1))
        let image = try XCTUnwrap(renderer.currentFrameImage?.cgImage)
        XCTAssertTrue(isImage(renderer.layer.contents))
        XCTAssertTrue((renderer.layer.contents as AnyObject?) === image)
    }

    // The surface shows what the bitmap path shows: the same alpha, the colours within rounding. The smooth frames look like
    // stickers; the harsh ones change colour at every pixel, which 4:2:0 chroma with a per-pixel alpha cannot follow (the
    // limit of any premultiplied YUVA surface, the emoji cache's included), so only a loose bound holds for them.
    func testSurfaceFramePixelsMatchTheBitmapPath() throws {
        for (width, height, seed, smooth) in [(96, 80, 1, true), (64, 64, 2, true), (160, 96, 3, true), (96, 80, 1, false), (160, 96, 3, false)] {
            let frame = makeYuvaFrame(width: width, height: height, seed: seed, smooth: smooth)

            SoftwareAnimationRenderer.usesSurfaceContents = false
            let reference = self.makeRenderer()
            self.render(reference, data: frame, width: width, height: height)
            let expected = bgraBytes(of: try XCTUnwrap(reference.currentFrameImage?.cgImage))

            SoftwareAnimationRenderer.usesSurfaceContents = true
            let renderer = self.makeRenderer()
            self.render(renderer, data: frame, width: width, height: height)
            XCTAssertTrue(isSurface(renderer.layer.contents))
            let actual = bgraBytes(of: try XCTUnwrap(renderer.currentFrameImage?.cgImage))
            XCTAssertEqual(expected.count, actual.count)

            var maxOpaque = 0, maxEdge = 0, alphaDifferences = 0
            var totalEdge = 0, edgeCount = 0
            for p in 0 ..< width * height {
                let a = Int(expected[p * 4 + 3])
                if a != Int(actual[p * 4 + 3]) {
                    alphaDifferences += 1
                }
                for c in 0 ..< 3 {
                    let difference = abs(Int(expected[p * 4 + c]) - Int(actual[p * 4 + c]))
                    if a == 255 {
                        maxOpaque = max(maxOpaque, difference)
                    } else {
                        maxEdge = max(maxEdge, difference)
                        totalEdge += difference
                        edgeCount += 1
                    }
                }
            }
            print("SURFACE-DIFF \(width)x\(height) smooth=\(smooth): alpha differences \(alphaDifferences), max RGB difference opaque \(maxOpaque), edge \(maxEdge), mean edge \(Double(totalEdge) / Double(max(1, edgeCount)))")
            XCTAssertEqual(alphaDifferences, 0, "\(width)x\(height)")
            XCTAssertLessThanOrEqual(maxOpaque, smooth ? 6 : 16, "\(width)x\(height) smooth=\(smooth)")
            XCTAssertLessThanOrEqual(maxEdge, smooth ? 10 : 64, "\(width)x\(height) smooth=\(smooth)")
        }
    }

    func testTintedAndMaskTargetsKeepTheBitmapPath() throws {
        let frame = makeYuvaFrame(width: self.width, height: self.height, seed: 4)

        // A template (tinted) renderer.
        let template = self.makeRenderer()
        template.renderAsTemplateImage = true
        template.view.tintColor = .red
        self.render(template, data: frame)
        let imageView = try XCTUnwrap(template.view as? UIImageView)
        XCTAssertEqual(imageView.image?.renderingMode, .alwaysTemplate)
        XCTAssertFalse(isSurface(template.layer.contents))

        // An overlay colour.
        let overlay = self.makeRenderer()
        overlay.setOverlayColor(.blue, replace: false, animated: false)
        self.render(overlay, data: frame)
        XCTAssertFalse(isSurface(overlay.layer.contents))
        XCTAssertNotNil(overlay.currentFrameImage)

        // The average colour is taken from a bitmap.
        let average = self.makeRenderer()
        var color: UIColor?
        self.render(average, data: frame, averageColor: { color = $0 })
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNotNil(color)
        XCTAssertFalse(isSurface(average.layer.contents))

        // A renderer without an image view (templateImageSupport false) still takes surfaces untinted.
        let plain = SoftwareAnimationRenderer(templateImageSupport: false)
        self.render(plain, data: frame)
        XCTAssertTrue(isSurface(plain.layer.contents))
    }

    func testOddSizesAndShortFramesTakeTheBitmapPath() throws {
        let renderer = self.makeRenderer()
        let frame = makeYuvaFrame(width: 96, height: 80, seed: 5)
        // Odd width: the chroma rows of the frame do not fit a surface.
        var data = Data(count: 95 * 80 * 3)
        data.replaceSubrange(0 ..< min(data.count, frame.count), with: frame.prefix(data.count))
        self.render(renderer, data: data, width: 95, height: 80)
        XCTAssertFalse(isSurface(renderer.layer.contents))
        // A frame shorter than its size is refused by the writer (the renderer then takes the bitmap path).
        let pool = SoftwareFrameSurfacePool(isInUse: { _ in false })
        let slot = try XCTUnwrap(pool.acquire(width: 96, height: 80))
        XCTAssertFalse(writeYuvaStickerFrame(data: frame.prefix(1000), width: 96, height: 80, into: slot.buffer))
        XCTAssertTrue(writeYuvaStickerFrame(data: frame, width: 96, height: 80, into: slot.buffer))
        XCTAssertFalse(writeYuvaStickerFrame(data: frame, width: 64, height: 80, into: slot.buffer), "size differs from the buffer")
    }

    // Whoever copies the shown frame (cloneCurrentFrame) must get a bitmap, not the pooled surface that is rewritten.
    func testContentsReadForACloneIsABitmapAndTheLastFrameImageSurvivesATint() throws {
        let renderer = self.makeRenderer()
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 6))
        XCTAssertTrue(isSurface(renderer.layer.contents))
        XCTAssertTrue(isImage(renderer.contents), "a clone gets a bitmap")
        XCTAssertNotNil(renderer.currentFrameImage?.cgImage)

        // A next frame that is a bitmap (a tint was set): the layer leaves the surface and the pool is released from it.
        renderer.renderAsTemplateImage = true
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 7))
        XCTAssertFalse(isSurface(renderer.layer.contents))
        XCTAssertNotNil(renderer.currentFrameImage)
        XCTAssertTrue(isImage(renderer.contents) || renderer.contents == nil)

        // And back: untinted frames use surfaces again.
        renderer.renderAsTemplateImage = false
        (renderer.view as? UIImageView)?.tintColor = nil
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 8))
        XCTAssertTrue(isSurface(renderer.layer.contents))
    }

    func testSurfaceSurvivesResizeAndWindowMoves() throws {
        let renderer = self.makeRenderer()
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 9))
        let contents = try XCTUnwrap(renderer.layer.contents)
        renderer.frame = CGRect(x: 0, y: 0, width: 96, height: 80)
        renderer.view.layoutIfNeeded()
        XCTAssertTrue(isSurface(renderer.layer.contents))
        XCTAssertTrue((renderer.layer.contents as AnyObject?) === (contents as AnyObject))
    }
}
