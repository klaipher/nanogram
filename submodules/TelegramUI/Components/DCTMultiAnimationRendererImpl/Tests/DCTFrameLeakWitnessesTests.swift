import Foundation
import UIKit
import XCTest
import AsyncDisplayKit
import AnimationCache
import Display
import MultiAnimationRenderer
@testable import DCTMultiAnimationRendererImpl

// The memory log's leak witnesses (DCTFrameLeakWitnesses): the retain-count calibration, the checks of kept frames,
// and the search that names who holds a frame's image.
final class DCTFrameLeakWitnessesTests: XCTestCase {
    private func makeStore() -> DCTFrameLeakWitnesses {
        var config = DCTFrameLeakWitnesses.Config()
        config.admitLengths = 1 ... 1_000_000
        config.admissionInterval = 0.0
        config.minimumAge = 1.0
        // Deaths are recorded at 0 s; the report's own check runs at 10 s, when they are due.
        return DCTFrameLeakWitnesses(config: config, clock: { 10.0 })
    }

    // Made in a pool, like a frame made on the loading queue: no autoreleased reference to its image is left behind.
    private func makeFrame(side: Int) -> ItemAnimationContext.Frame? {
        return autoreleasepool {
            self.makeFrameInPool(side: side)
        }
    }

    @inline(never)
    private func makeFrameInPool(side: Int) -> ItemAnimationContext.Frame? {
        return ItemAnimationContext.Frame(frame: AnimationCacheItemFrame(format: .rgba(data: Data(count: side * side * 4), width: side, height: side, bytesPerRow: side * 4), duration: 1.0 / 30.0))
    }

    // A bitmap made the way frames make theirs (DrawingContext, so ASCGImageBuffer backs it and can be watched), handed
    // to `store` as a frame that died; nothing in the test keeps a reference unless `keep` does.
    // In a pool: making the image leaves autoreleased references to it, which a frame that died on the main queue has
    // no more.
    private func recordDeath(store: DCTFrameLeakWitnesses, side: Int, keep: (CGImage) -> Void = { _ in }) -> Int {
        return autoreleasepool {
            self.recordDeathInPool(store: store, side: side, keep: keep)
        }
    }

    @inline(never)
    private func recordDeathInPool(store: DCTFrameLeakWitnesses, side: Int, keep: (CGImage) -> Void) -> Int {
        guard let context = DrawingContext(size: CGSize(width: CGFloat(side), height: CGFloat(side)), scale: 1.0, opaque: false, clear: true) else {
            XCTFail("no context")
            return 0
        }
        let bytesAddress = UInt(bitPattern: context.bytes)
        guard let image = context.generateImage()?.cgImage else {
            XCTFail("no image")
            return 0
        }
        keep(image)
        store.record(image: image, bytesAddress: bytesAddress, origin: .tick, itemId: "item-1234567890abcdef", shown: DCTFrameShownState(), excess: DCTImageCounts(uiImage: 0, image: 0, provider: 0), onTarget: .no, now: 0.0)
        return image.bytesPerRow * image.height
    }

    private func makeWitness(keep: (CGImage) -> Void = { _ in }) -> DCTLeakWitness? {
        return autoreleasepool {
            self.makeWitnessInPool(keep: keep)
        }
    }

    @inline(never)
    private func makeWitnessInPool(keep: (CGImage) -> Void) -> DCTLeakWitness? {
        guard let image = DrawingContext(size: CGSize(width: 20.0, height: 20.0), scale: 1.0, opaque: false, clear: true)?.generateImage()?.cgImage else {
            return nil
        }
        keep(image)
        return DCTLeakWitness(image: image, watchSlot: -1, origin: .tick, itemId: "", targets: [], shownOffMain: false, diedAt: 0.0, excessAtDeath: DCTImageCounts(uiImage: 0, image: 0, provider: 0), onTargetAtDeath: .no)
    }

    // Calibration: a witness's image nothing else holds counts exactly the baseline; another reference counts one more.
    func testWitnessBaselineMatchesAnUnheldImage() throws {
        let baseline = DCTImageRetainCounts.witnessBaseline
        XCTAssertGreaterThanOrEqual(baseline.image, 1)
        XCTAssertGreaterThanOrEqual(baseline.provider, 1)
        let unheld = try XCTUnwrap(self.makeWitness())
        XCTAssertEqual(try XCTUnwrap(unheld.currentCounts()) - baseline, DCTImageCounts(uiImage: 0, image: 0, provider: 0))
        var kept: CGImage?
        let held = try XCTUnwrap(self.makeWitness(keep: { kept = $0 }))
        XCTAssertEqual(try XCTUnwrap(held.currentCounts()) - baseline, DCTImageCounts(uiImage: 0, image: 1, provider: 0))
        XCTAssertNotNil(kept)
    }

