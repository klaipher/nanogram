import Foundation
import UIKit
import XCTest
import CoreVideo
import IOSurface
import SwiftSignalKit
import AsyncDisplayKit
import AnimationCache
import MultiAnimationRenderer
@testable import DCTMultiAnimationRendererImpl

private extension BgraPixelBufferPools {
    /// The number of pools, as the tests read it.
    var poolCount: Int {
        return self.pools.count
    }
}

// RGBA frames for targets that take pixel buffers are pooled BGRA surfaces, never CGImages over ASCGImageBuffer bytes:
// on device Core Animation kept the data providers of the 64x64 and 80x80 frame images for good (DCTFrameSurfaces.swift).

/// Frames of a disc in a colour with a soft edge (premultiplied BGRA, alpha 255 / 128 / 0); `index` moves the colour.
private final class ColourDiscCache: AnimationCache {
    let side: Int
    let frameCount: Int
    var reportsCacheMiss = false

    init(side: Int, frameCount: Int = 8) {
        self.side = side
        self.frameCount = frameCount
    }

    static func pixel(side: Int, index: Int, x: Int, y: Int) -> (b: UInt8, g: UInt8, r: UInt8, a: UInt8) {
        let dx = Double(x) - Double(side) / 2.0 + 0.5
        let dy = Double(y) - Double(side) / 2.0 + 0.5
        let distance = (dx * dx + dy * dy).squareRoot()
        let alpha: Int = distance < Double(side) / 4.0 ? 255 : (distance < Double(side) * 3.0 / 8.0 ? 128 : 0)
        let r = (200 + index * 5) % 256
        return (UInt8(90 * alpha / 255), UInt8(40 * alpha / 255), UInt8(r * alpha / 255), UInt8(alpha))
    }

    func rgba(index: Int) -> AnimationCacheItemFrame {
        let side = self.side
        var data = Data(count: side * side * 4)
        data.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return
            }
            for y in 0 ..< side {
                for x in 0 ..< side {
                    let p = ColourDiscCache.pixel(side: side, index: index, x: x, y: y)
                    let offset = (y * side + x) * 4
                    base[offset + 0] = p.b
                    base[offset + 1] = p.g
                    base[offset + 2] = p.r
                    base[offset + 3] = p.a
                }
            }
        }
        return AnimationCacheItemFrame(format: .rgba(data: data, width: side, height: side, bytesPerRow: side * 4), duration: 1.0 / 30.0)
    }

    private func makeItem() -> AnimationCacheItem {
        var index = -1
        let frameCount = self.frameCount
        return AnimationCacheItem(numFrames: frameCount, advanceImpl: { [weak self] advance, _ in
            guard let self else {
                return nil
            }
            var didLoop = false
            let steps: Int
            switch advance {
            case let .frames(count):
                steps = count
            case .duration:
                steps = 1
            }
            for _ in 0 ..< steps {
                index += 1
                if index >= frameCount {
                    index = 0
                    didLoop = true
                }
            }
            return AnimationCacheItem.AdvanceResult(frame: self.rgba(index: index), didLoop: didLoop)
        }, resetImpl: {
            index = -1
        })
    }

    func get(sourceId: String, size: CGSize, fetch: @escaping (AnimationCacheFetchOptions) -> Disposable) -> Signal<AnimationCacheItemResult, NoError> {
        return .single(AnimationCacheItemResult(item: self.makeItem(), isFinal: true))
    }

    func getFirstFrameSynchronously(sourceId: String, size: CGSize) -> AnimationCacheItem? {
        return self.makeItem()
    }

    func getFirstFrame(queue: Queue, sourceId: String, size: CGSize, fetch: ((AnimationCacheFetchOptions) -> Disposable)?, completion: @escaping (AnimationCacheItemResult) -> Void) -> Disposable {
        let item = self.makeItem()
        let reportsCacheMiss = self.reportsCacheMiss
        queue.async {
            if reportsCacheMiss {
                completion(AnimationCacheItemResult(item: nil, isFinal: false))
            }
            completion(AnimationCacheItemResult(item: item, isFinal: true))
        }
        return EmptyDisposable
    }
}

