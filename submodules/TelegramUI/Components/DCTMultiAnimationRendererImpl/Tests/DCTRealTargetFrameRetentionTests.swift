import Foundation
import UIKit
import XCTest
import SwiftSignalKit
import AsyncDisplayKit
import Display
import ComponentFlow
import Postbox
import TelegramCore
import TextFormat
import TelegramUIPreferences
import AnimationCache
import MultiAnimationRenderer
import EmojiTextAttachmentView
import EmojiStatusComponent
@testable import DCTMultiAnimationRendererImpl

// r1215 device build 202612162003: 16 384 byte buffers (64x64 px RGBA frames) made by the renderer's tick were never
// freed (sampled live == made, ~14 a second), and kept coming after the chat closed. The chat had an animated emoji
// status in its title (EmojiStatusComponent, 32 pt, loops twice), custom emoji in captions (InlineStickerItemLayer) and
// reactions. The bare-target retention tests do not reproduce it, so these play the real target classes, on the real
// load path (first frame, then the renderer), in a key window, with Core Animation committing between ticks.

/// One window for the whole file: a test process traps after the suite if a window it made is freed. A logic test has
/// no application (UIApplication.shared traps); a bare window still orders its layers in (`onOrderIn`), as the
/// navigation bar's tests check.
private let retentionTestWindow = UIWindow(frame: CGRect(x: 0.0, y: 0.0, width: 390.0, height: 844.0))

/// Frames of the size asked for, `frameCount` of them, looping; the first frame is ready at once.
private final class RealTargetRgbaCache: AnimationCache {
    let frameCount: Int
    private(set) var getCount = 0

    init(frameCount: Int) {
        self.frameCount = frameCount
    }

    private func makeItem(size: CGSize) -> AnimationCacheItem {
        var index = -1
        let width = max(1, Int(size.width))
        let height = max(1, Int(size.height))
        let frameCount = self.frameCount
        return AnimationCacheItem(numFrames: frameCount, advanceImpl: { advance, _ in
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
            var data = Data(count: width * 4 * height)
            data[0] = UInt8(truncatingIfNeeded: index)
            return AnimationCacheItem.AdvanceResult(frame: AnimationCacheItemFrame(format: .rgba(data: data, width: width, height: height, bytesPerRow: width * 4), duration: 1.0 / 30.0), didLoop: didLoop)
        }, resetImpl: {
            index = -1
        })
    }

    func get(sourceId: String, size: CGSize, fetch: @escaping (AnimationCacheFetchOptions) -> Disposable) -> Signal<AnimationCacheItemResult, NoError> {
        self.getCount += 1
        return .single(AnimationCacheItemResult(item: self.makeItem(size: size), isFinal: true))
    }

    func getFirstFrameSynchronously(sourceId: String, size: CGSize) -> AnimationCacheItem? {
        return nil
    }

    func getFirstFrame(queue: Queue, sourceId: String, size: CGSize, fetch: ((AnimationCacheFetchOptions) -> Disposable)?, completion: @escaping (AnimationCacheItemResult) -> Void) -> Disposable {
        let item = self.makeItem(size: size)
        queue.async {
            completion(AnimationCacheItemResult(item: item, isFinal: true))
        }
        return EmptyDisposable
    }
}

private final class RealTargetTicker {
    private(set) var interval: Double?
    private var tick: ((Double) -> Void)?

    func makeScheduler() -> DCTAnimationTickScheduler {
        return DCTAnimationTickScheduler(start: { [weak self] interval, tick in
            guard let self else {
                return {}
            }
            self.interval = interval
            self.tick = tick
            return { [weak self] in
                self?.interval = nil
                self?.tick = nil
            }
        })
    }

    func fire(elapsed: Double) {
        self.tick?(elapsed)
    }
}

private final class PostboxHolder {
    static let shared = PostboxHolder()

    let postbox: Postbox?

