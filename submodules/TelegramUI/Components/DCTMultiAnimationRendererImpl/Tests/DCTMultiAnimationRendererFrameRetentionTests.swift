import Foundation
import UIKit
import XCTest
import SwiftSignalKit
import AsyncDisplayKit
import AnimationCache
import MultiAnimationRenderer
@testable import DCTMultiAnimationRendererImpl

// r1215 iPhone report 202612161122: while one private chat was on screen, 64x64 and 80x80 px bitmap buffers (an
// animated emoji status at 32 pt and an item at 40 pt, both on the renderer's RGBA path, under 128 px) piled up at the
// item's frame rate, 39 540 of them (965 MB) in four hours. Every decoded frame of a playing item must be freed once
// the next one replaces it: the live buffer count stays flat however long the item plays.

private final class LoopingRgbaCache: AnimationCache {
    let side: Int
    let frameCount: Int

    init(side: Int, frameCount: Int) {
        self.side = side
        self.frameCount = frameCount
    }

    func get(sourceId: String, size: CGSize, fetch: @escaping (AnimationCacheFetchOptions) -> Disposable) -> Signal<AnimationCacheItemResult, NoError> {
        var index = -1
        let side = self.side
        let frameCount = self.frameCount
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
            var data = Data(count: side * 4 * side)
            data[0] = UInt8(truncatingIfNeeded: index)
            return AnimationCacheItem.AdvanceResult(frame: AnimationCacheItemFrame(format: .rgba(data: data, width: side, height: side, bytesPerRow: side * 4), duration: 1.0 / 30.0), didLoop: didLoop)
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

private final class ContentsTarget: MultiAnimationRenderTarget {
    var transitions = 0

    override func transitionToContents(_ contents: AnyObject, didLoop: Bool) {
        self.transitions += 1
        self.contents = contents
    }
}

private final class ManualTicker {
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

final class DCTMultiAnimationRendererFrameRetentionTests: XCTestCase {
    private func spin(until condition: () -> Bool, timeout: Double = 5.0) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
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

    private func play(side: Int, unique: Bool, alphaIsMask: Bool, frames: Int) -> (growth: Int64, transitions: Int) {
        let ticker = ManualTicker()
        let renderer = DCTMultiAnimationRendererImpl(tickScheduler: ticker.makeScheduler())
        let host = CALayer()
        let target = ContentsTarget()
        target.contentsAlphaIsMask = alphaIsMask
        target.shouldBeAnimating = true
        host.addSublayer(target)
        let disposable = renderer.add(target: target, cache: LoopingRgbaCache(side: side, frameCount: 60), itemId: "item-\(side)-\(unique)-\(alphaIsMask)", unique: unique, size: CGSize(width: side, height: side), fetch: { _ in EmptyDisposable })

        self.spin(until: { ticker.interval != nil })
        // Warm up: the first frames, pools and the main-queue hops settle.
        for _ in 0 ..< 10 {
            ticker.fire(elapsed: 1.0 / 30.0)
            self.spin(until: { renderer.pendingFrameLoadsForTesting == 0 })
        }
        let before = self.liveBuffers()
        for _ in 0 ..< frames {
            ticker.fire(elapsed: 1.0 / 30.0)
            self.spin(until: { renderer.pendingFrameLoadsForTesting == 0 })
        }
        // Let the last frames' main-queue hand-offs land.
        self.spin(until: { false }, timeout: 0.1)
        let after = self.liveBuffers()
        let transitions = target.transitions
        disposable.dispose()
        return (after - before, transitions)
    }

    func testAPlayingSmallItemDoesNotKeepItsFrames() {
        let (growth, transitions) = self.play(side: 64, unique: true, alphaIsMask: false, frames: 300)
        XCTAssertGreaterThan(transitions, 250, "the item did not play")
        XCTAssertLessThan(growth, 10, "a 64 px item playing 300 frames kept \(growth) bitmap buffers alive")
    }

    func testAPlayingSharedItemDoesNotKeepItsFrames() {
        let (growth, transitions) = self.play(side: 80, unique: false, alphaIsMask: false, frames: 300)
        XCTAssertGreaterThan(transitions, 250, "the item did not play")
        XCTAssertLessThan(growth, 10, "an 80 px item playing 300 frames kept \(growth) bitmap buffers alive")
    }

    func testAPlayingTintedItemDoesNotKeepItsFrames() {
        let (growth, transitions) = self.play(side: 80, unique: false, alphaIsMask: true, frames: 300)
        XCTAssertGreaterThan(transitions, 250, "the item did not play")
        XCTAssertLessThan(growth, 10, "a tinted 80 px item playing 300 frames kept \(growth) bitmap buffers alive")
    }

    // The memory log names where held buffers were made: 200 held 25 600 byte buffers show up as one site with about
    // that many alive, and the site is gone once they are freed.
    func testHeldBuffersAreAttributedToTheirSite() {
        var held: [ASCGImageBuffer] = []
        for _ in 0 ..< 200 {
            if let buffer = ASCGImageBuffer(length: 25_600) {
                held.append(buffer)
            }
        }
        let sites = ASCGImageBufferTopSites(3, 10)
        XCTAssertTrue(sites.contains("25600B live~"), "no site for the held buffers: \(sites)")
        XCTAssertTrue(sites.contains("+0x"), "frames are not image+offset: \(sites)")
        held.removeAll()
        let after = ASCGImageBufferTopSites(3, 10)
        XCTAssertFalse(after.contains("25600B live~"), "the site outlived its buffers: \(after)")
    }
}
