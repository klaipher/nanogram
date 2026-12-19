import Foundation
import XCTest
@testable import TelegramCore

/// The emoji search categories are served from memory after the first read (r1215 IOS-IO-2) and never stale after a write.
final class OwnedValueMemoryCacheTests: XCTestCase {
    private final class Owner {
    }

    func testRemembersValueAndNothingPerOwner() {
        let cache = OwnedValueMemoryCache<Int64, String>()
        let a = Owner()
        let b = Owner()
        XCTAssertEqual(cache.lookup(owner: a, key: 0), .none)
        cache.store(owner: a, key: 0, value: "x", generation: cache.currentGeneration())
        cache.store(owner: b, key: 0, value: nil, generation: cache.currentGeneration())
        XCTAssertEqual(cache.lookup(owner: a, key: 0) ?? nil, "x")
        guard let forB = cache.lookup(owner: b, key: 0) else {
            return XCTFail("a stored nothing must be remembered")
        }
        XCTAssertNil(forB)
        XCTAssertEqual(cache.lookup(owner: a, key: 1), .none)
    }

    func testWriteInvalidatesAndRejectsReadsFromBefore() {
        let cache = OwnedValueMemoryCache<Int64, String>()
        let a = Owner()
        let staleGeneration = cache.currentGeneration()
        cache.store(owner: a, key: 0, value: "old", generation: staleGeneration)
        cache.invalidate()
        XCTAssertEqual(cache.lookup(owner: a, key: 0), .none)
        cache.store(owner: a, key: 0, value: "read before the write", generation: staleGeneration)
        XCTAssertEqual(cache.lookup(owner: a, key: 0), .none)
        cache.store(owner: a, key: 0, value: "new", generation: cache.currentGeneration())
        XCTAssertEqual(cache.lookup(owner: a, key: 0) ?? nil, "new")
    }

    func testReleasedOwnerIsNotServedToANewOne() {
        let cache = OwnedValueMemoryCache<Int64, String>()
        var a: Owner? = Owner()
        if let a = a {
            cache.store(owner: a, key: 0, value: "x", generation: cache.currentGeneration())
        }
        a = nil
        XCTAssertEqual(cache.lookup(owner: Owner(), key: 0), .none)
    }
}
