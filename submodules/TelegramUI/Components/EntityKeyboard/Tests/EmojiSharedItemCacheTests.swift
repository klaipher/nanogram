import Foundation
import UIKit
import XCTest
@testable import EntityKeyboard

final class EmojiSharedItemCacheTests: XCTestCase {
    private final class Box {
    }

    private typealias Cache = EmojiSharedItemCache<String, Int, Box>

    func testASecondChatGetsTheSameInstanceForAnEqualFingerprint() {
        let cache = Cache(observesMemoryWarnings: false)
        var built = 0
        let first = cache.value(for: "pack/1", fingerprint: 1, make: { built += 1; return Box() })
        let second = cache.value(for: "pack/1", fingerprint: 1, make: { built += 1; return Box() })
        XCTAssertTrue(first === second)
        XCTAssertEqual(built, 1)
    }

    func testAChangedFingerprintBuildsANewInstance() {
        let cache = Cache(observesMemoryWarnings: false)
        let first = cache.value(for: "pack/1", fingerprint: 1, make: { Box() })
        let second = cache.value(for: "pack/1", fingerprint: 2, make: { Box() })
        XCTAssertFalse(first === second)
        XCTAssertTrue(second === cache.value(for: "pack/1", fingerprint: 2, make: { Box() }))
    }

    func testTheCacheIsEmptiedAfterTheLastUserLeavesAndNotBefore() {
        let cache = Cache(keepAliveSeconds: 0.3, observesMemoryWarnings: false)
        cache.addUser()
        cache.addUser()
        _ = cache.value(for: "a", fingerprint: 1, make: { Box() })
        cache.removeUser()
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(cache.count, 1, "one user is left")
        cache.removeUser()
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(cache.count, 0)
    }

    func testANewUserDuringTheKeepAliveKeepsTheCache() {
        let cache = Cache(keepAliveSeconds: 0.3, observesMemoryWarnings: false)
        cache.addUser()
        _ = cache.value(for: "a", fingerprint: 1, make: { Box() })
        cache.removeUser()
        cache.addUser()
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(cache.count, 1)
    }

    func testAMemoryWarningEmptiesTheCache() {
        let cache = Cache()
        _ = cache.value(for: "a", fingerprint: 1, make: { Box() })
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(cache.count, 0)
    }
}