    private func withFrameStore(_ f: (DCTFrameLeakWitnesses) throws -> Void) rethrows {
        let store = self.makeStore()
        DCTFrameLeakWitnesses.frameStore = store
        defer {
            DCTFrameLeakWitnesses.frameStore = DCTFrameLeakWitnesses.shared
        }
        try f(store)
    }

    // Calibration at a frame's death: a frame whose image nothing else holds is counted with no extra reference (the
    // frame baseline is what such an image counts); one whose image is kept elsewhere with one more.
    func testFrameDeathsAreCalibrated() throws {
        let baseline = DCTImageRetainCounts.frameBaseline
        XCTAssertGreaterThanOrEqual(baseline.uiImage, 1)
        XCTAssertGreaterThanOrEqual(baseline.image, 1)
        XCTAssertGreaterThanOrEqual(baseline.provider, 1)
        try self.withFrameStore { store in
            do {
                let frame = try XCTUnwrap(self.makeFrame(side: 23))
                let _ = frame
            }
            var kept: CGImage?
            do {
                let frame = try XCTUnwrap(self.makeFrame(side: 21))
                kept = autoreleasepool { frame.contentsAsImage?.cgImage }
            }
            let summary = store.deathsSummary(top: 64)
            XCTAssertTrue(summary.contains("23x23 other - never-shown img+0 prov+0 x1"), summary)
            XCTAssertTrue(summary.contains("21x21 other - never-shown img+1 prov+0 x1"), summary)
            XCTAssertNotNil(kept)
        }
    }

    private final class ContentsTarget: MultiAnimationRenderTarget {
        override func transitionToContents(_ contents: AnyObject, didLoop: Bool) {
            self.contents = contents
        }
    }

    // A frame shown on a target that still shows it when the frame dies is "on-target", with the target's reference; once
    // the target shows the next frame, the previous one dies "off-target" with no extra reference.
    func testFrameDeathOnATargetIsNamed() throws {
        let target = ContentsTarget()
        let host = CALayer()
        host.addSublayer(target)
        try self.withFrameStore { store in
            // Shown in a pool, as the main queue drains one after each hand-off.
            do {
                let frame = try XCTUnwrap(self.makeFrame(side: 60))
                autoreleasepool {
                    ItemAnimationContext.show(frame, on: target, didLoop: false)
                }
            }
            var frame: ItemAnimationContext.Frame? = try XCTUnwrap(self.makeFrame(side: 58))
            autoreleasepool {
                if let value = frame {
                    ItemAnimationContext.show(value, on: target, didLoop: false)
                }
            }
            target.contents = nil
            frame = nil
            let summary = store.deathsSummary(top: 64)
            XCTAssertTrue(summary.contains("60x60 other DCTFrameLeakWitnessesTests.ContentsTarget on-target img+1 prov+0 x1"), summary)
            XCTAssertTrue(summary.contains("58x58 other DCTFrameLeakWitnessesTests.ContentsTarget off-target img+0 prov+0 x1"), summary)
            let counters = try XCTUnwrap(store.counters(length: 60 * 4 * 60))
            XCTAssertEqual(counters.deaths, 1)
            XCTAssertEqual(counters.deathsOnTarget, 1)
            XCTAssertEqual(counters.admitted, 1)
            XCTAssertNil(frame)
        }
    }

    // Released: nothing else held the image, and the buffer was freed once the witness let go.
    func testUnheldWitnessIsReleasedAndItsBufferFreed() throws {
        let store = self.makeStore()
        let length = self.recordDeath(store: store, side: 20)
        store.evaluate(now: 0.5)
        XCTAssertEqual(store.counters(length: length)?.released, 0, "checked before the minimum age")
        store.evaluate(now: 2.0)
        let counters = try XCTUnwrap(store.counters(length: length))
        XCTAssertEqual(counters.admitted, 1)
        XCTAssertEqual(counters.notWatched, 0)
        XCTAssertEqual(counters.released, 1)
        XCTAssertEqual(counters.held, 0)
        XCTAssertEqual(counters.bytesOutliveImage, 0)
    }

