import UIKit
import XCTest
@testable import StaticGlassBackground

final class StaticGlassCacheTests: XCTestCase {
    func testByteLimitEvictsLeastRecentlyUsed() {
        let cache = StaticGlassCache<String, Int>(byteLimit: 10, countLimit: 3)
        cache.insert(1, for: "a", bytes: 4)
        cache.insert(2, for: "b", bytes: 4)
        XCTAssertEqual(cache.value(for: "a"), 1)
        cache.insert(3, for: "c", bytes: 6)
        XCTAssertNil(cache.value(for: "b"))
        XCTAssertEqual(cache.value(for: "a"), 1)
        XCTAssertEqual(cache.byteCount, 10)
        cache.insert(4, for: "a", bytes: 1)
        XCTAssertEqual(cache.byteCount, 7)
        cache.insert(5, for: "d", bytes: Int.max)
        XCTAssertNil(cache.value(for: "d"))
        XCTAssertEqual(cache.byteCount, 7)
    }

    func testEntryLimitAndClearReleaseObjects() {
        let cache = StaticGlassCache<Int, NSObject>(byteLimit: 100, countLimit: 2)
        weak var released: NSObject?
        do {
            let first = NSObject()
            released = first
            cache.insert(first, for: 1, bytes: 1)
        }
        XCTAssertNotNil(released)
        cache.insert(NSObject(), for: 2, bytes: 1)
        cache.insert(NSObject(), for: 3, bytes: 1)
        XCTAssertNil(released)
        XCTAssertEqual(cache.byteCount, 2)
        cache.removeAll()
        XCTAssertNil(cache.value(for: 3))
        XCTAssertEqual(cache.byteCount, 0)
    }

    private func assetData() throws -> Data {
        var data = Data("SGL1".utf8)
        data.append(contentsOf: [2, 0, 2, 0, 1, 0, 0, 0, 0, 2, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        data.append(try (Data(repeating: 100, count: 16) as NSData).compressed(using: .zlib) as Data)
        return data
    }

    func testInvalidAssetGeometryIsRejectedBeforeCutting() throws {
        let mutations: [(Int, UInt8)] = [(8, 0), (9, 2), (11, 2), (13, 0), (15, 0), (17, 3)]
        for (offset, value) in mutations {
            var data = try self.assetData()
            data[offset] = value
            XCTAssertNil(StaticGlassAssetData(data: data))
        }
    }

    @MainActor
    func testWarmupAndThemeChange() async throws {
        let asset = try XCTUnwrap(StaticGlassAssetData(data: self.assetData()))
        let cache = StaticGlassImageCache(load: { _ in asset })
        let size = CGSize(width: 60, height: 30)
        let first = try XCTUnwrap(cache.image(size: size, cornerRadius: 15, isDark: false, tint: .panel))
        let warmup = try XCTUnwrap(cache.warmup)
        await warmup.value
        XCTAssertEqual(cache.cachedBytes, 5 * 16)
        let same = try XCTUnwrap(cache.image(size: size, cornerRadius: 15, isDark: false, tint: .panel))
        XCTAssertTrue(same.0 === first.0)
        XCTAssertEqual(same.1, first.1)
        let dark = try XCTUnwrap(cache.image(size: size, cornerRadius: 15, isDark: true, tint: .panel))
        XCTAssertFalse(dark.0 === first.0)
        let darkWarmup = try XCTUnwrap(cache.warmup)
        await darkWarmup.value
        XCTAssertEqual(cache.cachedBytes, 10 * 16)
    }

    @MainActor
    func testPressureClearsBothCachesAndCancelsPendingWarmup() async throws {
        let center = NotificationCenter()
        let asset = try XCTUnwrap(StaticGlassAssetData(data: self.assetData()))
        let cache = StaticGlassImageCache(center: center, load: { _ in asset })
        let render = { cache.image(size: CGSize(width: 60, height: 30), cornerRadius: 15, isDark: false, tint: .panel)?.0 }
        let first = try XCTUnwrap(render())
        XCTAssertTrue(render() === first)
        let warmup = try XCTUnwrap(cache.warmup)
        center.post(UIApplication.DidReceiveMemoryWarningMessage())
        await warmup.value
        XCTAssertEqual(cache.cachedBytes, 0)
        XCTAssertFalse(try XCTUnwrap(render()) === first)
        XCTAssertEqual(cache.cachedBytes, 32)
    }

    @MainActor
    func testDifferentTintsDoNotReuseTheSameImage() throws {
        let asset = try XCTUnwrap(StaticGlassAssetData(data: self.assetData()))
        let cache = StaticGlassImageCache(load: { _ in asset })
        let size = CGSize(width: 60, height: 30)
        let first = try XCTUnwrap(cache.image(size: size, cornerRadius: 15, isDark: false, tint: .color(.blue)))
        let second = try XCTUnwrap(cache.image(size: size, cornerRadius: 15, isDark: false, tint: .color(.red)))
        let third = try XCTUnwrap(cache.image(size: size, cornerRadius: 15, isDark: false, tint: .color(.blue)))
        XCTAssertFalse(first.0 === second.0)
        XCTAssertTrue(first.0 === third.0)
    }

    @MainActor
    func testInvalidAndMissingAssetsDoNotStartWarmup() {
        let cache = StaticGlassImageCache(load: { _ in nil })
        XCTAssertNil(cache.image(size: .zero, cornerRadius: 0, isDark: false, tint: .panel))
        XCTAssertNil(cache.warmup)
        XCTAssertNil(cache.image(size: CGSize(width: 60, height: 30), cornerRadius: 15, isDark: false, tint: .panel))
        XCTAssertNil(cache.warmup)
    }
}
