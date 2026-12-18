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

// What the layer shows is the pooled pixel buffer (as the emoji surfaces are); in the simulator its IOSurface, as the
// simulator does not show the contents of a pixel buffer.
private func isSurface(_ value: Any?) -> Bool {
    guard let value else {
        return false
    }
    #if targetEnvironment(simulator)
    return CFGetTypeID(value as CFTypeRef) == IOSurfaceGetTypeID()
    #else
    return CFGetTypeID(value as CFTypeRef) == CVPixelBufferGetTypeID()
    #endif
}

/// The pixel buffer behind what a layer shows (the IOSurface in the simulator).
private func pixelBuffer(ofContents contents: Any) -> CVPixelBuffer? {
    let object = contents as AnyObject
    if CFGetTypeID(object as CFTypeRef) == CVPixelBufferGetTypeID() {
        return unsafeBitCast(object, to: CVPixelBuffer.self)
    }
    if CFGetTypeID(object as CFTypeRef) == IOSurfaceGetTypeID() {
        var created: Unmanaged<CVPixelBuffer>?
        guard CVPixelBufferCreateWithIOSurface(kCFAllocatorDefault, unsafeBitCast(object, to: IOSurfaceRef.self), nil, &created) == kCVReturnSuccess else {
            return nil
        }
        return created?.takeRetainedValue()
    }
    return nil
}

/// The pixels of a surface frame, rows without the padding.
private func bgraBytes(ofBuffer buffer: CVPixelBuffer) -> [UInt8] {
    let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
    var result = [UInt8](repeating: 0, count: width * height * 4)
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer {
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
    }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else {
        return result
    }
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    for y in 0 ..< height {
        result.withUnsafeMutableBytes { out in
            let _ = memcpy(out.baseAddress!.advanced(by: y * width * 4), base.advanced(by: y * stride), width * 4)
        }
    }
    return result
}

private func isImage(_ value: Any?) -> Bool {
    guard let value else {
        return false
    }
    return CFGetTypeID(value as CFTypeRef) == CGImage.typeID
}

/// What the tests read of a pool (its state is `private(set)` for them).
private extension SoftwareFrameSurfacePool {
    var bufferCount: Int {
        return self.slots.count
    }

    func isShown(_ surface: AnyObject) -> Bool {
        return self.shown?.buffer === surface || self.shown?.surface === surface
    }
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

    func testRealPoolReusesUnpresentedFramesWithoutIgnoringServerUse() throws {
        for side in [72, 80] {
            let pool = SoftwareFrameSurfacePool()
            var surfaces = Set<IOSurfaceID>()
            for frame in 0 ..< 120 {
                try autoreleasepool {
                    let slot = try XCTUnwrap(pool.acquire(width: side, height: side), "frame \(frame), side \(side)")
                    XCTAssertFalse(slot.surface === pool.shown?.surface)
                    surfaces.insert(IOSurfaceGetID(slot.surface))
                    XCTAssertEqual(CVPixelBufferGetWidth(slot.buffer), side)
                    XCTAssertEqual(CVPixelBufferGetPixelFormatType(slot.buffer), kCVPixelFormatType_32BGRA)
                    XCTAssertNotNil(CVBufferCopyAttachment(slot.buffer, kCVImageBufferCGColorSpaceKey, nil))
                    pool.show(slot)
                }
            }
            XCTAssertGreaterThan(surfaces.count, 1)
            XCTAssertLessThanOrEqual(surfaces.count, SoftwareFrameSurfacePool.maximumBufferCount)
        }
    }

    func testRealPoolRefusesBusySurfacesAndRecoversWhenReleased() throws {
        let pool = SoftwareFrameSurfacePool()
        var held: [IOSurface] = []
        defer { for surface in held { IOSurfaceDecrementUseCount(surface) } }
        for _ in 0 ..< SoftwareFrameSurfacePool.maximumBufferCount {
            try autoreleasepool {
                let slot = try XCTUnwrap(pool.acquire(width: 80, height: 80))
                IOSurfaceIncrementUseCount(slot.surface)
                held.append(slot.surface)
                pool.show(slot)
            }
        }
        XCTAssertNil(pool.acquire(width: 80, height: 80))
        let released = held.removeFirst()
        IOSurfaceDecrementUseCount(released)
        let next = try XCTUnwrap(pool.acquire(width: 80, height: 80))
        XCTAssertTrue(next.surface === released)
        pool.discard(next)
    }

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

