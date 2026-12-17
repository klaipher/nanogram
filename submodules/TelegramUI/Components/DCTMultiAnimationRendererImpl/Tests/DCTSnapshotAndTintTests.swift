import Foundation
import UIKit
import XCTest
import CoreVideo
import IOSurface
import SwiftSignalKit
import AnimationCache
import MultiAnimationRenderer
@testable import DCTMultiAnimationRendererImpl

private let solidSide = 32

/// Opaque frames of one colour (premultiplied BGRA bytes: 40, 40, 200, 255 is red).
private final class SolidRedCache: AnimationCache {
    func frame() -> AnimationCacheItemFrame {
        var data = Data(count: solidSide * solidSide * 4)
        for i in 0 ..< solidSide * solidSide {
            data[i * 4 + 0] = 40
            data[i * 4 + 1] = 40
            data[i * 4 + 2] = 200
            data[i * 4 + 3] = 255
        }
        return AnimationCacheItemFrame(format: .rgba(data: data, width: solidSide, height: solidSide, bytesPerRow: solidSide * 4), duration: 1.0 / 30.0)
    }

    func makeItem() -> AnimationCacheItem {
        var index = -1
        return AnimationCacheItem(numFrames: 4, advanceImpl: { [weak self] _, _ in
            guard let self else {
                return nil
            }
            index += 1
            return AnimationCacheItem.AdvanceResult(frame: self.frame(), didLoop: false)
        }, resetImpl: {
            index = -1
        })
    }

    func get(sourceId: String, size: CGSize, fetch: @escaping (AnimationCacheFetchOptions) -> Disposable) -> Signal<AnimationCacheItemResult, NoError> {
        return .single(AnimationCacheItemResult(item: self.makeItem(), isFinal: true))
    }

    func getFirstFrameSynchronously(sourceId: String, size: CGSize) -> AnimationCacheItem? {
        return nil
    }

    func getFirstFrame(queue: Queue, sourceId: String, size: CGSize, fetch: ((AnimationCacheFetchOptions) -> Disposable)?, completion: @escaping (AnimationCacheItemResult) -> Void) -> Disposable {
        completion(AnimationCacheItemResult(item: nil, isFinal: true))
        return EmptyDisposable
    }
}

private final class PixelBufferTarget: MultiAnimationRenderTarget {
    var delivered: [AnyObject] = []

    override var acceptsPixelBufferContents: Bool {
        return true
    }

    override func transitionToContents(_ contents: AnyObject, didLoop: Bool) {
        self.delivered.append(contents)
        self.contents = contents
    }
}

private final class Ticker {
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

/// The centre pixel (b, g, r, a) of a surface as a layer holds it.
private func centrePixel(_ contents: AnyObject) -> [UInt8]? {
    guard let image = dctSnapshotImage(fromContents: contents), let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else {
        return nil
    }
    let offset = (image.height / 2) * image.bytesPerRow + (image.width / 2) * 4
    return [bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]]
}

/// A layer that holds surfaces as the emoji layers do and draws an image of them in `render(in:)`.
private final class SurfaceHoldingLayer: CALayer {
    var useHelper = true

    override func render(in ctx: CGContext) {
        if self.useHelper {
            dctRenderWithImageContents(contents: self.contents, setRawContents: { super.contents = $0 }, render: { super.render(in: ctx) })
        } else {
            super.render(in: ctx)
        }
    }
}

private func delivered(of object: AnyObject) -> String {
    if CFGetTypeID(object as CFTypeRef) == CVPixelBufferGetTypeID() {
        let buffer = unsafeBitCast(object, to: CVPixelBuffer.self)
        return "pixel buffer format \(CVPixelBufferGetPixelFormatType(buffer)) planar \(CVPixelBufferIsPlanar(buffer))"
    }
    return "\(type(of: object))"
}

