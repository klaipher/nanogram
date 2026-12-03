import XCTest
import SwiftSignalKit
import AccountContext

// Owner decision 2026-12-02: a video's preload runs once. The chat's prefetcher (messages just off screen) and the
// bubble (on screen) each started their own `preloadVideoResource` for the same video: scrolled into view, the
// prefetcher's was cancelled and the bubble's started over. `SharedPreloadRegistry` runs one per key for all holders.
final class SharedPreloadRegistryTests: XCTestCase {
    private final class Counts {
        private let value = Atomic<(starts: Int, disposals: Int)>(value: (0, 0))

        var starts: Int {
            return self.value.with { $0.starts }
        }

        var disposals: Int {
            return self.value.with { $0.disposals }
        }

        /// A preload that runs until disposed, or completes at once with `completes`.
        func preload(completes: Bool = false) -> () -> Signal<Never, NoError> {
            return { [weak self] in
                return Signal { subscriber in
                    let _ = self?.value.modify { ($0.starts + 1, $0.disposals) }
                    if completes {
                        subscriber.putCompletion()
                    }
                    return ActionDisposable {
                        let _ = self?.value.modify { ($0.starts, $0.disposals + 1) }
                    }
                }
            }
        }
    }

    private func makeRegistry(releaseDelay: Double = 0.2) -> SharedPreloadRegistry<Int> {
        return SharedPreloadRegistry<Int>(queue: Queue(name: "SharedPreloadRegistryTests"), releaseDelay: releaseDelay)
    }

    private func wait(_ seconds: Double) {
        Thread.sleep(forTimeInterval: seconds)
    }

    func testTwoHoldersRunOnePreload() {
        let registry = self.makeRegistry()
        let counts = Counts()
        let first = registry.preload(key: 1, start: counts.preload()).start()
        let second = registry.preload(key: 1, start: counts.preload()).start()
        XCTAssertEqual(registry.activeKeyCount(), 1)
        XCTAssertEqual(counts.starts, 1, "the second holder started a second preload")
        first.dispose()
        second.dispose()
    }

    func testAHandOffKeepsThePreloadRunning() {
        let registry = self.makeRegistry(releaseDelay: 0.3)
        let counts = Counts()
        // The prefetcher lets go as the bubble comes on screen, in either order.
        let prefetcher = registry.preload(key: 1, start: counts.preload()).start()
        prefetcher.dispose()
        let bubble = registry.preload(key: 1, start: counts.preload()).start()
        self.wait(0.5)
        XCTAssertEqual(registry.activeKeyCount(), 1)
        XCTAssertEqual(counts.starts, 1, "the hand-off started the preload over")
        XCTAssertEqual(counts.disposals, 0, "the hand-off cancelled the preload")
        bubble.dispose()
    }

    func testThePreloadStopsShortlyAfterTheLastHolderLeaves() {
        // 0.2 s between the release and its stop, and 0.3 s after it: both checks have at least 0.2 s of margin.
        let registry = self.makeRegistry(releaseDelay: 0.2)
        let counts = Counts()
        let holder = registry.preload(key: 1, start: counts.preload()).start()
        XCTAssertEqual(registry.activeKeyCount(), 1)
        holder.dispose()
        XCTAssertEqual(registry.activeKeyCount(), 1, "stopped before the hand-off delay")
        self.wait(0.5)
        XCTAssertEqual(registry.activeKeyCount(), 0)
        XCTAssertEqual(counts.disposals, 1)

        // Wanted again later: it runs again.
        let again = registry.preload(key: 1, start: counts.preload()).start()
        XCTAssertEqual(registry.activeKeyCount(), 1)
        XCTAssertEqual(counts.starts, 2)
        again.dispose()
    }

    func testTheStopWaitsForTheLastRelease() {
        let registry = self.makeRegistry(releaseDelay: 1.0)
        let counts = Counts()
        let first = registry.preload(key: 1, start: counts.preload()).start()
        first.dispose()
        self.wait(0.5)
        let second = registry.preload(key: 1, start: counts.preload()).start()
        second.dispose()
        // Past the first release's stop time, before the second's.
        self.wait(0.7)
        XCTAssertEqual(registry.activeKeyCount(), 1, "stopped on an earlier release's schedule")
        self.wait(0.6)
        XCTAssertEqual(registry.activeKeyCount(), 0)
        XCTAssertEqual(counts.starts, 1)
    }

    func testAFinishedPreloadIsNotRunAgainWhileHeld() {
        let registry = self.makeRegistry()
        let counts = Counts()
        var completed = false
        let first = registry.preload(key: 1, start: counts.preload(completes: true)).start(completed: {
            completed = true
        })
        XCTAssertEqual(registry.activeKeyCount(), 1)
        XCTAssertFalse(completed, "a holder's signal completed: its hold would end with the preload")
        let second = registry.preload(key: 1, start: counts.preload(completes: true)).start()
        XCTAssertEqual(registry.activeKeyCount(), 1)
        XCTAssertEqual(counts.starts, 1)
        first.dispose()
        second.dispose()
    }

    func testOtherKeysRunTheirOwn() {
        let registry = self.makeRegistry()
        let counts = Counts()
        let first = registry.preload(key: 1, start: counts.preload()).start()
        let second = registry.preload(key: 2, start: counts.preload()).start()
        XCTAssertEqual(registry.activeKeyCount(), 2)
        XCTAssertEqual(counts.starts, 2)
        first.dispose()
        second.dispose()
    }

    func testDisposingTwiceReleasesOnce() {
        let registry = self.makeRegistry(releaseDelay: 0.1)
        let counts = Counts()
        let first = registry.preload(key: 1, start: counts.preload()).start()
        let second = registry.preload(key: 1, start: counts.preload()).start()
        first.dispose()
        first.dispose()
        self.wait(0.3)
        XCTAssertEqual(registry.activeKeyCount(), 1, "one holder's double dispose released the other's hold")
        XCTAssertEqual(counts.disposals, 0)
        second.dispose()
    }
}
