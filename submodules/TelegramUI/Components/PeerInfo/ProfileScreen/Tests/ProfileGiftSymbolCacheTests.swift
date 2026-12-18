import XCTest
import SwiftSignalKit

final class ProfileGiftSymbolCacheTests: XCTestCase {
    private final class Texture {}

    func testMissKeepsBothSubscribersUntilTheFinalTexture() {
        let cache = ProfileGiftSymbolCache<Texture>()
        let texture = Texture()
        var deliver: ((Texture?, Bool) -> Void)?
        var cancelled = 0
        var results: [Texture?] = []
        for _ in 0 ..< 2 {
            cache.get(id: 1, load: { callback in
                XCTAssertNil(deliver)
                deliver = callback
                return ActionDisposable { cancelled += 1 }
            }, completion: { results.append($0) })
        }
        deliver?(nil, false)
        XCTAssertTrue(results.isEmpty)
        XCTAssertEqual(cancelled, 0)
        deliver?(texture, true)
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results.allSatisfy { $0 === texture })
        XCTAssertEqual(cancelled, 1)
        cache.get(id: 1, load: { _ in
            XCTFail("A ready texture should be reused")
            return EmptyDisposable
        }, completion: { XCTAssertTrue($0 === texture) })
    }

    func testImmediateFailureCanRetryAndOldCallbackCannotResolveRetry() {
        let cache = ProfileGiftSymbolCache<Texture>()
        var late: ((Texture?, Bool) -> Void)?
        var cancelled = 0
        var failed = false
        cache.get(id: 1, load: { callback in
            late = callback
            callback(nil, true)
            return ActionDisposable { cancelled += 1 }
        }, completion: { failed = $0 == nil })
        XCTAssertTrue(failed)
        XCTAssertEqual(cancelled, 1)
        let expected = Texture()
        var result: Texture?
        cache.get(id: 1, load: { callback in
            late?(Texture(), true)
            callback(expected, true)
            return ActionDisposable { cancelled += 1 }
        }, completion: { result = $0 })
        XCTAssertTrue(result === expected)
        XCTAssertEqual(cancelled, 2)
    }

    func testOnlyRecentTexturesRemainOwnedByTheCache() {
        let cache = ProfileGiftSymbolCache<Texture>()
        weak var oldest: Texture?
        weak var newest: Texture?
        for index in 0 ... ProfileGiftSymbolCache<Texture>.limit {
            cache.get(id: Int64(index), load: { callback in
                callback(Texture(), true)
                return EmptyDisposable
            }, completion: { texture in
                if index == 0 {
                    oldest = texture
                }
                newest = texture
            })
        }
        XCTAssertNil(oldest)
        XCTAssertNotNil(newest)
    }
}
