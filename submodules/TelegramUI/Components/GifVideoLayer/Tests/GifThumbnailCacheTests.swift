import XCTest
import CoreGraphics
@testable import GifVideoLayer

final class GifThumbnailCacheTests: XCTestCase {
    private func makeImage(size: Int = 4) -> CGImage? {
        let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        return context?.makeImage()
    }

    func testNoSynchronousLoadAlwaysLoadsOffMain() {
        XCTAssertEqual(GifThumbnailCache.plan(isCached: true, synchronousLoadRequested: false, synchronousOnlyFromCache: true), .loadOffMain)
        XCTAssertEqual(GifThumbnailCache.plan(isCached: false, synchronousLoadRequested: false, synchronousOnlyFromCache: false), .loadOffMain)
    }

    func testSynchronousLoadRestrictedToCacheDecodesNothingOnMain() {
        XCTAssertEqual(GifThumbnailCache.plan(isCached: true, synchronousLoadRequested: true, synchronousOnlyFromCache: true), .applyCachedNow)
        XCTAssertEqual(GifThumbnailCache.plan(isCached: false, synchronousLoadRequested: true, synchronousOnlyFromCache: true), .loadOffMain)
    }

    func testUnrestrictedSynchronousLoadKeepsTheFormerBehaviour() {
        XCTAssertEqual(GifThumbnailCache.plan(isCached: false, synchronousLoadRequested: true, synchronousOnlyFromCache: false), .loadOnMain)
        XCTAssertEqual(GifThumbnailCache.plan(isCached: true, synchronousLoadRequested: true, synchronousOnlyFromCache: false), .loadOnMain)
    }

    func testStoreAndLookup() {
        let cache = GifThumbnailCache(totalCostLimit: 1024 * 1024)
        let key = GifThumbnailCache.key(namespace: 1, id: 42, width: 93, height: 93)
        XCTAssertNil(cache.image(forKey: key))
        guard let image = self.makeImage() else {
            XCTFail("could not create an image")
            return
        }
        cache.store(image, forKey: key)
        XCTAssertTrue(cache.image(forKey: key) === image)
        XCTAssertNil(cache.image(forKey: GifThumbnailCache.key(namespace: 2, id: 42, width: 93, height: 93)), "the namespace is part of the key")
        cache.removeAll()
        XCTAssertNil(cache.image(forKey: key))
    }

    func testSlowDecodeCannotReplaceANewerThumbnailInTheCacheOrOnTheLayer() throws {
        let cache = GifThumbnailCache()
        let loader = GifThumbnailLoader()
        let first = try XCTUnwrap(self.makeImage(size: 4))
        let second = try XCTUnwrap(self.makeImage(size: 8))
        var work: [() -> Void] = []
        var shown: [CGImage?] = []
        for image in [first, second] {
            loader.load(cache: cache, key: "tile", on: { work.append($0) }, deliverOn: { $0() },
                draw: { image }, apply: { shown.append($0) })
        }
        XCTAssertEqual(work.count, 2)
        withExtendedLifetime(loader) {
            for job in work.reversed() {
                job()
            }
        }
        XCTAssertEqual(shown.count, 1)
        XCTAssertTrue(try XCTUnwrap(shown.first ?? nil) === second)
        XCTAssertTrue(cache.image(forKey: "tile") === second)
    }

    func testFailedNewerDecodeStillAllowsEarlierPreviewToAppear() throws {
        let cache = GifThumbnailCache()
        let loader = GifThumbnailLoader()
        let first = try XCTUnwrap(self.makeImage())
        var deliveries: [() -> Void] = []
        var shown: [CGImage?] = []
        for image in [first, nil] {
            loader.load(cache: cache, key: "tile", on: { $0() }, deliverOn: { deliveries.append($0) },
                draw: { image }, apply: { shown.append($0) })
        }
        withExtendedLifetime(loader) {
            for job in deliveries.reversed() {
                job()
            }
        }
        XCTAssertEqual(shown.count, 2)
        XCTAssertNil(shown.first ?? nil)
        XCTAssertTrue(try XCTUnwrap(shown.last ?? nil) === first)
        XCTAssertTrue(cache.image(forKey: "tile") === first)
    }

    func testRemovedTileSkipsPendingDecodeAndPublication() throws {
        for alreadyDecoded in [true, false] {
            let cache = GifThumbnailCache()
            let image = try XCTUnwrap(self.makeImage())
            var loader: GifThumbnailLoader? = GifThumbnailLoader()
            var work: (() -> Void)?
            var delivery: (() -> Void)?
            var draws = 0
            loader?.load(cache: cache, key: "tile", on: { work = $0 }, deliverOn: { delivery = $0 }, draw: {
                draws += 1
                return image
            }, apply: { _ in XCTFail("published a cancelled thumbnail") })
            if alreadyDecoded {
                work?()
            }
            loader = nil
            if !alreadyDecoded {
                work?()
            }
            delivery?()
            XCTAssertNil(cache.image(forKey: "tile"))
            XCTAssertEqual(draws, alreadyDecoded ? 1 : 0)
        }
    }

    func testReleasedTileDoesNotRetainThumbnailInputInTheWorkerQueue() {
        final class Input {
            func draw() -> CGImage? { nil }
        }
        var loader: GifThumbnailLoader? = GifThumbnailLoader()
        var work: (() -> Void)?
        var input: Input? = Input()
        weak let observed = input
        loader?.load(cache: GifThumbnailCache(), key: "tile", on: { work = $0 }, deliverOn: { $0() },
            draw: { [input] in input?.draw() }, apply: { _ in XCTFail("late thumbnail") })
        input = nil
        withExtendedLifetime(loader) { XCTAssertNotNil(observed) }
        loader = nil
        XCTAssertNil(observed)
        work?()
    }
}
