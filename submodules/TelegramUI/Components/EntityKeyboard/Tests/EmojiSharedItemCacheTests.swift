import Foundation
import UIKit
import XCTest
import SwiftSignalKit
@testable import EntityKeyboard

final class EmojiSharedItemCacheTests: XCTestCase {
    private final class Box {
    }

    private typealias Cache = EmojiSharedItemCache<String, Int, Box>

    /// No clock and no queue: delayed work and off-thread releases are collected and run by the test.
    private final class Driver {
        var scheduled: [(delay: Double, work: () -> Void)] = []
        var released: [() -> Void] = []

        func makeCache(keepAliveSeconds: Double = 20.0, observesMemoryWarnings: Bool = false) -> Cache {
            return Cache(
                keepAliveSeconds: keepAliveSeconds,
                observesMemoryWarnings: observesMemoryWarnings,
                schedule: { [self] delay, work in
                    self.scheduled.append((delay, work))
                },
                release: { [self] work in
                    self.released.append(work)
                }
            )
        }

        func runScheduled() {
            let work = self.scheduled
            self.scheduled = []
            for item in work {
                item.work()
            }
        }

        func runReleases() {
            let work = self.released
            self.released = []
            for item in work {
                item()
            }
        }
    }

    func testASecondChatGetsTheSameInstanceForAnEqualFingerprint() {
        let cache = Driver().makeCache()
        let session = Cache.Session()
        var built = 0
        let first = cache.value(for: "pack/1", fingerprint: 1, session: session, make: { built += 1; return Box() })
        let second = cache.value(for: "pack/1", fingerprint: 1, session: session, make: { built += 1; return Box() })
        XCTAssertTrue(first === second)
        XCTAssertEqual(built, 1)
    }

    func testAChangedFingerprintBuildsANewInstance() {
        let cache = Driver().makeCache()
        let session = Cache.Session()
        let first = cache.value(for: "pack/1", fingerprint: 1, session: session, make: { Box() })
        let second = cache.value(for: "pack/1", fingerprint: 2, session: session, make: { Box() })
        XCTAssertFalse(first === second)
        XCTAssertTrue(second === cache.value(for: "pack/1", fingerprint: 2, session: session, make: { Box() }))
    }

    func testTheCacheIsEmptiedAfterTheLastUserLeavesAndNotBefore() {
        let driver = Driver()
        let cache = driver.makeCache(keepAliveSeconds: 20.0)
        let a = Cache.Session()
        let b = Cache.Session()
        cache.addUser(a)
        cache.addUser(b)
        _ = cache.value(for: "a", fingerprint: 1, session: a, make: { Box() })
        cache.commitPass(a, keys: ["a"])
        cache.removeUser(b)
        XCTAssertTrue(driver.scheduled.isEmpty, "one user is left: nothing is scheduled")
        driver.runScheduled()
        XCTAssertEqual(cache.count, 1)
        cache.removeUser(a)
        XCTAssertEqual(driver.scheduled.count, 1)
        XCTAssertEqual(driver.scheduled.first?.delay, 20.0)
        XCTAssertEqual(cache.count, 1, "kept for the keep-alive period")
        driver.runScheduled()
        XCTAssertEqual(cache.count, 0)
    }

    func testANewUserDuringTheKeepAliveKeepsTheCache() {
        let driver = Driver()
        let cache = driver.makeCache()
        let a = Cache.Session()
        cache.addUser(a)
        _ = cache.value(for: "a", fingerprint: 1, session: a, make: { Box() })
        cache.removeUser(a)
        cache.addUser(a)
        driver.runScheduled()
        XCTAssertEqual(cache.count, 1)
    }

    func testAMemoryWarningEmptiesTheCache() {
        let cache = Driver().makeCache(observesMemoryWarnings: true)
        let session = Cache.Session()
        _ = cache.value(for: "a", fingerprint: 1, session: session, make: { Box() })
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(cache.count, 0)
    }

    // RR-07: thousands of items must not be freed on the thread that posts the warning (main).
    func testRemovedEntriesAreFreedOnTheReleaseQueueNotOnTheCaller() {
        let driver = Driver()
        let cache = driver.makeCache()
        let session = Cache.Session()
        weak var weakBox: Box?
        autoreleasepool {
            let box = cache.value(for: "a", fingerprint: 1, session: session, make: { Box() })
            weakBox = box
        }
        XCTAssertNotNil(weakBox)
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
        XCTAssertNotNil(weakBox, "still alive: the release closure holds it until the queue runs")
        driver.runReleases()
        XCTAssertNil(weakBox)
    }

