import Foundation
import UIKit
import XCTest
import SwiftSignalKit
import Postbox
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
        XCTAssertTrue(driver.scheduled.allSatisfy { $0.delay == 0.0 }, "one user is left: no keep-alive is scheduled, only the prune")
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
        driver.runScheduled()
        XCTAssertEqual(cache.count, 1, "the leaving signal's keys are no longer wanted: pruned by the scheduled work")
    }

    // CR-1: removeUser runs on the disposing thread (often main): no entry is looked at there.
    func testRemoveUserDoesNoPruneWorkSynchronously() {
        let driver = Driver()
        let cache = driver.makeCache()
        let chat = Cache.Session()
        let stickers = Cache.Session()
        cache.addUser(chat)
        cache.addUser(stickers)
        _ = cache.value(for: "emoji", fingerprint: 1, session: chat, make: { Box() })
        _ = cache.value(for: "sticker", fingerprint: 1, session: stickers, make: { Box() })
        cache.commitPass(chat, keys: ["emoji"])
        cache.commitPass(stickers, keys: ["sticker"])
        driver.scheduled = []
        driver.released = []
        cache.removeUser(stickers)
        XCTAssertEqual(cache.count, 2, "nothing was pruned on the calling thread")
        XCTAssertEqual(driver.scheduled.count, 1, "the prune is scheduled on the utility queue")
        XCTAssertEqual(driver.scheduled.first?.delay, 0.0)
        driver.runScheduled()
        XCTAssertEqual(cache.count, 1)
        // Two removals before the queue runs schedule one prune.
        let third = Cache.Session()
        cache.addUser(third)
        cache.addUser(stickers)
        driver.scheduled = []
        cache.removeUser(stickers)
        cache.removeUser(third)
        XCTAssertEqual(driver.scheduled.count, 1)
    }

    func testAScheduledPruneAfterTheLastUserLeftKeepsTheEntriesForTheKeepAlive() {
        let driver = Driver()
        let cache = driver.makeCache()
        let a = Cache.Session()
        let b = Cache.Session()
        cache.addUser(a)
        cache.addUser(b)
        _ = cache.value(for: "a", fingerprint: 1, session: a, make: { Box() })
        _ = cache.value(for: "b", fingerprint: 1, session: b, make: { Box() })
        cache.commitPass(a, keys: ["a"])
        cache.commitPass(b, keys: ["b"])
        cache.removeUser(b)
        cache.removeUser(a)
        // Runs the prune scheduled by the first removal, then the keep-alive release (generation is current).
        let prune = driver.scheduled.first { $0.delay == 0.0 }
        prune?.work()
        XCTAssertEqual(cache.count, 2, "no user left: the keep-alive owns the entries")
    }

    // CR-2: chat A, back, chat B within the keep-alive: B's sticker pass commits before its emoji pass.
    func testAFirstCommitDoesNotPruneWhatAnotherSignalHasNotReachedYet() {
        let driver = Driver()
        let cache = driver.makeCache()
        let emojiA = Cache.Session()
        let stickersA = Cache.Session()
        cache.addUser(emojiA)
        cache.addUser(stickersA)
        _ = cache.value(for: "emoji", fingerprint: 1, session: emojiA, make: { Box() })
        _ = cache.value(for: "sticker", fingerprint: 1, session: stickersA, make: { Box() })
        cache.commitPass(emojiA, keys: ["emoji"])
        cache.commitPass(stickersA, keys: ["sticker"])
        cache.removeUser(emojiA)
        cache.removeUser(stickersA)
        XCTAssertEqual(cache.count, 2, "kept for the keep-alive")
        let emojiB = Cache.Session()
        let stickersB = Cache.Session()
        cache.addUser(emojiB)
        cache.addUser(stickersB)
        driver.runScheduled()
        XCTAssertEqual(cache.count, 2, "the keep-alive of chat A is stale now that B subscribed")
        var built = 0
        _ = cache.value(for: "sticker", fingerprint: 1, session: stickersB, make: { built += 1; return Box() })
        cache.commitPass(stickersB, keys: ["sticker"])
        XCTAssertEqual(cache.count, 2, "the emoji signal has not committed a pass yet: its kept entry stays")
        _ = cache.value(for: "emoji", fingerprint: 1, session: emojiB, make: { built += 1; return Box() })
        XCTAssertEqual(built, 0, "both entries were reused")
        cache.commitPass(emojiB, keys: ["emoji"])
        XCTAssertEqual(cache.count, 2)
    }

    func testBeforeEverySignalCommittedOnlyTheCommittingSignalsOwnDiffIsPruned() {
        let driver = Driver()
        let cache = driver.makeCache()
        let emoji = Cache.Session()
        let stickers = Cache.Session()
        cache.addUser(emoji)
        cache.addUser(stickers)
        for key in ["s1", "s2", "shared"] {
            _ = cache.value(for: key, fingerprint: 1, session: stickers, make: { Box() })
        }
        _ = cache.value(for: "kept", fingerprint: 1, session: stickers, make: { Box() })
        _ = cache.value(for: "shared", fingerprint: 1, session: emoji, make: { Box() })
        cache.commitPass(stickers, keys: ["s1", "s2", "shared", "kept"])
        cache.commitPass(stickers, keys: ["s1", "shared"])
        // emoji has not committed: "s2" and "kept" were this signal's own and are gone, "shared" stays for the emoji signal.
        XCTAssertEqual(cache.count, 2)
        cache.commitPass(stickers, keys: ["s1"])
        XCTAssertEqual(cache.count, 2, "\"shared\" is still asked for by the emoji signal's pass in progress")
    }

    // CR-3: the union and the scan run outside the lock; the lock is held only for the snapshots and the removal.
    func testAPruneDoesNotHoldTheLockWhileItComputes() {
        final class ProbeKey: Hashable {
            static var onHash: (() -> Void)?
            let id: Int
            init(_ id: Int) {
                self.id = id
            }
            static func == (lhs: ProbeKey, rhs: ProbeKey) -> Bool {
                return lhs.id == rhs.id
            }
            func hash(into hasher: inout Hasher) {
                hasher.combine(self.id)
                ProbeKey.onHash?()
            }
        }
        let cache = EmojiSharedItemCache<ProbeKey, Int, Box>(observesMemoryWarnings: false, schedule: { _, _ in }, release: { _ in })
        let first = EmojiSharedItemCache<ProbeKey, Int, Box>.Session()
        let second = EmojiSharedItemCache<ProbeKey, Int, Box>.Session()
        cache.addUser(first)
        cache.addUser(second)
        var keys = Set<ProbeKey>()
        for index in 0 ..< 4000 {
            let key = ProbeKey(index)
            keys.insert(key)
            _ = cache.value(for: key, fingerprint: 1, session: second, make: { Box() })
        }
        cache.commitPass(second, keys: keys)
        var hashes = 0
        var probesThatGotTheLock = 0
        var probes = 0
        ProbeKey.onHash = {
            hashes += 1
            if hashes % 2500 != 0 {
                return
            }
            probes += 1
            let semaphore = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                _ = cache.count
                semaphore.signal()
            }
            if semaphore.wait(timeout: .now() + 0.2) == .success {
                probesThatGotTheLock += 1
            }
        }
        cache.commitPass(first, keys: [])
        ProbeKey.onHash = nil
        XCTAssertGreaterThan(probes, 2)
        XCTAssertGreaterThan(probesThatGotTheLock, 0, "another thread could take the lock while the prune hashed keys")
    }

    // CR-4: the thread that calls into the cache never frees the removed entries, whatever the queue's timing.
    func testRemovedEntriesAreNeverFreedByTheCallerEvenWhenTheQueueRunsAtOnce() {
        final class Tracked {
            static var freedOn: [Thread] = []
            deinit {
                Tracked.freedOn.append(Thread.current)
            }
        }
        Tracked.freedOn = []
        let cache = EmojiSharedItemCache<String, Int, Tracked>(observesMemoryWarnings: false, schedule: { _, _ in }, release: { work in
            // Another thread runs the work before the calling function returns.
            let done = DispatchSemaphore(value: 0)
            Thread(block: {
                work()
                done.signal()
            }).start()
            done.wait()
        })
        let session = EmojiSharedItemCache<String, Int, Tracked>.Session()
        cache.addUser(session)
        _ = cache.value(for: "a", fingerprint: 1, session: session, make: { Tracked() })
        _ = cache.value(for: "b", fingerprint: 1, session: session, make: { Tracked() })
        cache.commitPass(session, keys: [])
        cache.removeAll()
        let caller = Thread.current
        XCTAssertEqual(Tracked.freedOn.count, 2)
        XCTAssertFalse(Tracked.freedOn.contains { $0 === caller }, "freed on the release thread")
    }

    // CR-5: the key tells variants apart.
    func testKeysThatDifferOnlyInIconOrTintAreUnequal() {
        let collection = ItemCollectionId(namespace: 1, id: 7)
        let index = ItemCollectionItemIndex(index: 3, id: 9)
        func key(_ icon: EmojiPagerContentComponent.Item.Icon, _ tint: EmojiPagerContentComponent.Item.TintMode) -> EmojiPanelItemKey {
            return EmojiPanelItemKey(collectionId: collection, itemIndex: index, icon: icon, tintMode: tint)
        }
        XCTAssertEqual(key(.none, .primary), key(.none, .primary))
        XCTAssertNotEqual(key(.none, .primary), key(.locked, .primary))
        XCTAssertNotEqual(key(.none, .primary), key(.premium, .primary))
        XCTAssertNotEqual(key(.text("a"), .primary), key(.text("b"), .primary))
        XCTAssertNotEqual(key(.none, .primary), key(.none, .accent))
        XCTAssertNotEqual(key(.none, .primary), key(.none, .none))
        XCTAssertNotEqual(key(.none, .custom(.red)), key(.none, .custom(.blue)))
        XCTAssertEqual(key(.none, .custom(.red)), key(.none, .custom(.red)))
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