/// Records what it was given without keeping it (kept contents would hold the surfaces out of their pool).
private final class SurfaceTarget: MultiAnimationRenderTarget {
    let takesPixelBuffers: Bool
    var deliveredImages = 0
    var deliveredPixelBuffers = 0
    var deliveredOther = 0
    var surfaceIds = Set<UInt32>()

    init(takesPixelBuffers: Bool) {
        self.takesPixelBuffers = takesPixelBuffers
        super.init()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override init(layer: Any) {
        self.takesPixelBuffers = (layer as? SurfaceTarget)?.takesPixelBuffers ?? false
        super.init(layer: layer)
    }

    override var acceptsPixelBufferContents: Bool {
        return self.takesPixelBuffers
    }

    var delivered: Int {
        return self.deliveredImages + self.deliveredPixelBuffers + self.deliveredOther
    }

    override func transitionToContents(_ contents: AnyObject, didLoop: Bool) {
        if CFGetTypeID(contents) == CGImage.typeID {
            self.deliveredImages += 1
        } else if CFGetTypeID(contents) == CVPixelBufferGetTypeID() {
            self.deliveredPixelBuffers += 1
            let pixelBuffer = unsafeBitCast(contents, to: CVPixelBuffer.self)
            if let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() {
                self.surfaceIds.insert(IOSurfaceGetID(surface))
            }
        } else {
            self.deliveredOther += 1
        }
        self.contents = contents
    }
}

private final class SurfaceTestTicker {
    private(set) var interval: Double?
    private var tick: ((Double) -> Void)?

    func makeScheduler() -> DCTAnimationTickScheduler {
        return DCTAnimationTickScheduler(start: { [weak self] interval, tick in
            self?.interval = interval
            self?.tick = tick
            return { [weak self] in
                self?.interval = nil
                self?.tick = nil
            }
        })
    }

    func fire() {
        self.tick?(1.0 / 30.0)
    }
}

/// The BGRA bytes of a pixel buffer, rows from the top, without row padding.
private func bgraBytes(_ pixelBuffer: CVPixelBuffer) -> [UInt8] {
    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    var result = [UInt8](repeating: 0, count: width * height * 4)
    guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
        return result
    }
    defer {
        CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
    }
    guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
        return result
    }
    let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
    result.withUnsafeMutableBytes { destination in
        guard let destinationBase = destination.baseAddress else {
            return
        }
        for row in 0 ..< height {
            memcpy(destinationBase.advanced(by: row * width * 4), base.advanced(by: row * bytesPerRow), width * 4)
        }
    }
    return result
}

private func liveImageBuffers() -> Int64 {
    var total: Int64 = 0
    for bucket in 0 ..< ASCGImageBufferBucketCount() {
        var count: Int64 = 0
        ASCGImageBufferLiveStats(bucket, &count, nil)
        total += count
    }
    return total
}