    // Bytes outlive image: the image was not held, but its data provider was, so the buffer stayed alive after the
    // witness let the image go.
    func testBytesHeldBelowTheImageAreReported() throws {
        let store = self.makeStore()
        var provider: CGDataProvider?
        let length = self.recordDeath(store: store, side: 20, keep: { image in
            provider = image.dataProvider
        })
        store.evaluate(now: 2.0)
        var counters = try XCTUnwrap(store.counters(length: length))
        XCTAssertEqual(counters.bytesOutliveImage, 1)
        XCTAssertEqual(store.witnesses(length: length).bytesOutlive.count, 1)
        provider = nil
        store.evaluate(now: 3.0)
        counters = try XCTUnwrap(store.counters(length: length))
        XCTAssertEqual(counters.bytesFreedLater, 1)
        XCTAssertNil(provider)
    }

    private func fullReport(store: DCTFrameLeakWitnesses, length: Int, windowLayers: [CALayer], targets: [MultiAnimationRenderTarget] = []) -> [String] {
        return DCTBitmapHolderDiagnostics.fullReport(windowLayers: windowLayers, sites: [DCTBitmapSite(length: length, liveEstimate: 800)], layerLimit: 10_000, witnesses: store, targets: (targets, 0))
    }

    private func witnessLine(_ lines: [String]) -> String {
        return lines.first(where: { $0.hasPrefix("Memory bitmap witnesses") }) ?? ""
    }

    // Held, and found as a layer's contents, with the owner chain up to the window.
    func testHeldWitnessIsFoundOnALayer() throws {
        let store = self.makeStore()
        let window = CALayer()
        let container = CALayer()
        window.addSublayer(container)
        let holder = CALayer()
        container.addSublayer(holder)
        let length = self.recordDeath(store: store, side: 20, keep: { image in
            holder.contents = image
        })
        let lines = self.fullReport(store: store, length: length, windowLayers: [window])
        let line = self.witnessLine(lines)
        XCTAssertEqual(store.counters(length: length)?.held, 1, line)
        XCTAssertTrue(line.contains("HELD 1"), line)
        XCTAssertTrue(line.contains("FOUND: contents of CALayer < CALayer < window CALayer"), line)
        XCTAssertTrue(line.contains("…1234567890abcdef"), line)
        XCTAssertTrue(line.contains("now img+1"), line)
        XCTAssertTrue(lines.contains(where: { $0.hasPrefix("Memory bitmap targets: live 0") }), lines.joined(separator: "\n"))
    }

    // Held by an animation's value (a contents cross-fade's fromValue) on a layer whose contents are something else.
    func testHeldWitnessIsFoundInAnAnimation() throws {
        let store = self.makeStore()
        let window = CALayer()
        let animated = CALayer()
        window.addSublayer(animated)
        let length = self.recordDeath(store: store, side: 20, keep: { image in
            let animation = CABasicAnimation(keyPath: "contents")
            animation.fromValue = image
            animation.duration = 1000.0
            animated.add(animation, forKey: "fade")
        })
        let line = self.witnessLine(self.fullReport(store: store, length: length, windowLayers: [window]))
        XCTAssertTrue(line.contains("FOUND: animation \"fade\" CABasicAnimation(contents).fromValue of CALayer < window CALayer"), line)
    }

    // The search never asks Core Animation for presentation layers: that copies each layer through `init(layer:)`, which
    // a layer class may not implement (MediaPlayerNodeLayer traps; TestFlight 202612170103 crashed in a video preview).
    func testSearchDoesNotCopyLayersForPresentation() throws {
        // One window for the whole test run: freeing a shown window traps the next suite's run-loop spin.
        let window = DCTFrameLeakWitnessesTests.presentationTestWindow
        window.isHidden = false
        let animated = NoPresentationCopyLayer()
        animated.frame = CGRect(x: 0.0, y: 0.0, width: 10.0, height: 10.0)
        window.layer.addSublayer(animated)
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0.0
        animation.toValue = 1.0
        animation.duration = 1000.0
        animated.add(animation, forKey: "fade")
        CATransaction.flush()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        NoPresentationCopyLayer.copies = 0
        let store = self.makeStore()
        let length = self.recordDeath(store: store, side: 20, keep: { _ in })
        let _ = self.fullReport(store: store, length: length, windowLayers: [window.layer])
        XCTAssertEqual(NoPresentationCopyLayer.copies, 0)
        animated.removeAllAnimations()
        animated.removeFromSuperlayer()
        window.isHidden = true
    }