    func testSurfaceIsBgraAndCarriesTheColourSpaceOfTheBitmapPath() throws {
        let pool = SoftwareFrameSurfacePool(isInUse: { _ in false })
        let slot = try XCTUnwrap(pool.acquire(width: self.width, height: self.height))
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(slot.buffer), kCVPixelFormatType_32BGRA)
        XCTAssertNotNil(CVPixelBufferGetIOSurface(slot.buffer))
        let expected = DeviceGraphicsContextSettings.shared.colorSpace
        let attachment = try XCTUnwrap(CVBufferCopyAttachment(slot.buffer, kCVImageBufferCGColorSpaceKey, nil))
        XCTAssertEqual(CFGetTypeID(attachment), CGColorSpace.typeID)
        XCTAssertTrue(CFEqual(attachment, expected), "the pixel buffer is tagged with the colour space the bitmap path draws in")
        let tag = IOSurfaceCopyValue(slot.surface, kIOSurfaceColorSpace)
        XCTAssertNotNil(tag, "and so is the surface (Core Animation reads either)")
        if let tag, let propertyList = expected.copyPropertyList() {
            XCTAssertTrue(CFEqual(tag, propertyList))
        }
        // The bitmap path's image is in the same space.
        SoftwareAnimationSurfaceSettings.usesSurfaceContents = false
        let reference = self.makeRenderer()
        self.render(reference, data: makeYuvaFrame(width: self.width, height: self.height, seed: 1))
        let imageSpace = try XCTUnwrap(reference.currentFrameImage?.cgImage?.colorSpace)
        XCTAssertTrue(CFEqual(imageSpace, expected))
    }

    // MARK: giving buffers back

    func testFreeBuffersGoWhenTheStickerLeavesAndOnlyTheShownOneStays() throws {
        let pool = SoftwareFrameSurfacePool(isInUse: { _ in false })
        let before = SoftwareAnimationSurfaceDiagnostics.snapshot
        var shown: SoftwareFrameSurfacePool.Slot?
        for _ in 0 ..< 10 {
            let slot = try XCTUnwrap(pool.acquire(width: 64, height: 64))
            pool.show(slot)
            shown = slot
        }
        XCTAssertGreaterThan(pool.bufferCount, 1)
        // A frame being written is not taken from under the writer.
        do {
            let writing = try XCTUnwrap(pool.acquire(width: 64, height: 64))
            pool.releaseUnused()
            XCTAssertEqual(pool.bufferCount, 2, "the shown buffer and the one being written")
            pool.discard(writing)
        }
        pool.releaseUnused()
        XCTAssertEqual(pool.bufferCount, 1)
        XCTAssertTrue(pool.isShown(try XCTUnwrap(shown).surface))
        let after = SoftwareAnimationSurfaceDiagnostics.snapshot
        XCTAssertEqual(after.alive - before.alive, 1, "the others were freed")
        // Playing again makes buffers again.
        let next = try XCTUnwrap(pool.acquire(width: 64, height: 64))
        XCTAssertTrue(next !== shown)
    }

    func testAPausedStickerKeepsOneFreeBufferBesideTheShownOne() throws {
        let pool = SoftwareFrameSurfacePool(isInUse: { _ in false })
        // Three buffers in play (as a sticker on screen has: the shown one, one the server still reads, one being written).
        let first = try XCTUnwrap(pool.acquire(width: 64, height: 64))
        let second = try XCTUnwrap(pool.acquire(width: 64, height: 64))
        let third = try XCTUnwrap(pool.acquire(width: 64, height: 64))
        pool.show(first)
        pool.discard(second)
        pool.discard(third)
        XCTAssertEqual(pool.bufferCount, SoftwareFrameSurfacePool.normalBufferCount)
        let shown = try XCTUnwrap(pool.shown)
        pool.releaseUnused(keepingFree: 1)
        XCTAssertEqual(pool.bufferCount, 2, "the shown buffer and one free one: three new surfaces on every resume otherwise")
        XCTAssertTrue(pool.shown === shown)
        let made = SoftwareAnimationSurfaceDiagnostics.snapshot.made
        let next = try XCTUnwrap(pool.acquire(width: 64, height: 64))
        XCTAssertTrue(next !== shown)
        XCTAssertEqual(SoftwareAnimationSurfaceDiagnostics.snapshot.made, made, "the next frame after the resume made no surface")
        pool.discard(next)
        // Going off screen, the background and low memory keep the shown one only.
        pool.releaseUnused()
        XCTAssertEqual(pool.bufferCount, 1)
    }

    func testAPausedRendererResumesWithoutMakingSurfaces() throws {
        let renderer = self.makeRenderer()
        for index in 0 ..< 8 {
            self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: index))
        }
        renderer.releaseIdleResources(keepingAFreeBuffer: true)
        let made = SoftwareAnimationSurfaceDiagnostics.snapshot.made
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 30))
        XCTAssertEqual(SoftwareAnimationSurfaceDiagnostics.snapshot.made, made, "the first frame after a pause reuses the buffer kept")
        XCTAssertTrue(isSurface(renderer.layer.contents))
    }

    // A paused sticker keeps its shown buffer and a free one; a stopped one (a finished one-shot) the shown buffer only.
    func testAStoppedRendererKeepsOnlyTheFrameItShowsWhereAPausedOneKeepsASpareToo() throws {
        func aliveAfterRelease(keepingAFreeBuffer: Bool) -> Int {
            let before = SoftwareAnimationSurfaceDiagnostics.snapshot.alive
            let renderer = self.makeRenderer()
            for index in 0 ..< 8 {
                self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: index))
            }
            renderer.releaseIdleResources(keepingAFreeBuffer: keepingAFreeBuffer)
            return SoftwareAnimationSurfaceDiagnostics.snapshot.alive - before
        }
        XCTAssertEqual(aliveAfterRelease(keepingAFreeBuffer: false), 1, "stopped: the shown buffer only")
        XCTAssertEqual(aliveAfterRelease(keepingAFreeBuffer: true), 2, "paused: the shown buffer and a spare")
    }

    func testBackgroundAndMemoryWarningReleaseEveryPoolsFreeBuffers() throws {
        let pool = SoftwareFrameSurfacePool(isInUse: { _ in false })
        for _ in 0 ..< 6 {
            let slot = try XCTUnwrap(pool.acquire(width: 32, height: 32))
            pool.show(slot)
        }
        XCTAssertGreaterThan(pool.bufferCount, 1)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(pool.bufferCount, 1)
        for _ in 0 ..< 6 {
            let slot = try XCTUnwrap(pool.acquire(width: 32, height: 32))
            pool.show(slot)
        }
        XCTAssertGreaterThan(pool.bufferCount, 1)
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(pool.bufferCount, 1)
    }

    func testALeavingRendererKeepsOnlyTheFrameItShows() throws {
        let renderer = self.makeRenderer()
        for index in 0 ..< 8 {
            self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: index))
        }
        let before = SoftwareAnimationSurfaceDiagnostics.snapshot.alive
        // Leaving the screen is `didExitHierarchy` (ASDK refuses a direct call); low memory releases the same buffers.
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        let after = SoftwareAnimationSurfaceDiagnostics.snapshot.alive
        XCTAssertLessThan(after, before)
        XCTAssertTrue(isSurface(renderer.layer.contents), "the frame on screen stays")
        // And it plays on.
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 20))
        XCTAssertTrue(isSurface(renderer.layer.contents))
    }

    // MARK: one path per playback

    func testTheSurfaceSwitchIsReadWhenTheRendererStartsNotPerFrame() {
        SoftwareAnimationSurfaceSettings.usesSurfaceContents = true
        let renderer = self.makeRenderer()
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 1))
        XCTAssertTrue(isSurface(renderer.layer.contents))
        SoftwareAnimationSurfaceSettings.usesSurfaceContents = false
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 2))
        XCTAssertTrue(isSurface(renderer.layer.contents), "a renderer that started on surfaces stays on them")
        let later = self.makeRenderer()
        self.render(later, data: makeYuvaFrame(width: self.width, height: self.height, seed: 3))
        XCTAssertTrue(isImage(later.layer.contents), "one that starts after the change takes the bitmap path")
    }

    // MARK: renderer

    func testSmallDirectFramesUseSurfacesAndMatchBitmapPixels() throws {
        for side in [64, 72, 80] {
            let rowBytes = DeviceGraphicsContextSettings.shared.bytesPerRow(forWidth: side)
            let data = Data((0 ..< (rowBytes * side)).map { UInt8(truncatingIfNeeded: $0 * 37) })
            for multiply in [true, false] {
                SoftwareAnimationSurfaceSettings.usesSurfaceContents = false
                let reference = self.makeRenderer()
                SoftwareAnimationSurfaceSettings.usesSurfaceContents = true
                let pooled = self.makeRenderer()
                for renderer in [reference, pooled] {
                    let shown = expectation(description: "Direct sticker frame")
                    renderer.render(queue: self.queue, width: side, height: side, bytesPerRow: rowBytes, data: data, type: .argb, mulAlpha: multiply, completion: {
                        shown.fulfill()
                    }, averageColor: nil)
                    wait(for: [shown], timeout: 5)
                }
                XCTAssertTrue(isImage(reference.layer.contents))
                XCTAssertTrue(isSurface(pooled.layer.contents))
                let expected = try XCTUnwrap(reference.currentFrameImage?.cgImage)
                let image = try XCTUnwrap(pooled.currentFrameImage?.cgImage)
                XCTAssertEqual(bgraBytes(of: image), bgraBytes(of: expected))
            }
        }
    }

    func testDirectFramePolicyKeepsLargerFramesAndTintedTargetsOnBitmaps() {
        XCTAssertTrue(canPoolStickerFrame(type: .argb, width: 72, height: 72, bytesPerRow: 320, count: 23040))
        XCTAssertFalse(canPoolStickerFrame(type: .argb, width: 96, height: 80, bytesPerRow: 384, count: 30720))
        XCTAssertFalse(canPoolStickerFrame(type: .argb, width: 72, height: 72, bytesPerRow: Int.max, count: Int.max))
        let renderer = self.makeRenderer()
        renderer.renderAsTemplateImage = true
        let stride = DeviceGraphicsContextSettings.shared.bytesPerRow(forWidth: 72)
        let shown = expectation(description: "Direct frame with template tint")
        renderer.render(queue: self.queue, width: 72, height: 72, bytesPerRow: stride, data: Data(count: stride * 72), type: .argb, mulAlpha: true, completion: {
            shown.fulfill()
        }, averageColor: nil)
        wait(for: [shown], timeout: 5)
        XCTAssertFalse(isSurface(renderer.layer.contents))
        XCTAssertEqual(renderer.currentFrameImage?.renderingMode, .alwaysTemplate)
    }

    func testDirectFrameRejectsIncompleteOrOverflowingRows() throws {
        let pool = SoftwareFrameSurfacePool()
        let slot = try XCTUnwrap(pool.acquire(width: 72, height: 72))
        defer { pool.discard(slot) }
        let short = Data(count: 72 * 72 * 4 - 1)
        for stride in [0, 284, 288, Int.max] {
            XCTAssertFalse(writeArgbStickerFrame(data: short, width: 72, height: 72, bytesPerRow: stride, multiplyAlpha: true, into: slot.buffer))
        }
    }

    func testYuvaFramesGoIntoPooledSurfaces() throws {
        let renderer = self.makeRenderer()
        var surfaces = Set<IOSurfaceID>()
        let before = SoftwareAnimationSurfaceDiagnostics.snapshot
        for index in 0 ..< 40 {
            self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: index))
            let contents = renderer.layer.contents
            XCTAssertTrue(isSurface(contents), "frame \(index)")
            if let contents, isSurface(contents), let buffer = pixelBuffer(ofContents: contents), let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() {
                surfaces.insert(IOSurfaceGetID(surface))
            }
        }
        XCTAssertLessThanOrEqual(surfaces.count, SoftwareFrameSurfacePool.maximumBufferCount)
        XCTAssertGreaterThan(surfaces.count, 1, "frames rotate through the buffers")
        let after = SoftwareAnimationSurfaceDiagnostics.snapshot
        XCTAssertLessThanOrEqual(after.made - before.made, SoftwareFrameSurfacePool.maximumBufferCount)
        XCTAssertGreaterThanOrEqual(after.surfaceFrames - before.surfaceFrames, 40)
    }

    func testFlagOffIsTheBitmapPath() throws {
        SoftwareAnimationSurfaceSettings.usesSurfaceContents = false
        let renderer = self.makeRenderer()
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 1))
        let image = try XCTUnwrap(renderer.currentFrameImage?.cgImage)
        XCTAssertTrue(isImage(renderer.layer.contents))
        XCTAssertTrue((renderer.layer.contents as AnyObject?) === image)
    }

    // The surface holds the bytes the bitmap path makes: the same conversion, premultiplied the same way.
    func testSurfaceFramePixelsAreTheBitmapPathsPixels() throws {
        for (width, height, seed, smooth) in [(96, 80, 1, true), (64, 64, 2, true), (160, 96, 3, true), (96, 80, 1, false), (160, 96, 3, false), (384, 384, 4, true)] {
            let frame = makeYuvaFrame(width: width, height: height, seed: seed, smooth: smooth)

            SoftwareAnimationSurfaceSettings.usesSurfaceContents = false
            let reference = self.makeRenderer()
            self.render(reference, data: frame, width: width, height: height)
            let expected = bgraBytes(of: try XCTUnwrap(reference.currentFrameImage?.cgImage))

            SoftwareAnimationSurfaceSettings.usesSurfaceContents = true
            let renderer = self.makeRenderer()
            self.render(renderer, data: frame, width: width, height: height)
            let contents = try XCTUnwrap(renderer.layer.contents)
            XCTAssertTrue(isSurface(contents))
            let actual = bgraBytes(ofBuffer: try XCTUnwrap(pixelBuffer(ofContents: contents)))
            XCTAssertEqual(expected.count, actual.count)
            var maxDifference = 0, alphaDifferences = 0
            for p in 0 ..< width * height {
                if expected[p * 4 + 3] != actual[p * 4 + 3] {
                    alphaDifferences += 1
                }
                for c in 0 ..< 3 {
                    maxDifference = max(maxDifference, abs(Int(expected[p * 4 + c]) - Int(actual[p * 4 + c])))
                }
            }
            XCTAssertEqual(alphaDifferences, 0, "\(width)x\(height) smooth=\(smooth)")
            XCTAssertLessThanOrEqual(maxDifference, 1, "\(width)x\(height) smooth=\(smooth)")
            // The image a clone or a tint gets is the same pixels again.
            let image = bgraBytes(of: try XCTUnwrap(renderer.currentFrameImage?.cgImage))
            XCTAssertEqual(image, actual, "\(width)x\(height)")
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
        XCTAssertTrue(isSurface(renderer.contents), "reading contents is the surface itself, as Texture does on every re-entry: no bitmap")
        XCTAssertTrue((renderer.contents as AnyObject?) === (renderer.layer.contents as AnyObject?))
        XCTAssertTrue(renderer.hasCurrentFrame, "answered without making a picture")
        XCTAssertTrue(isImage(renderer.snapshotContents), "a clone gets a bitmap")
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

    // The simulator does not show the contents of a pixel buffer: the layer holds the surface there. On a device the layer
    // holds the buffer; either way the frame is there to be seen.
    func testTheLayerHoldsWhatTheDeviceOrSimulatorCanShow() throws {
        let renderer = self.makeRenderer()
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 3))
        let contents = try XCTUnwrap(renderer.layer.contents)
        XCTAssertTrue(isSurface(contents))
        #if targetEnvironment(simulator)
        XCTAssertEqual(CFGetTypeID(contents as CFTypeRef), IOSurfaceGetTypeID(), "an IOSurface in the simulator")
        let surface = unsafeBitCast(contents as AnyObject, to: IOSurfaceRef.self)
        XCTAssertNotNil(IOSurfaceCopyValue(surface, kIOSurfaceColorSpace), "tagged with the colour space")
        #endif
        // The next frame replaces it; the renderer's own getter is the surface (no copy), `snapshotContents` the bitmap.
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 4))
        XCTAssertTrue(isSurface(renderer.layer.contents))
        XCTAssertTrue(isSurface(renderer.contents))
        XCTAssertTrue(isImage(renderer.snapshotContents))
    }

    // The snapshot of a sticker (the dust effect of a deleted message) draws the frame, and the surface is back after.
    func testRenderInDrawsTheStickersSurface() throws {
        let renderer = self.makeRenderer()
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 5))
        let contents = try XCTUnwrap(renderer.layer.contents)
        XCTAssertTrue(isSurface(contents))
        XCTAssertTrue(renderer.layer is SurfaceSnapshotLayer)
        var bytes = [UInt8](repeating: 0, count: 48 * 40 * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 48, height: 40, bitsPerComponent: 8, bytesPerRow: 48 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            renderer.layer.render(in: context)
        }
        var opaque = 0
        for p in 0 ..< 48 * 40 where bytes[p * 4 + 3] > 0 {
            opaque += 1
        }
        XCTAssertGreaterThan(opaque, 48 * 40 / 4, "render(in:) drew nothing for the surface")
        XCTAssertTrue((renderer.layer.contents as AnyObject?) === (contents as AnyObject), "the surface is the contents again")
        XCTAssertNotNil(surfaceSnapshotImage(fromContents: contents))
        XCTAssertNil(surfaceSnapshotImage(fromContents: nil))
        XCTAssertNil(surfaceSnapshotImage(fromContents: "text"))
    }

    private func opaquePixels(rendering layer: CALayer, width: Int, height: Int) -> Int {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
                return XCTFail("Cannot create the snapshot bitmap context")
            }
            layer.render(in: context)
        }
        var opaque = 0
        for p in 0 ..< width * height where bytes[p * 4 + 3] > 0 {
            opaque += 1
        }
        return opaque
    }

    // App code renders PARENT layers (a sticker message's node, a bubble, a quote or share snapshot), not the sticker's
    // layer: the surface layers' `render(in:)` overrides must run through a parent's `render(in:)` too, or the sticker is
    // blank in the snapshot (the dust effect of a deleted message, message share images).
    func testRenderInOfAParentLayerDrawsTheStickersSurface() throws {
        let renderer = self.makeRenderer()
        self.render(renderer, data: makeYuvaFrame(width: self.width, height: self.height, seed: 6))
        let contents = try XCTUnwrap(renderer.layer.contents)
        XCTAssertTrue(isSurface(contents))

        let parent = UIView(frame: CGRect(x: 0, y: 0, width: 48, height: 40))
        let inner = UIView(frame: CGRect(x: 0, y: 0, width: 48, height: 40))
        parent.addSubview(inner)
        renderer.frame = CGRect(x: 0, y: 0, width: 48, height: 40)
        inner.addSubview(renderer.view)

        let opaque = self.opaquePixels(rendering: parent.layer, width: 48, height: 40)
        XCTAssertGreaterThan(opaque, 48 * 40 / 4, "a parent's render(in:) drew nothing for the sticker's surface")
        XCTAssertTrue((renderer.layer.contents as AnyObject?) === (contents as AnyObject), "the surface is the contents again")
    }
}
