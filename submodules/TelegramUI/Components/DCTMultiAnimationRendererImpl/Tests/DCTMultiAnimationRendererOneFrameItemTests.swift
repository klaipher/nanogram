import Foundation
import UIKit
import XCTest
import SwiftSignalKit
import AnimationCache
import MultiAnimationRenderer
@testable import DCTMultiAnimationRendererImpl

// A static custom emoji (a WebP file, `cacheStillSticker`) is one frame lasting 1 s, added as a playing target like any
// other emoji. The renderer used to keep it playing: the shared tick ran at 30 Hz for as long as one was on screen, and
// once a second it decoded the same frame again and handed it to the main thread. A one-frame item now stops playing once
// its frame is shown; the tick runs only for items with frames to advance.

private final class FrameCountCache: AnimationCache {
    let frameCount: Int
    let frameDuration: Double

    init(frameCount: Int, frameDuration: Double) {
        self.frameCount = frameCount
        self.frameDuration = frameDuration
    }

    func get(sourceId: String, size: CGSize, fetch: @escaping (AnimationCacheFetchOptions) -> Disposable) -> Signal<AnimationCacheItemResult, NoError> {
        var index = -1
        let frameCount = self.frameCount
        let frameDuration = self.frameDuration
        let item = AnimationCacheItem(numFrames: frameCount, advanceImpl: { advance, _ in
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
            var data = Data(count: 64 * 16)
            data[0] = UInt8(truncatingIfNeeded: index)
            return AnimationCacheItem.AdvanceResult(frame: AnimationCacheItemFrame(format: .rgba(data: data, width: 16, height: 16, bytesPerRow: 64), duration: frameDuration), didLoop: didLoop)
        }, resetImpl: {
            index = -1
        })
        return .single(AnimationCacheItemResult(item: item, isFinal: true))
    }

    func getFirstFrameSynchronously(sourceId: String, size: CGSize) -> AnimationCacheItem? {
        return nil
    }

    func getFirstFrame(queue: Queue, sourceId: String, size: CGSize, fetch: ((AnimationCacheFetchOptions) -> Disposable)?, completion: @escaping (AnimationCacheItemResult) -> Void) -> Disposable {
        completion(AnimationCacheItemResult(item: nil, isFinal: true))
        return EmptyDisposable
    }
}

private final class OneFrameTarget: MultiAnimationRenderTarget {
    var transitions = 0

    override func transitionToContents(_ contents: AnyObject, didLoop: Bool) {
        self.transitions += 1
        self.contents = contents
    }
}

private final class OneFrameTicker {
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

final class DCTMultiAnimationRendererOneFrameItemTests: XCTestCase {
    private func spin(until condition: () -> Bool, timeout: Double = 5.0) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
    }

    private func add(_ renderer: DCTMultiAnimationRendererImpl, itemId: String, frameCount: Int, frameDuration: Double) -> (OneFrameTarget, Disposable) {
        let target = OneFrameTarget()
        target.shouldBeAnimating = true
        let disposable = renderer.add(target: target, cache: FrameCountCache(frameCount: frameCount, frameDuration: frameDuration), itemId: itemId, unique: false, size: CGSize(width: 16, height: 16), fetch: { _ in EmptyDisposable })
        return (target, disposable)
    }

    func testAOneFrameItemStopsTheTickOnceItsFrameIsShown() {
        let ticker = OneFrameTicker()
        let renderer = DCTMultiAnimationRendererImpl(tickScheduler: ticker.makeScheduler())
        let (target, disposable) = self.add(renderer, itemId: "static-emoji", frameCount: 1, frameDuration: 1.0)

        // The item arrives through the main queue and starts the tick, whose first run loads the frame.
        self.spin(until: { ticker.interval != nil })
        XCTAssertNotNil(ticker.interval)
        ticker.fire(elapsed: ticker.interval ?? 0.0)
        self.spin(until: { target.contents != nil && renderer.pendingFrameLoadsForTesting == 0 })
        XCTAssertNotNil(target.contents, "the one frame was not shown")
        XCTAssertEqual(target.transitions, 1)

        self.spin(until: { ticker.interval == nil }, timeout: 1.0)
        XCTAssertNil(ticker.interval, "a shown one-frame item kept the tick running")
        XCTAssertNil(renderer.currentTickIntervalForTesting)
        XCTAssertFalse(renderer.isPlaying)

        // Ticks that still arrive (a link already in flight) do not decode the frame again.
        ticker.fire(elapsed: 2.0)
        self.spin(until: { false }, timeout: 0.1)
        XCTAssertEqual(target.transitions, 1)
        disposable.dispose()
    }

    func testAnAnimatedItemBesideAOneFrameItemKeepsTicking() {
        let ticker = OneFrameTicker()
        let renderer = DCTMultiAnimationRendererImpl(tickScheduler: ticker.makeScheduler())
        let (stillTarget, stillDisposable) = self.add(renderer, itemId: "static-emoji", frameCount: 1, frameDuration: 1.0)
        let (animatedTarget, animatedDisposable) = self.add(renderer, itemId: "animated-emoji", frameCount: 30, frameDuration: 1.0 / 30.0)

        self.spin(until: { ticker.interval != nil })
        // Both items arrive through the main queue; let the second one land before the first tick.
        self.spin(until: { false }, timeout: 0.05)
        for _ in 0 ..< 5 {
            ticker.fire(elapsed: 1.0 / 30.0)
            self.spin(until: { renderer.pendingFrameLoadsForTesting == 0 })
        }
        XCTAssertEqual(stillTarget.transitions, 1, "the one-frame item was decoded again")
        XCTAssertEqual(animatedTarget.transitions, 5)
        XCTAssertNotNil(ticker.interval, "the animated item stopped with the one-frame item")

        animatedDisposable.dispose()
        self.spin(until: { ticker.interval == nil }, timeout: 1.0)
        XCTAssertNil(ticker.interval, "the tick kept running for the one-frame item alone")
        stillDisposable.dispose()
    }

    func testATargetAddedToAShownOneFrameItemGetsTheFrameWithoutTheTick() {
        let ticker = OneFrameTicker()
        let renderer = DCTMultiAnimationRendererImpl(tickScheduler: ticker.makeScheduler())
        let (first, firstDisposable) = self.add(renderer, itemId: "static-emoji", frameCount: 1, frameDuration: 1.0)
        self.spin(until: { ticker.interval != nil })
        ticker.fire(elapsed: ticker.interval ?? 0.0)
        self.spin(until: { first.contents != nil && ticker.interval == nil })
        XCTAssertNil(ticker.interval)

        // The same emoji in another message: same item, shown at once from the frame already decoded.
        let (second, secondDisposable) = self.add(renderer, itemId: "static-emoji", frameCount: 1, frameDuration: 1.0)
        XCTAssertNotNil(second.contents)
        XCTAssertEqual(second.transitions, 1)
        self.spin(until: { false }, timeout: 0.1)
        XCTAssertNil(ticker.interval, "adding a target to a shown one-frame item started the tick")
        firstDisposable.dispose()
        secondDisposable.dispose()
    }
}