final class DCTSnapshotAndTintTests: XCTestCase {
    private func spin(until condition: () -> Bool, timeout: Double = 5.0) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
    }

    // Tint removed: the colour surface is on the layer when the setter returns, not on a later turn.
    func testTintRemovalSwapsContentsInTheSameTurn() throws {
        let ticker = Ticker()
        let renderer = DCTMultiAnimationRendererImpl(tickScheduler: ticker.makeScheduler())
        let target = PixelBufferTarget()
        target.contentsAlphaIsMask = true
        target.shouldBeAnimating = true
        let disposable = renderer.add(target: target, cache: SolidRedCache(), itemId: "solid", unique: false, size: CGSize(width: solidSide, height: solidSide), fetch: { _ in EmptyDisposable })
        self.spin(until: { ticker.interval != nil })
        ticker.fire()
        self.spin(until: { renderer.pendingFrameLoadsForTesting == 0 && !target.delivered.isEmpty })
        target.shouldBeAnimating = false
        self.spin(until: { ticker.interval == nil })

        let masked = try XCTUnwrap(target.delivered.last)
        defer {
            disposable.dispose()
        }
        let maskedPixel = try XCTUnwrap(centrePixel(masked), "not a BGRA surface: \(CFCopyTypeIDDescription(CFGetTypeID(masked as CFTypeRef)) as String? ?? "?") \(delivered(of: masked))")
        XCTAssertEqual(maskedPixel[0], maskedPixel[2], "the surface under a tint is not the alpha surface")

        let count = target.delivered.count
        target.contentsAlphaIsMask = false
        XCTAssertGreaterThan(target.delivered.count, count, "the colour surface was not delivered synchronously")
        let colour = try XCTUnwrap(target.delivered.last)
        let colourPixel = try XCTUnwrap(centrePixel(colour))
        XCTAssertEqual(colourPixel[2], 200)
        XCTAssertEqual(colourPixel[0], 40)
    }

    func testRenderInDrawsASurfaceLayersContents() throws {
        let data = Data((0 ..< solidSide * solidSide).flatMap { _ in [UInt8(40), UInt8(40), UInt8(200), UInt8(255)] })
        let pixelBuffer = try XCTUnwrap(makeBgraFrameSurface(data: data, width: solidSide, height: solidSide, bytesPerRow: solidSide * 4, alphaOnly: false))
        let layer = SurfaceHoldingLayer()
        layer.frame = CGRect(x: 0, y: 0, width: solidSide, height: solidSide)
        let surface = try XCTUnwrap(CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue())
        layer.contents = surface

        var bytes = [UInt8](repeating: 0, count: solidSide * solidSide * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: solidSide, height: solidSide, bitsPerComponent: 8, bytesPerRow: solidSide * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            layer.render(in: context)
        }
        let centre = (solidSide / 2 * solidSide + solidSide / 2) * 4
        XCTAssertEqual(bytes[centre + 3], 255, "render(in:) drew nothing for a surface")
        XCTAssertGreaterThan(bytes[centre + 2], bytes[centre + 0], "not the frame's colour")
        // The surface is back as the layer's contents afterwards.
        XCTAssertTrue(layer.contents.map { $0 as AnyObject === surface as AnyObject } ?? false)
    }

    // The reply pattern tiles of a message are plain layers that get a surface copied to them: their snapshot has the pattern.
    func testPatternTileLayerDrawsItsSurfaceInRenderIn() throws {
        let data = Data((0 ..< solidSide * solidSide).flatMap { _ in [UInt8(40), UInt8(40), UInt8(200), UInt8(255)] })
        let pixelBuffer = try XCTUnwrap(makeBgraFrameSurface(data: data, width: solidSide, height: solidSide, bytesPerRow: solidSide * 4, alphaOnly: false))
        let surface = try XCTUnwrap(CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue())
        let layer = DCTSurfaceSnapshotSimpleLayer()
        layer.frame = CGRect(x: 0, y: 0, width: solidSide, height: solidSide)
        layer.contents = surface

        var bytes = [UInt8](repeating: 0, count: solidSide * solidSide * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: solidSide, height: solidSide, bitsPerComponent: 8, bytesPerRow: solidSide * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            layer.render(in: context)
        }
        let centre = (solidSide / 2 * solidSide + solidSide / 2) * 4
        XCTAssertEqual(bytes[centre + 3], 255, "render(in:) drew nothing for the pattern surface")
        XCTAssertGreaterThan(bytes[centre + 2], bytes[centre + 0])
        XCTAssertTrue(layer.contents.map { $0 as AnyObject === surface as AnyObject } ?? false, "the surface is back")
    }

    // App code renders PARENT layers (a message bubble, a quote, a share image): the surface layers inside them (inline
    // emoji, the keyboard's items, reply pattern tiles) must draw their surface through the parent's `render(in:)`.
    func testRenderInOfAParentLayerDrawsTheSurfaceLayersInside() throws {
        let data = Data((0 ..< solidSide * solidSide).flatMap { _ in [UInt8(40), UInt8(40), UInt8(200), UInt8(255)] })
        let pixelBuffer = try XCTUnwrap(makeBgraFrameSurface(data: data, width: solidSide, height: solidSide, bytesPerRow: solidSide * 4, alphaOnly: false))
        let surface = try XCTUnwrap(CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue())

        let parent = CALayer()
        parent.frame = CGRect(x: 0, y: 0, width: solidSide * 2, height: solidSide)
        let middle = CALayer()
        middle.frame = parent.bounds
        parent.addSublayer(middle)
        let emoji = SurfaceHoldingLayer()
        emoji.frame = CGRect(x: 0, y: 0, width: solidSide, height: solidSide)
        emoji.contents = surface
        middle.addSublayer(emoji)
        let tile = DCTSurfaceSnapshotSimpleLayer()
        tile.frame = CGRect(x: solidSide, y: 0, width: solidSide, height: solidSide)
        tile.contents = surface
        middle.addSublayer(tile)

        let width = solidSide * 2
        var bytes = [UInt8](repeating: 0, count: width * solidSide * 4)
        bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: solidSide, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
                return XCTFail("Cannot create the snapshot bitmap context")
            }
            parent.render(in: context)
        }
        for x in [solidSide / 2, solidSide + solidSide / 2] {
            let centre = (solidSide / 2 * width + x) * 4
            XCTAssertEqual(bytes[centre + 3], 255, "the parent's render(in:) drew nothing for the surface layer at x \(x)")
            XCTAssertGreaterThan(bytes[centre + 2], bytes[centre + 0])
        }
        XCTAssertTrue(emoji.contents.map { $0 as AnyObject === surface as AnyObject } ?? false, "the surface is back")
        XCTAssertTrue(tile.contents.map { $0 as AnyObject === surface as AnyObject } ?? false, "the surface is back")
    }

    // Off the main thread the layer is not touched (the swap would change the model layer under the renderer): it draws as it is.
    func testRenderOffTheMainThreadLeavesTheContentsAlone() throws {
        let data = Data((0 ..< solidSide * solidSide).flatMap { _ in [UInt8(40), UInt8(40), UInt8(200), UInt8(255)] })
        let pixelBuffer = try XCTUnwrap(makeBgraFrameSurface(data: data, width: solidSide, height: solidSide, bytesPerRow: solidSide * 4, alphaOnly: false))
        let surface = try XCTUnwrap(CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue())
        var swaps = 0
        let done = expectation(description: "rendered off the main thread")
        DispatchQueue.global().async {
            dctRenderWithImageContents(contents: surface, setRawContents: { _ in swaps += 1 }, render: {})
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(swaps, 0)
    }

    func testSnapshotImageOfAnythingElseIsNil() {
        XCTAssertNil(dctSnapshotImage(fromContents: nil))
        XCTAssertNil(dctSnapshotImage(fromContents: "text"))
    }
}