    private static let presentationTestWindow = UIWindow(frame: CGRect(x: 0.0, y: 0.0, width: 100.0, height: 100.0))

    // Held by something that is not a layer: reported as not found.
    func testHeldWitnessOutsideLayersIsNotFound() throws {
        let store = self.makeStore()
        let window = CALayer()
        window.addSublayer(CALayer())
        var elsewhere: [CGImage] = []
        let length = self.recordDeath(store: store, side: 20, keep: { image in
            elsewhere.append(image)
        })
        let line = self.witnessLine(self.fullReport(store: store, length: length, windowLayers: [window]))
        XCTAssertTrue(line.contains("NOT FOUND in any reachable layer"), line)
        XCTAssertEqual(elsewhere.count, 1)
    }

    // A detached tree is searched through a live render target that hangs in it.
    func testHeldWitnessIsFoundInADetachedTargetTree() throws {
        let store = self.makeStore()
        let detachedRoot = CALayer()
        let target = MultiAnimationRenderTarget()
        detachedRoot.addSublayer(target)
        let sibling = CALayer()
        detachedRoot.addSublayer(sibling)
        let length = self.recordDeath(store: store, side: 20, keep: { image in
            sibling.contents = image
        })
        let lines = self.fullReport(store: store, length: length, windowLayers: [CALayer()], targets: [target])
        let line = self.witnessLine(lines)
        XCTAssertTrue(line.contains("FOUND: contents of CALayer < detached root CALayer"), line)
        XCTAssertTrue(lines.contains(where: { $0.contains("MultiAnimationRenderTarget 1 (window 0, detached 1, no superlayer 0") }), lines.joined(separator: "\n"))
    }

    // The census: in a window, detached, no superlayer, and which show an image of a site length.
    func testTargetCensus() throws {
        let window = CALayer()
        let inWindow = MultiAnimationRenderTarget()
        window.addSublayer(inWindow)
        let detachedRoot = CALayer()
        let detached = MultiAnimationRenderTarget()
        detachedRoot.addSublayer(detached)
        let loose = MultiAnimationRenderTarget()
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        loose.contents = image
        let census = DCTTargetCensus.make(targets: [inWindow, detached, loose], windowRoots: [ObjectIdentifier(window)], siteLengths: [16384])
        XCTAssertEqual(census.summary(top: 6), "live 3: MultiAnimationRenderTarget 3 (window 1, detached 1, no superlayer 1, site-length contents 1); detached roots: CALayer x1")
        let registered = MultiAnimationRenderTargetDiagnostics.liveTargets().targets
        XCTAssertTrue(registered.contains(where: { $0 === loose }))
    }

    // Being registered does not extend a target's life: one made outside any inner pool dies when let go, while other
    // targets are registered meanwhile (an NSHashTable of weak objects autoreleased them).
    func testRegistryDoesNotKeepTargetsAlive() {
        var others: [MultiAnimationRenderTarget] = []
        weak var weakTarget: MultiAnimationRenderTarget?
        var target: MultiAnimationRenderTarget? = MultiAnimationRenderTarget()
        weakTarget = target
        for _ in 0 ..< 64 {
            others.append(MultiAnimationRenderTarget())
        }
        XCTAssertTrue(MultiAnimationRenderTargetDiagnostics.liveTargets().targets.contains(where: { $0 === weakTarget }))
        target = nil
        XCTAssertNil(weakTarget, "a registered target outlived its last reference")
        XCTAssertNil(target)
        XCTAssertEqual(others.count, 64)
    }

    // A target's contents set off the main thread is counted, with the queue it came from.
    func testContentsSetOffMainIsCounted() {
        let target = MultiAnimationRenderTarget()
        let before = MultiAnimationRenderTargetDiagnostics.offMainContentsSetsSummary.count
        let done = self.expectation(description: "set")
        DispatchQueue(label: "leak-witness-test-queue").async {
            target.contents = nil
            done.fulfill()
        }
        self.wait(for: [done], timeout: 5.0)
        let summary = MultiAnimationRenderTargetDiagnostics.offMainContentsSetsSummary
        XCTAssertEqual(summary.count, before + 1)
        XCTAssertNotNil(summary.first)
        target.contents = nil
        XCTAssertEqual(MultiAnimationRenderTargetDiagnostics.offMainContentsSetsSummary.count, before + 1)
    }

