import Foundation
import UIKit
import XCTest
import AsyncDisplayKit
import AnimationCache
@testable import DCTMultiAnimationRendererImpl

// The memory log's "Memory bitmap holders" line: what the renderer and the layer trees hold of the leaking site's buffers.
final class DCTBitmapHolderDiagnosticsTests: XCTestCase {
    private func makeImage(side: Int) -> CGImage? {
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        return context?.makeImage()
    }

    func testGroupsAreSortedAndFormatted() {
        var census = DCTLayerContentsCensus(bufferLength: 16384)
        let a = NSObject()
        let b = NSObject()
        census.add(imageId: ObjectIdentifier(a), width: 64, height: 64, layerClass: "InlineStickerItemLayer", owner: "Status.View")
        census.add(imageId: ObjectIdentifier(a), width: 64, height: 64, layerClass: "InlineStickerItemLayer", owner: "Status.View")
        census.add(imageId: ObjectIdentifier(b), width: 64, height: 64, layerClass: "CALayer", owner: "Cell")
        XCTAssertEqual(census.matchingLayers, 3)
        XCTAssertEqual(census.distinctImages, 2)
        XCTAssertEqual(census.topGroups(5), "64x64 InlineStickerItemLayer in Status.View x2 | 64x64 CALayer in Cell x1")
        XCTAssertEqual(census.topGroups(1), "64x64 InlineStickerItemLayer in Status.View x2")
        XCTAssertEqual(census.topGroups(0), "")
    }

    func testMatchesOnlyTheSiteLength() {
        let census = DCTLayerContentsCensus(bufferLength: 16384)
        XCTAssertTrue(census.matches(bytesPerRow: 256, height: 64))
        XCTAssertFalse(census.matches(bytesPerRow: 320, height: 64))
        XCTAssertFalse(DCTLayerContentsCensus(bufferLength: 0).matches(bytesPerRow: 0, height: 0))
    }

    func testRendererSummary() {
        var census = DCTRendererCensus()
        census.liveFrames = 7
        census.madeFrames = 900
        census.addContext(width: 64, height: 64, isPlaying: true, hasCurrentFrame: true, isLoading: false)
        census.addContext(width: 64, height: 64, isPlaying: false, hasCurrentFrame: true, isLoading: false)
        census.addContext(width: 80, height: 80, isPlaying: true, hasCurrentFrame: false, isLoading: true)
        census.addTarget(isAlive: true, isOnWindow: true, isAnimating: true)
        census.addTarget(isAlive: true, isOnWindow: false, isAnimating: true)
        census.addTarget(isAlive: false, isOnWindow: false, isAnimating: false)
        XCTAssertEqual(census.summary, "frames live 7 made 900; contexts 3 (playing 2, with frame 2, loading 1) 64x64:2/1p 80x80:1/1p; targets 3 (dead 1, off-window 1, animating off-window 1)")
    }

    func testLayerWalkFindsImagesOfTheLengthWithTheirOwners() throws {
        let image = try XCTUnwrap(self.makeImage(side: 64))
        let other = try XCTUnwrap(self.makeImage(side: 40))
        let root = CALayer()
        let view = UIView()
        root.addSublayer(view.layer)
        let a = CALayer()
        a.contents = image
        view.layer.addSublayer(a)
        let b = CALayer()
        b.contents = image
        root.addSublayer(b)
        let c = CALayer()
        c.contents = other
        root.addSublayer(c)
        let masked = CALayer()
        let mask = CALayer()
        mask.contents = image
        masked.mask = mask
        root.addSublayer(masked)

        let census = DCTBitmapHolderDiagnostics.censusLayers(roots: [root], bufferLength: image.bytesPerRow * image.height, layerLimit: 1000)
        XCTAssertEqual(census.layersScanned, 7)
        XCTAssertFalse(census.truncated)
        XCTAssertEqual(census.matchingLayers, 3)
        XCTAssertEqual(census.distinctImages, 1)
        let top = census.topGroups(5)
        XCTAssertTrue(top.contains("64x64 QuartzCore.CALayer in UIKit.UIView x1") || top.contains("64x64 CALayer in UIView x1"), top)

        let cut = DCTBitmapHolderDiagnostics.censusLayers(roots: [root], bufferLength: image.bytesPerRow * image.height, layerLimit: 3)
        XCTAssertTrue(cut.truncated)
        XCTAssertEqual(cut.layersScanned, 3)
    }

    func testAttachmentFollowsSuperlayers() {
        let root = CALayer()
        let middle = CALayer()
        let leaf = CALayer()
        root.addSublayer(middle)
        middle.addSublayer(leaf)
        let roots: Set<ObjectIdentifier> = [ObjectIdentifier(root)]
        XCTAssertTrue(DCTBitmapHolderDiagnostics.isAttached(leaf, roots: roots))
        middle.removeFromSuperlayer()
        XCTAssertFalse(DCTBitmapHolderDiagnostics.isAttached(leaf, roots: roots))
    }

    func testReportLine() {
        var renderers = DCTRendererCensus()
        renderers.liveFrames = 3
        var layers = DCTLayerContentsCensus(bufferLength: 16384)
        layers.noteScanned()
        layers.add(imageId: ObjectIdentifier(NSObject()), width: 64, height: 64, layerClass: "L", owner: "O")
        let line = DCTBitmapHolderDiagnostics.formatReport(renderers: renderers, layers: layers, windows: 2, siteLiveEstimate: 3208)
        XCTAssertEqual(line, "frames live 3 made 0; contexts 0 (playing 0, with frame 0, loading 0); targets 0 (dead 0, off-window 0, animating off-window 0); layers scanned 1 in 2 windows; 16384 B images on layers 1 (distinct 1) of site live~3208; top: 64x64 L in O x1")
    }

    // The top site names the length and sampled counts of the site that holds the most.
    func testTopSiteReportsTheLargestHolder() {
        var held: [ASCGImageBuffer] = []
        for _ in 0 ..< 800 {
            if let buffer = ASCGImageBuffer(length: 20_000) {
                held.append(buffer)
            }
        }
        var length: Int = 0
        var live: Int64 = 0
        var made: Int64 = 0
        XCTAssertTrue(ASCGImageBufferTopSite(&length, &live, &made))
        XCTAssertEqual(length, 20_000)
        XCTAssertGreaterThanOrEqual(live, 80)
        XCTAssertGreaterThanOrEqual(made, live)
        XCTAssertEqual(ASCGImageBufferSiteSampleEvery(), 8)
        held.removeAll()
    }

    // A Frame counts itself while alive.
    func testFramesAreCounted() {
        let before = DCTMultiAnimationRendererDiagnostics.liveFrames
        let madeBefore = DCTMultiAnimationRendererDiagnostics.madeFrames
        var frame: ItemAnimationContext.Frame? = ItemAnimationContext.Frame(frame: AnimationCacheItemFrame(format: .rgba(data: Data(count: 16 * 16 * 4), width: 16, height: 16, bytesPerRow: 16 * 4), duration: 1.0 / 30.0))
        XCTAssertNotNil(frame)
        XCTAssertEqual(DCTMultiAnimationRendererDiagnostics.liveFrames, before + 1)
        XCTAssertEqual(DCTMultiAnimationRendererDiagnostics.madeFrames, madeBefore + 1)
        frame = nil
        XCTAssertEqual(DCTMultiAnimationRendererDiagnostics.liveFrames, before)
        let _ = frame
    }
}