    private init() {
        initializeAccountManagement()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dct-real-target-" + UUID().uuidString)
        var result: Postbox?
        guard let key = ValueBoxEncryptionParameters.Key(data: Data(count: 32)), let salt = ValueBoxEncryptionParameters.Salt(data: Data(count: 16)) else {
            self.postbox = nil
            return
        }
        let encryption = ValueBoxEncryptionParameters(forceEncryptionIfNoSet: false, key: key, salt: salt)
        let semaphore = DispatchSemaphore(value: 0)
        let disposable = (openPostbox(basePath: directory.path, seedConfiguration: telegramPostboxSeedConfiguration, encryptionParameters: encryption, timestampForAbsoluteTimeBasedOperations: Int32(clamping: Int(Date().timeIntervalSince1970.rounded(.down))), isMainProcess: true, isTemporary: true, isReadOnly: false, useCopy: false, useCaches: true, removeDatabaseOnError: false)
        |> filter { value in
            if case .upgrading = value {
                return false
            }
            return true
        }
        |> take(1)).start(next: { value in
            if case let .postbox(postbox) = value {
                result = postbox
            }
            semaphore.signal()
        })
        let _ = semaphore.wait(timeout: .now() + 20.0)
        disposable.dispose()
        self.postbox = result
    }
}

final class DCTRealTargetFrameRetentionTests: XCTestCase {
    private var renderer: DCTMultiAnimationRendererImpl?
    private var ticker: RealTargetTicker?
    private var cache: RealTargetRgbaCache?
    private var host: UIView?

    override func setUp() {
        super.setUp()
        let ticker = RealTargetTicker()
        self.ticker = ticker
        self.renderer = DCTMultiAnimationRendererImpl(tickScheduler: ticker.makeScheduler())
        self.cache = RealTargetRgbaCache(frameCount: 60)
        let host = UIView(frame: CGRect(x: 0.0, y: 100.0, width: 390.0, height: 200.0))
        retentionTestWindow.addSubview(host)
        self.host = host
        self.settle()
    }

    override func tearDown() {
        self.host?.removeFromSuperview()
        self.host = nil
        self.settle()
        self.renderer = nil
        self.ticker = nil
        self.cache = nil
        super.tearDown()
    }