    // The sites ranked by live sampled buffers, as the AppDelegate reads the top two.
    func testSitesAreRanked() {
        var first: [ASCGImageBuffer] = []
        var second: [ASCGImageBuffer] = []
        for _ in 0 ..< 1600 {
            if let buffer = ASCGImageBuffer(length: 26_000) {
                first.append(buffer)
            }
        }
        for _ in 0 ..< 800 {
            if let buffer = ASCGImageBuffer(length: 27_000) {
                second.append(buffer)
            }
        }
        // As AppDelegate.logMemoryDetail reads them.
        var bitmapSites: [DCTBitmapSite] = []
        for rank in 0 ..< 2 {
            var siteLength: Int = 0
            var siteSampledLive: Int64 = 0
            if ASCGImageBufferTopSiteAtRank(rank, &siteLength, &siteSampledLive, nil) {
                bitmapSites.append(DCTBitmapSite(length: siteLength, liveEstimate: siteSampledLive * ASCGImageBufferSiteSampleEvery()))
            }
        }
        XCTAssertEqual(bitmapSites.map { $0.length }, [26_000, 27_000])
        XCTAssertGreaterThanOrEqual(bitmapSites.first?.liveEstimate ?? 0, 1600 - 16)
        var length: Int = 0
        XCTAssertFalse(ASCGImageBufferTopSiteAtRank(63, &length, nil, nil))
        XCTAssertEqual(length, 0)
        let lines = DCTBitmapHolderDiagnostics.fullReport(windowLayers: [CALayer()], sites: bitmapSites)
        XCTAssertTrue(lines.first?.hasPrefix("Memory bitmap holders: ") ?? false, lines.joined(separator: "\n"))
        XCTAssertTrue(lines.contains(where: { $0.hasPrefix("Memory bitmap holders 27000B: ") }), lines.joined(separator: "\n"))
        XCTAssertTrue(lines.contains(where: { $0.hasPrefix("Memory bitmap witnesses 26000B: no renderer image frame") }), lines.joined(separator: "\n"))
        first.removeAll()
        second.removeAll()
    }

    // A watch says freed once the watched buffer is freed, and slots are given back.
    func testBufferWatch() throws {
        var buffer: ASCGImageBuffer? = ASCGImageBuffer(length: 4096)
        // mutableBytes is an inner pointer: reading it retains and autoreleases the buffer, so read it in a pool.
        let slot = autoreleasepool { () -> Int in
            guard let bytes = buffer?.mutableBytes else {
                return -1
            }
            return ASCGImageBufferWatchBytes(bytes)
        }
        XCTAssertGreaterThanOrEqual(slot, 0)
        XCTAssertEqual(ASCGImageBufferWatchState(slot), 1)
        buffer = nil
        XCTAssertEqual(ASCGImageBufferWatchState(slot), 2)
        ASCGImageBufferWatchRelease(slot)
        XCTAssertEqual(ASCGImageBufferWatchState(slot), 0)
        XCTAssertNil(buffer)
    }

    func testShortTypeNames() {
        XCTAssertEqual(DCTFrameLeakWitnesses.shortTypeName(CALayer.self), "CALayer")
        XCTAssertEqual(DCTFrameLeakWitnesses.shortTypeName(MultiAnimationRenderTarget.self), "MultiAnimationRenderTarget")
        XCTAssertEqual(DCTFrameLeakWitnesses.shortTypeName(DCTFrameLeakWitnessesTests.self), "DCTFrameLeakWitnessesTests")
        XCTAssertEqual(DCTFrameLeakWitnesses.shortTypeName(ContentsTarget.self), "DCTFrameLeakWitnessesTests.ContentsTarget")
    }
}

// Counts the copies Core Animation makes for presentation layers (the app's MediaPlayerNodeLayer has no init(layer:)).
private final class NoPresentationCopyLayer: CALayer {
    static var copies = 0

    override init() {
        super.init()
    }

    override init(layer: Any) {
        NoPresentationCopyLayer.copies += 1
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        return nil
    }
}