final class DCTFrameSurfaceTests: XCTestCase {
    private func spin(until condition: () -> Bool, timeout: Double = 5.0) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
    }

    private func play(renderer: DCTMultiAnimationRendererImpl, ticker: SurfaceTestTicker, targets: [SurfaceTarget], ticks: Int) {
        self.spin(until: { ticker.interval != nil })
        for _ in 0 ..< ticks {
            let counts = targets.map(\.delivered)
            ticker.fire()
            self.spin(until: { renderer.pendingFrameLoadsForTesting == 0 && zip(targets, counts).allSatisfy { $0.delivered > $1 } })
        }
    }

    func testRgbaFrameForPixelBufferTargetsIsASurfaceWithTheSamePixels() throws {
        let cache = ColourDiscCache(side: 64)
        let source = cache.rgba(index: 3)
        let buffersBefore = liveImageBuffers()
        let frame = try XCTUnwrap(ItemAnimationContext.Frame(frame: source, outputs: DCTFrameOutputs(surface: true, maskSurface: false, image: false)))
        XCTAssertNil(frame.contentsAsImage, "a frame for surface targets made an image")
        XCTAssertEqual(liveImageBuffers(), buffersBefore, "a frame for surface targets made an ASCGImageBuffer")
        XCTAssertTrue(frame.isRgbaSurface)
        let pixelBuffer = try XCTUnwrap(frame.contentsAsCVPixelBuffer)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(pixelBuffer), kCVPixelFormatType_32BGRA)
        XCTAssertNotNil(CVPixelBufferGetIOSurface(pixelBuffer), "not IOSurface-backed")
        guard case let .rgba(data, _, _, _) = source.format else {
            XCTFail("not rgba")
            return
        }
        XCTAssertEqual(bgraBytes(pixelBuffer), [UInt8](data))

        let contents = try XCTUnwrap(frame.contents(alphaIsMask: false, acceptsPixelBuffer: true))
        XCTAssertTrue(contents === pixelBuffer)
    }

    // A tinted target draws only alpha ("AAAA" swizzle and a multiply colour): its surface has the alpha in every channel,
    // which shows the same with or without the swizzle (checked with CARenderer on the Mac: bit-identical to the image).
    func testTintedTargetsGetTheAlphaInEveryChannel() throws {
        let cache = ColourDiscCache(side: 64)
        let source = cache.rgba(index: 1)
        let frame = try XCTUnwrap(ItemAnimationContext.Frame(frame: source, outputs: DCTFrameOutputs(surface: true, maskSurface: false, image: false)))
        let mask = try XCTUnwrap(frame.contents(alphaIsMask: true, acceptsPixelBuffer: true))
        XCTAssertEqual(CFGetTypeID(mask), CVPixelBufferGetTypeID())
        let maskBuffer = unsafeBitCast(mask, to: CVPixelBuffer.self)
        XCTAssertFalse(maskBuffer === frame.contentsAsCVPixelBuffer, "the colour surface went to a tinted target")
        let bytes = bgraBytes(maskBuffer)
        var wrong = 0
        for y in 0 ..< 64 {
            for x in 0 ..< 64 {
                let a = ColourDiscCache.pixel(side: 64, index: 1, x: x, y: y).a
                let offset = (y * 64 + x) * 4
                if bytes[offset] != a || bytes[offset + 1] != a || bytes[offset + 2] != a || bytes[offset + 3] != a {
                    wrong += 1
                }
            }
        }
        XCTAssertEqual(wrong, 0)
        // Made once.
        XCTAssertTrue(frame.contents(alphaIsMask: true, acceptsPixelBuffer: true) === mask)
    }

    func testYuvaFrameGivesTintedSurfaceTargetsItsAlpha() throws {
        let side = 64
        var aData = Data(count: side * side)
        for i in 0 ..< side * side {
            aData[i] = UInt8(i % 256)
        }
        let yuva = AnimationCacheItemFrame(format: .yuva(
            y: AnimationCacheItemFrame.Plane(data: aData, width: side, height: side, bytesPerRow: side),
            u: AnimationCacheItemFrame.Plane(data: Data(repeating: 128, count: side * side / 4), width: side / 2, height: side / 2, bytesPerRow: side / 2),
            v: AnimationCacheItemFrame.Plane(data: Data(repeating: 128, count: side * side / 4), width: side / 2, height: side / 2, bytesPerRow: side / 2),
            a: AnimationCacheItemFrame.Plane(data: aData, width: side, height: side, bytesPerRow: side)
        ), duration: 1.0 / 30.0)
        let frame = try XCTUnwrap(ItemAnimationContext.Frame(frame: yuva))
        let mask = try XCTUnwrap(frame.contents(alphaIsMask: true, acceptsPixelBuffer: true))
        XCTAssertEqual(CFGetTypeID(mask), CVPixelBufferGetTypeID())
        let bytes = bgraBytes(unsafeBitCast(mask, to: CVPixelBuffer.self))
        var wrong = 0
        for i in 0 ..< side * side where bytes[i * 4] != UInt8(i % 256) || bytes[i * 4 + 3] != UInt8(i % 256) {
            wrong += 1
        }
        XCTAssertEqual(wrong, 0)
        // Untinted targets keep the YUVA surface, as upstream.
        XCTAssertTrue(frame.contents(alphaIsMask: false, acceptsPixelBuffer: true) === frame.contentsAsCVPixelBuffer)
    }

    func testTargetsThatTakeImagesStillGetImages() throws {
        let cache = ColourDiscCache(side: 64)
        let frame = try XCTUnwrap(ItemAnimationContext.Frame(frame: cache.rgba(index: 0), outputs: DCTFrameOutputs(surface: true, maskSurface: false, image: false)))
        let image = try XCTUnwrap(frame.contents(alphaIsMask: false, acceptsPixelBuffer: false))
        XCTAssertEqual(CFGetTypeID(image), CGImage.typeID)
        XCTAssertEqual(unsafeBitCast(image, to: CGImage.self).width, 64)
        XCTAssertTrue(frame.contents(alphaIsMask: true, acceptsPixelBuffer: false) === image, "image targets keep the image under a tint, as upstream")
    }

    func testOutputsFollowTheTargets() {
        let surfaceTarget = SurfaceTarget(takesPixelBuffers: true)
        let tinted = SurfaceTarget(takesPixelBuffers: true)
        tinted.contentsAlphaIsMask = true
        let imageTarget = SurfaceTarget(takesPixelBuffers: false)
        XCTAssertEqual(DCTFrameOutputs.forTargets([surfaceTarget]), DCTFrameOutputs(surface: true, maskSurface: false, image: false))
        XCTAssertEqual(DCTFrameOutputs.forTargets([tinted]), DCTFrameOutputs(surface: false, maskSurface: true, image: false))
        XCTAssertEqual(DCTFrameOutputs.forTargets([imageTarget]), DCTFrameOutputs.image)
        XCTAssertEqual(DCTFrameOutputs.forTargets([surfaceTarget, imageTarget]), DCTFrameOutputs(surface: true, maskSurface: false, image: true))
        XCTAssertEqual(DCTFrameOutputs.forTargets([]), DCTFrameOutputs.image)
    }

    // The invariant: over many ticks, a target that takes pixel buffers never gets an image, no ASCGImageBuffer is made,
    // and the frames come from a handful of surfaces that the pool reuses (not one per frame).
    func testTickPathGivesSurfaceTargetsFewReusedSurfacesAndNoImages() {
        let ticker = SurfaceTestTicker()
        let renderer = DCTMultiAnimationRendererImpl(tickScheduler: ticker.makeScheduler())
        let cache = ColourDiscCache(side: 64, frameCount: 30)
        let targets = (0 ..< 3).map { _ in SurfaceTarget(takesPixelBuffers: true) }
        var disposables: [Disposable] = []
        for target in targets {
            target.shouldBeAnimating = true
            disposables.append(renderer.add(target: target, cache: cache, itemId: "surface-item", unique: false, size: CGSize(width: 64.0, height: 64.0), fetch: { _ in EmptyDisposable }))
        }
        self.play(renderer: renderer, ticker: ticker, targets: targets, ticks: 5)
        let buffersBefore = liveImageBuffers()
        let surfacesBefore = DCTFrameSurfaceDiagnostics.snapshot
        let madeSurfaceFramesBefore = DCTMultiAnimationRendererDiagnostics.madeSurfaceFrames
        self.play(renderer: renderer, ticker: ticker, targets: targets, ticks: 200)

        let madeSurfaceFrames = DCTMultiAnimationRendererDiagnostics.madeSurfaceFrames - madeSurfaceFramesBefore
        XCTAssertGreaterThanOrEqual(madeSurfaceFrames, 200, "the item did not play")
        for target in targets {
            XCTAssertEqual(target.deliveredImages, 0, "a target that takes pixel buffers got a CGImage")
            XCTAssertEqual(target.deliveredOther, 0)
            XCTAssertGreaterThanOrEqual(target.deliveredPixelBuffers, 200)
            XCTAssertLessThanOrEqual(target.surfaceIds.count, 8, "\(target.surfaceIds.count) distinct surfaces for \(target.deliveredPixelBuffers) frames: the pool does not reuse them")
        }
        XCTAssertLessThan(liveImageBuffers() - buffersBefore, 2, "the tick path made image buffers")
        let surfacesAfter = DCTFrameSurfaceDiagnostics.snapshot
        XCTAssertLessThanOrEqual(surfacesAfter.made - surfacesBefore.made, 8, "the pools allocated a surface per frame")
        XCTAssertLessThanOrEqual(surfacesAfter.alive - surfacesBefore.alive, 8)
        disposables.forEach { $0.dispose() }
    }

    // A target that takes images (pattern backgrounds, file icons) on the same item as surface targets still gets images.
    func testMixedTargetsEachGetTheirForm() {
        let ticker = SurfaceTestTicker()
        let renderer = DCTMultiAnimationRendererImpl(tickScheduler: ticker.makeScheduler())
        let cache = ColourDiscCache(side: 80)
        let surfaceTarget = SurfaceTarget(takesPixelBuffers: true)
        let imageTarget = SurfaceTarget(takesPixelBuffers: false)
        var disposables: [Disposable] = []
        for target in [surfaceTarget, imageTarget] {
            target.shouldBeAnimating = true
            disposables.append(renderer.add(target: target, cache: cache, itemId: "mixed", unique: false, size: CGSize(width: 80.0, height: 80.0), fetch: { _ in EmptyDisposable }))
        }
        self.play(renderer: renderer, ticker: ticker, targets: [surfaceTarget, imageTarget], ticks: 20)
        XCTAssertEqual(surfaceTarget.deliveredImages, 0)
        XCTAssertGreaterThanOrEqual(surfaceTarget.deliveredPixelBuffers, 20)
        XCTAssertEqual(imageTarget.deliveredPixelBuffers, 0)
        XCTAssertGreaterThanOrEqual(imageTarget.deliveredImages, 20)
        disposables.forEach { $0.dispose() }
    }

    // A tint set or cleared while the animation is stopped: the frame shown is swapped for the right form at once.
    func testTintChangeSwapsTheShownSurface() throws {
        let ticker = SurfaceTestTicker()
        let renderer = DCTMultiAnimationRendererImpl(tickScheduler: ticker.makeScheduler())
        let cache = ColourDiscCache(side: 64)
        let target = SurfaceTarget(takesPixelBuffers: true)
        target.shouldBeAnimating = true
        let disposable = renderer.add(target: target, cache: cache, itemId: "tint", unique: false, size: CGSize(width: 64.0, height: 64.0), fetch: { _ in EmptyDisposable })
        self.play(renderer: renderer, ticker: ticker, targets: [target], ticks: 3)
        target.shouldBeAnimating = false
        self.spin(until: { ticker.interval == nil })

        func shownBytes() throws -> [UInt8] {
            let contents = try XCTUnwrap(target.contents.map { $0 as AnyObject })
            XCTAssertEqual(CFGetTypeID(contents), CVPixelBufferGetTypeID())
            return bgraBytes(unsafeBitCast(contents, to: CVPixelBuffer.self))
        }
        func isAlphaOnly(_ bytes: [UInt8]) -> Bool {
            for i in stride(from: 0, to: bytes.count, by: 4) where bytes[i] != bytes[i + 3] || bytes[i + 2] != bytes[i + 3] {
                return false
            }
            return true
        }
        XCTAssertFalse(isAlphaOnly(try shownBytes()), "precondition: a colour frame is shown")

        let before = target.delivered
        target.contentsAlphaIsMask = true
        self.spin(until: { target.delivered > before }, timeout: 2.0)
        XCTAssertTrue(isAlphaOnly(try shownBytes()), "a tinted target kept the colour surface")

        let beforeClear = target.delivered
        target.contentsAlphaIsMask = false
        self.spin(until: { target.delivered > beforeClear }, timeout: 2.0)
        XCTAssertFalse(isAlphaOnly(try shownBytes()), "an untinted target kept the alpha surface (a white silhouette)")
        disposable.dispose()
    }

    func testFirstFrameImageReportsMissSeparatelyFromTerminalImage() {
        let renderer = DCTMultiAnimationRendererImpl(tickScheduler: SurfaceTestTicker().makeScheduler())
        let cache = ColourDiscCache(side: 64)
        cache.reportsCacheMiss = true
        var finalFlags: [Bool] = []
        var widths: [Int?] = []
        let request = renderer.loadFirstFrameAsImage(cache: cache, itemId: "cold", size: CGSize(width: 64, height: 64), fetch: nil, completion: { image, isFinal in
            widths.append(image?.width)
            finalFlags.append(isFinal)
        })
        self.spin(until: { finalFlags.last == true })
        request.dispose()
        XCTAssertEqual(finalFlags, [false, true])
        XCTAssertEqual(widths, [nil, 64])
    }

    func testFirstFramePathsGiveSurfaceTargetsSurfaces() {
        let renderer = DCTMultiAnimationRendererImpl(tickScheduler: SurfaceTestTicker().makeScheduler())
        let cache = ColourDiscCache(side: 64)
        let syncTarget = SurfaceTarget(takesPixelBuffers: true)
        XCTAssertTrue(renderer.loadFirstFrameSynchronously(target: syncTarget, cache: cache, itemId: "first", size: CGSize(width: 64.0, height: 64.0)))
        XCTAssertEqual(syncTarget.contents.map { CFGetTypeID($0 as CFTypeRef) }, CVPixelBufferGetTypeID())

        let asyncTarget = SurfaceTarget(takesPixelBuffers: true)
        var done = false
        let disposable = renderer.loadFirstFrame(target: asyncTarget, cache: cache, itemId: "first", size: CGSize(width: 64.0, height: 64.0), fetch: nil, completion: { _, _ in
            done = true
        })
        self.spin(until: { done })
        XCTAssertEqual(asyncTarget.contents.map { CFGetTypeID($0 as CFTypeRef) }, CVPixelBufferGetTypeID())
        disposable.dispose()

        // The image the caller asked for stays an image.
        let beforeImages = DCTMultiAnimationRendererDiagnostics.madeImageOnlyFrames
        var image: CGImage?
        var imageDone = false
        let imageDisposable = renderer.loadFirstFrameAsImage(cache: cache, itemId: "first", size: CGSize(width: 64.0, height: 64.0), fetch: nil, completion: { value in
            image = value
            imageDone = true
        })
        self.spin(until: { imageDone })
        XCTAssertEqual(image?.width, 64)
        XCTAssertGreaterThan(DCTMultiAnimationRendererDiagnostics.madeImageOnlyFrames, beforeImages)
        imageDisposable.dispose()
    }

    func testSurfacesAreTaggedWithTheImageColourSpaceAndCounted() throws {
        let pools = BgraPixelBufferPools()
        let before = DCTFrameSurfaceDiagnostics.snapshot
        var buffer: CVPixelBuffer? = pools.makeBuffer(width: 48, height: 48)
        let surface = try XCTUnwrap(buffer.flatMap { CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() })
        let tag = IOSurfaceCopyValue(surface, kIOSurfaceColorSpace)
        let expected = pools.colorSpace.copyPropertyList()
        XCTAssertNotNil(tag, "an untagged surface is read as sRGB; the frame images are \(pools.colorSpace)")
        if let tag, let expected {
            XCTAssertTrue(CFEqual(tag, expected))
        }
        XCTAssertEqual(DCTFrameSurfaceDiagnostics.snapshot.made - before.made, 1)
        XCTAssertEqual(DCTFrameSurfaceDiagnostics.snapshot.alive - before.alive, 1)

        // Given back and handed out again: the same surface, not counted twice.
        let id = IOSurfaceGetID(surface)
        buffer = nil
        let again = pools.makeBuffer(width: 48, height: 48)
        let againId = again.flatMap { CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() }.map { IOSurfaceGetID($0) }
        XCTAssertEqual(againId, id, "the pool did not reuse the free surface")
        XCTAssertEqual(DCTFrameSurfaceDiagnostics.snapshot.made - before.made, 1)
        _ = again
    }

    func testFlushFreesTheFreeSurfaces() {
        let pools = BgraPixelBufferPools()
        // The shared pools answer the memory warning too: let their free surfaces go first.
        BgraPixelBufferPools.shared.flush()
        let before = DCTFrameSurfaceDiagnostics.snapshot
        autoreleasepool {
            var buffers: [CVPixelBuffer] = []
            for _ in 0 ..< 4 {
                if let buffer = pools.makeBuffer(width: 40, height: 40) {
                    buffers.append(buffer)
                }
            }
            XCTAssertEqual(buffers.count, 4)
            XCTAssertEqual(DCTFrameSurfaceDiagnostics.snapshot.alive - before.alive, 4)
            buffers.removeAll()
        }
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        self.spin(until: { DCTFrameSurfaceDiagnostics.snapshot.alive <= before.alive }, timeout: 2.0)
        XCTAssertLessThanOrEqual(DCTFrameSurfaceDiagnostics.snapshot.alive, before.alive, "free surfaces outlived a memory warning")
        XCTAssertEqual(pools.poolCount, 0)
    }

    // Code that draws a layer tree on the CPU (`render(in:)`: "share messages as an image" in ChatQrCodeScreen) draws
    // the emoji from its IOSurface, which is what the emoji layers show in the simulator. (A CVPixelBuffer is not drawn
    // by `render(in:)` in the iOS simulator; on device the layers keep the pixel buffer, as upstream's YUVA frames.)
    func testCpuRenderingDrawsSurfaceContents() throws {
        let cache = ColourDiscCache(side: 64)
        let frame = try XCTUnwrap(ItemAnimationContext.Frame(frame: cache.rgba(index: 0), outputs: DCTFrameOutputs(surface: true, maskSurface: false, image: false)))
        let pixelBuffer = try XCTUnwrap(frame.contentsAsCVPixelBuffer)
        let surface = try XCTUnwrap(CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue())
        let expected = ColourDiscCache.pixel(side: 64, index: 0, x: 32, y: 32)
        for (name, contents) in [("surface", surface as AnyObject)] {
            let layer = CALayer()
            layer.frame = CGRect(x: 0.0, y: 0.0, width: 64.0, height: 64.0)
            layer.contents = contents
            var bytes = [UInt8](repeating: 0, count: 64 * 64 * 4)
            bytes.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64 * 4, space: BgraPixelBufferPools.shared.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
                    return
                }
                layer.render(in: context)
            }
            let centre = (32 * 64 + 32) * 4
            XCTAssertEqual(bytes[centre + 3], expected.a, "\(name): render(in:) did not draw the surface")
            XCTAssertLessThanOrEqual(abs(Int(bytes[centre + 2]) - Int(expected.r)), 2, name)
            XCTAssertLessThanOrEqual(abs(Int(bytes[centre + 1]) - Int(expected.g)), 2, name)
            XCTAssertEqual(bytes[3], 0, "\(name): the corner is not transparent")
        }
    }
}