    private func spin(until condition: () -> Bool, timeout: Double = 5.0) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
    }

    // Commits what the main thread changed and lets queued main-queue blocks run.
    private func settle() {
        CATransaction.flush()
        self.spin(until: { false }, timeout: 0.05)
        CATransaction.flush()
    }

    private func liveBuffers() -> Int64 {
        var total: Int64 = 0
        for bucket in 0 ..< ASCGImageBufferBucketCount() {
            var count: Int64 = 0
            ASCGImageBufferLiveStats(bucket, &count, nil)
            total += count
        }
        return total
    }

    private func tick(_ count: Int, between: ((Int) -> Void)? = nil) {
        guard let ticker = self.ticker, let renderer = self.renderer else {
            return
        }
        for i in 0 ..< count {
            between?(i)
            ticker.fire(elapsed: 1.0 / 30.0)
            self.spin(until: { renderer.pendingFrameLoadsForTesting == 0 })
            CATransaction.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(0.001))
        }
        self.settle()
    }

    private func makeFile(id: Int64, template: Bool) -> TelegramMediaFile {
        let packReference: StickerPackReference? = template ? .id(id: 1269403972611866647, accessHash: 0) : nil
        return TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: id), partialReference: nil, resource: LocalFileMediaResource(fileId: id), previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "video/webm", size: nil, attributes: [.CustomEmoji(isPremium: true, isSingleColor: template, alt: "", packReference: packReference), .FileName(fileName: "sticker.webm")], alternativeRepresentations: [])
    }

    private func makeInlineLayer(postbox: Postbox, id: Int64, template: Bool = false, loopCount: Int? = nil, unique: Bool = false) -> InlineStickerItemLayer? {
        guard let renderer = self.renderer, let cache = self.cache else {
            return nil
        }
        let file = self.makeFile(id: id, template: template)
        let layer = InlineStickerItemLayer(
            context: .custom(InlineStickerItemLayer.Context.Custom(postbox: postbox, energyUsageSettings: { .default }, resolveInlineStickers: { _ in .single([:]) })),
            userLocation: .other,
            attemptSynchronousLoad: false,
            emoji: ChatTextInputTextCustomEmojiAttribute(interactivelySelectedFromPackId: nil, fileId: id, file: file),
            file: file,
            cache: cache,
            renderer: renderer,
            unique: unique,
            placeholderColor: .gray,
            pointSize: CGSize(width: 32.0, height: 32.0),
            loopCount: loopCount
        )
        layer.frame = CGRect(x: 10.0, y: 10.0, width: 32.0, height: 32.0)
        return layer
    }

    private func requirePostbox() throws -> Postbox {
        return try XCTUnwrap(PostboxHolder.shared.postbox, "no postbox")
    }

    private struct Measure {
        let buffers: Int64
        let frames: Int
        let made: Int
        let surfaces: Int
        let surfacesMade: Int
    }

    private func measure() -> Measure {
        let surfaces = DCTFrameSurfaceDiagnostics.snapshot
        return Measure(buffers: self.liveBuffers(), frames: DCTMultiAnimationRendererDiagnostics.liveFrames, made: DCTMultiAnimationRendererDiagnostics.madeFrames, surfaces: surfaces.alive, surfacesMade: surfaces.made)
    }

    // Live buffers and frames stay where they were; `made` frames were decoded in between (so the item did play), at
    // most `maxMade` (0: nothing may tick any more).
    private func assertBounded(_ before: Measure, _ label: String, minMade: Int, maxMade: Int = Int.max, file: StaticString = #filePath, line: UInt = #line) {
        let after = self.measure()
        let made = after.made - before.made
        XCTAssertLessThan(after.buffers - before.buffers, 10, "\(label): \(after.buffers - before.buffers) bitmap buffers more alive after \(made) frames", file: file, line: line)
        XCTAssertLessThan(after.frames - before.frames, 10, "\(label): \(after.frames - before.frames) renderer frames more alive after \(made) frames", file: file, line: line)
        // The emoji layers take surfaces: a handful, reused, not one a frame.
        XCTAssertLessThan(after.surfaces - before.surfaces, 10, "\(label): \(after.surfaces - before.surfaces) frame surfaces more alive after \(made) frames", file: file, line: line)
        XCTAssertLessThan(after.surfacesMade - before.surfacesMade, 16, "\(label): \(after.surfacesMade - before.surfacesMade) frame surfaces allocated for \(made) frames", file: file, line: line)
        XCTAssertGreaterThanOrEqual(made, minMade, "\(label): only \(made) frames decoded, the item did not play", file: file, line: line)
        XCTAssertLessThanOrEqual(made, maxMade, "\(label): \(made) frames decoded where at most \(maxMade) may be", file: file, line: line)
    }

    private func playInline(template: Bool, tint: UIColor?, loopCount: Int?) throws {
        let postbox = try self.requirePostbox()
        guard let host = self.host, let layer = self.makeInlineLayer(postbox: postbox, id: template ? 11 : 10, template: template, loopCount: loopCount) else {
            XCTFail("no host or layer")
            return
        }
        if let tint {
            layer.updateTintColor(contentTintColor: tint, dynamicColor: tint, transition: .immediate)
        }
        layer.isVisibleForAnimations = true
        host.layer.addSublayer(layer)
        self.settle()
        self.spin(until: { layer.hasDisplayedContent })
        XCTAssertTrue(layer.hasDisplayedContent, "the first frame never came")
        XCTAssertTrue(layer.shouldBeAnimating, "precondition: the layer plays in the window")
        self.tick(10)
        let shown = try XCTUnwrap(layer.contents.map { $0 as AnyObject })
        XCTAssertNotEqual(CFGetTypeID(shown), CGImage.typeID, "an inline emoji got a frame image, not a surface")
        let before = self.measure()
        self.tick(300)
        // 60 frames an item: two loops are 120, then it stops.
        self.assertBounded(before, "inline emoji template \(template) tint \(tint != nil) loops \(String(describing: loopCount))", minMade: loopCount == nil ? 250 : 90, maxMade: loopCount == nil ? Int.max : 130)
        layer.removeFromSuperlayer()
    }

    func testInlineEmojiPlayingInAWindowKeepsNoFrames() throws {
        try self.playInline(template: false, tint: nil, loopCount: nil)
    }

    func testTintedInlineEmojiPlayingInAWindowKeepsNoFrames() throws {
        try self.playInline(template: true, tint: .systemBlue, loopCount: nil)
    }

    func testInlineEmojiThatLoopsTwiceKeepsNoFrames() throws {
        try self.playInline(template: false, tint: nil, loopCount: 2)
    }

    // The chat title's emoji status: the component, with its own InlineStickerItemLayer (unique, loops twice).
    private func playStatus(loopMode: EmojiStatusComponent.LoopMode, themeColor: UIColor?, template: Bool) throws {
        let postbox = try self.requirePostbox()
        guard let host = self.host, let renderer = self.renderer, let cache = self.cache else {
            XCTFail("no host")
            return
        }
        let file = self.makeFile(id: template ? 21 : 20, template: template)
        let view = ComponentHostView<Empty>()
        view.frame = CGRect(x: 50.0, y: 50.0, width: 32.0, height: 32.0)
        host.addSubview(view)
        let component = EmojiStatusComponent(
            postbox: postbox,
            energyUsageSettings: .default,
            resolveInlineStickers: { _ in .single([:]) },
            animationCache: cache,
            animationRenderer: renderer,
            content: .animation(content: .file(file: file), size: CGSize(width: 32.0, height: 32.0), placeholderColor: .gray, themeColor: themeColor, loopMode: loopMode),
            isVisibleForAnimations: true,
            action: nil
        )
        let _ = view.update(transition: .immediate, component: AnyComponent(component), environment: {}, containerSize: CGSize(width: 32.0, height: 32.0))
        self.settle()
        self.tick(10)
        let before = self.measure()
        self.tick(300)
        let isForever = loopMode == .forever
        self.assertBounded(before, "emoji status \(loopMode) tint \(themeColor != nil)", minMade: isForever ? 250 : 90, maxMade: isForever ? Int.max : 130)

        // The chat closes: the title goes, and with it the status. Nothing may keep ticking or holding.
        view.removeFromSuperview()
        self.settle()
        let afterClose = self.measure()
        self.tick(100)
        self.assertBounded(afterClose, "emoji status after close", minMade: 0, maxMade: 2)
    }

    func testEmojiStatusLoopingTwiceKeepsNoFrames() throws {
        try self.playStatus(loopMode: .count(2), themeColor: nil, template: false)
    }

    func testEmojiStatusForeverKeepsNoFrames() throws {
        try self.playStatus(loopMode: .forever, themeColor: nil, template: false)
    }

    func testTintedEmojiStatusKeepsNoFrames() throws {
        try self.playStatus(loopMode: .forever, themeColor: .systemBlue, template: true)
    }

    // Removed from the window but kept alive (a cell in a reuse pool, a lent title view).
    func testAnEmojiOutOfTheWindowKeepsNoFrames() throws {
        let postbox = try self.requirePostbox()
        guard let host = self.host, let layer = self.makeInlineLayer(postbox: postbox, id: 30) else {
            XCTFail("no host or layer")
            return
        }
        layer.isVisibleForAnimations = true
        host.layer.addSublayer(layer)
        self.settle()
        self.tick(20)
        layer.removeFromSuperlayer()
        self.settle()
        let before = self.measure()
        self.tick(300)
        self.assertBounded(before, "emoji out of the window", minMade: 0, maxMade: 2)
        XCTAssertFalse(layer.shouldBeAnimating, "a layer out of the window still plays")
    }

    // A detached host (a view whose layer tree left the window as a whole) with the emoji still inside it.
    func testAnEmojiInADetachedHostKeepsNoFrames() throws {
        let postbox = try self.requirePostbox()
        guard let host = self.host, let layer = self.makeInlineLayer(postbox: postbox, id: 31) else {
            XCTFail("no host or layer")
            return
        }
        let container = UIView(frame: CGRect(x: 0.0, y: 0.0, width: 100.0, height: 100.0))
        host.addSubview(container)
        layer.isVisibleForAnimations = true
        container.layer.addSublayer(layer)
        self.settle()
        self.tick(20)
        container.removeFromSuperview()
        self.settle()
        let before = self.measure()
        self.tick(300)
        self.assertBounded(before, "emoji in a detached host", minMade: 0, maxMade: 2)
    }

    // Layers made and dropped while their loads are in flight (a list scrolling past emoji).
    func testEmojiFreedWhileLoadingKeepNoFrames() throws {
        let postbox = try self.requirePostbox()
        guard let host = self.host else {
            XCTFail("no host")
            return
        }
        self.tick(5)
        let before = self.measure()
        for i in 0 ..< 100 {
            autoreleasepool {
                if let layer = self.makeInlineLayer(postbox: postbox, id: 40 + Int64(i % 3), unique: i % 2 == 0) {
                    layer.isVisibleForAnimations = true
                    host.layer.addSublayer(layer)
                    CATransaction.flush()
                    self.tick(3)
                    self.ticker?.fire(elapsed: 1.0 / 30.0)
                    layer.removeFromSuperlayer()
                }
            }
            CATransaction.flush()
        }
        self.tick(30)
        self.assertBounded(before, "emoji freed while loading", minMade: 100)
        XCTAssertEqual(self.renderer?.itemContextsForDiagnostics().count ?? -1, 0, "contexts outlived their targets")
    }

    // Visibility toggled (scrolling in and out of the visible rect, power saving) while playing.
    func testVisibilityTogglesKeepNoFrames() throws {
        let postbox = try self.requirePostbox()
        guard let host = self.host, let layer = self.makeInlineLayer(postbox: postbox, id: 50, loopCount: 2) else {
            XCTFail("no host or layer")
            return
        }
        layer.isVisibleForAnimations = true
        host.layer.addSublayer(layer)
        self.settle()
        self.tick(10)
        let before = self.measure()
        self.tick(300, between: { i in
            if i % 7 == 0 {
                layer.isVisibleForAnimations = !layer.isVisibleForAnimations
            }
            if i % 50 == 0 {
                layer.playOnce()
            }
        })
        self.assertBounded(before, "visibility toggles", minMade: 30)
        layer.removeFromSuperlayer()
    }

    // Many emoji of one item at once (captions, reactions): one shared context, several targets.
    func testManySharedEmojiKeepNoFrames() throws {
        let postbox = try self.requirePostbox()
        guard let host = self.host else {
            XCTFail("no host")
            return
        }
        var layers: [InlineStickerItemLayer] = []
        for i in 0 ..< 12 {
            if let layer = self.makeInlineLayer(postbox: postbox, id: 60, template: i % 3 == 0) {
                if i % 3 == 0 {
                    layer.updateTintColor(contentTintColor: .systemRed, dynamicColor: .systemRed, transition: .immediate)
                }
                layer.isVisibleForAnimations = true
                layer.frame = CGRect(x: CGFloat(i) * 30.0, y: 0.0, width: 32.0, height: 32.0)
                host.layer.addSublayer(layer)
                layers.append(layer)
            }
        }
        self.settle()
        self.tick(10)
        let before = self.measure()
        self.tick(300)
        self.assertBounded(before, "12 shared emoji", minMade: 250)
        for layer in layers {
            layer.removeFromSuperlayer()
        }
        layers.removeAll()
        self.settle()
        self.tick(5)
        XCTAssertEqual(self.renderer?.itemContextsForDiagnostics().count ?? -1, 0, "contexts outlived their targets")
    }
}