    // RR-03: only what the last pass of a subscribed signal asked for stays.
    func testACommittedPassDropsKeysItDidNotAskFor() {
        let driver = Driver()
        let cache = driver.makeCache()
        let session = Cache.Session()
        cache.addUser(session)
        _ = cache.value(for: "pack/1/plain", fingerprint: 1, session: session, make: { Box() })
        _ = cache.value(for: "pack/1/locked", fingerprint: 1, session: session, make: { Box() })
        cache.commitPass(session, keys: ["pack/1/plain", "pack/1/locked"])
        XCTAssertEqual(cache.count, 2)
        cache.commitPass(session, keys: ["pack/1/plain"])
        XCTAssertEqual(cache.count, 1)
        XCTAssertEqual(driver.released.count, 1, "the dropped entry goes to the release queue")
    }

    func testAnotherSignalsKeysSurviveAPass() {
        let driver = Driver()
        let cache = driver.makeCache()
        let chat = Cache.Session()
        let stickers = Cache.Session()
        cache.addUser(chat)
        cache.addUser(stickers)
        _ = cache.value(for: "emoji", fingerprint: 1, session: chat, make: { Box() })
        _ = cache.value(for: "sticker", fingerprint: 1, session: stickers, make: { Box() })
        cache.commitPass(stickers, keys: ["sticker"])
        XCTAssertEqual(cache.count, 2, "the chat's pass is still in progress: its key is wanted")
        cache.commitPass(chat, keys: ["emoji"])
        XCTAssertEqual(cache.count, 2)
        cache.removeUser(stickers)
        XCTAssertEqual(cache.count, 1, "the leaving signal's keys are no longer wanted")
    }

    // The leftover entries of the last signal go with the keep-alive release, not at once.
    func testTheLastSignalLeavingKeepsItsEntriesForTheKeepAlive() {
        let driver = Driver()
        let cache = driver.makeCache()
        let session = Cache.Session()
        cache.addUser(session)
        _ = cache.value(for: "a", fingerprint: 1, session: session, make: { Box() })
        cache.removeUser(session)
        XCTAssertEqual(cache.count, 1)
    }

    func testAPassCommittedAfterTheLastSubscriptionEndedChangesNothing() {
        let driver = Driver()
        let cache = driver.makeCache()
        let session = Cache.Session()
        cache.addUser(session)
        _ = cache.value(for: "a", fingerprint: 1, session: session, make: { Box() })
        cache.removeUser(session)
        cache.commitPass(session, keys: [])
        XCTAssertEqual(cache.count, 1)
        XCTAssertEqual(cache.currentUserCount, 0)
    }

    // RR-10: the signal wrapper counts users for as long as the subscription lives.
    func testASubscribedSignalCountsAsAUserUntilDisposed() {
        let cache = Driver().makeCache()
        let session = Cache.Session()
        let pipe = ValuePipe<Int>()
        let signal: Signal<Int, NoError> = pipe.signal() |> usingSharedItemCache(cache, session: session)
        XCTAssertEqual(cache.currentUserCount, 0)
        let disposable = signal.start(next: { _ in })
        XCTAssertEqual(cache.currentUserCount, 1)
        pipe.putNext(1)
        XCTAssertEqual(cache.currentUserCount, 1, "the signal never completes: still a user")
        disposable.dispose()
        XCTAssertEqual(cache.currentUserCount, 0)
    }

    // RR-02: a caller that wants one value (EntityInputView) adds take(1) and the user goes when the value arrives.
    func testTakeOneReleasesTheUserAfterTheFirstValue() {
        let cache = Driver().makeCache()
        let session = Cache.Session()
        let pipe = ValuePipe<Int>()
        var received: [Int] = []
        let signal: Signal<Int, NoError> = pipe.signal() |> usingSharedItemCache(cache, session: session) |> take(1)
        _ = signal.start(next: { received.append($0) })
        XCTAssertEqual(cache.currentUserCount, 1)
        pipe.putNext(7)
        XCTAssertEqual(received, [7])
        XCTAssertEqual(cache.currentUserCount, 0)
    }

    func testWithoutTakeOneADroppedDisposableLeavesTheUserForever() {
        let cache = Driver().makeCache()
        let session = Cache.Session()
        let pipe = ValuePipe<Int>()
        let signal: Signal<Int, NoError> = pipe.signal() |> usingSharedItemCache(cache, session: session)
        let _ = signal.start(next: { _ in })
        pipe.putNext(7)
        XCTAssertEqual(cache.currentUserCount, 1, "documents the leak RR-02 fixes with take(1)")
    }

    func testTwoSubscriptionsOfOneSignalCountTwice() {
        let cache = Driver().makeCache()
        let session = Cache.Session()
        let pipe = ValuePipe<Int>()
        let signal: Signal<Int, NoError> = pipe.signal() |> usingSharedItemCache(cache, session: session)
        let first = signal.start(next: { _ in })
        let second = signal.start(next: { _ in })
        XCTAssertEqual(cache.currentUserCount, 2)
        first.dispose()
        XCTAssertEqual(cache.currentUserCount, 1)
        second.dispose()
        XCTAssertEqual(cache.currentUserCount, 0)
    }
}
