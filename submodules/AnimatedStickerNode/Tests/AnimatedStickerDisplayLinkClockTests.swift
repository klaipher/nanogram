import Foundation
import XCTest
import SwiftSignalKit
import Display
@testable import AnimatedStickerNode

/// The display-link clock (2026-12-17): one tick per refresh from the shared display link, each sticker on its own rate and
/// phase, every due sticker of a tick in one main-thread block, a frame-rate hint from the highest content rate, half
/// rates under Low Power Mode or thermal pressure, and no link while nothing plays. The link is a fake here: the tests
/// fire refreshes themselves with synthetic target timestamps.
final class AnimatedStickerDisplayLinkClockTests: XCTestCase {
    private let background = Notification.Name("AnimatedStickerDisplayLinkClockTests.background")
    private let foreground = Notification.Name("AnimatedStickerDisplayLinkClockTests.foreground")

    private final class FakeLinks {
        private let lock = NSLock()
        private(set) var requests: [Int] = []
        private(set) var invalidations = 0
        private var handler: ((UInt64) -> Void)?
        private(set) var liveRate: Int?

        lazy var factory: AnimatedStickerFrameDriver.LinkFactory = { [weak self] framesPerSecond, handler in
            guard let self else {
                return Detached()
            }
            self.lock.lock()
            self.requests.append(framesPerSecond)
            self.handler = handler
            self.liveRate = framesPerSecond
            self.lock.unlock()
            return FakeLink(owner: self)
        }

        final class Detached: AnimatedStickerFrameDriver.ClockLink {
            func invalidate() {
            }
        }

        final class FakeLink: AnimatedStickerFrameDriver.ClockLink {
            let owner: FakeLinks
            init(owner: FakeLinks) {
                self.owner = owner
            }
            func invalidate() {
                self.owner.lock.lock()
                self.owner.invalidations += 1
                self.owner.liveRate = nil
                self.owner.handler = nil
                self.owner.lock.unlock()
            }
        }

        /// One refresh, on the main thread, as the shared link delivers it.
        func fire(target: UInt64) {
            self.lock.lock()
            let handler = self.handler
            self.lock.unlock()
            handler?(target)
        }

        var snapshot: (requests: [Int], live: Int?, invalidations: Int) {
            self.lock.lock()
            defer {
                self.lock.unlock()
            }
            return (self.requests, self.liveRate, self.invalidations)
        }
    }

    private final class Log {
        private let lock = NSLock()
        private var frames: [Int: Int] = [:]
        private var skipped: [Int: Int] = [:]
        private var batches: [ObjectIdentifier] = []
        private var held: [AnimationRenderHopBatch] = []
        private var mainBlocks = 0

        func frame(_ id: Int) {
            self.lock.lock()
            self.frames[id, default: 0] += 1
            self.lock.unlock()
        }

        func skip(_ id: Int, _ count: Int) {
            self.lock.lock()
            self.skipped[id, default: 0] += count
            self.lock.unlock()
        }

        func main(batch: AnimationRenderHopBatch?) {
            self.lock.lock()
            if let batch, !self.batches.contains(ObjectIdentifier(batch)) {
                self.batches.append(ObjectIdentifier(batch))
                self.held.append(batch)
            }
            self.lock.unlock()
        }

        var snapshot: (frames: [Int: Int], skipped: [Int: Int], batches: Int) {
            self.lock.lock()
            defer {
                self.lock.unlock()
            }
            return (self.frames, self.skipped, self.batches.count)
        }
    }

    private struct Fixture {
        let queue: Queue
        let center: NotificationCenter
        let links: FakeLinks
        let driver: AnimatedStickerFrameDriver
        let log: Log
        var divisor: Atomic<Int>
        var clock: Atomic<AnimatedStickerClock>
    }

    private func makeFixture(divisor: Int = 1) -> Fixture {
        let queue = Queue(name: "AnimatedStickerDisplayLinkClockTests")
        let center = NotificationCenter()
        let links = FakeLinks()
        let divisorBox = Atomic<Int>(value: divisor)
        let clockBox = Atomic<AnimatedStickerClock>(value: .displayLink)
        let driver = AnimatedStickerFrameDriver(queue: queue, didEnterBackground: self.background, willEnterForeground: self.foreground, notificationCenter: center, clock: { clockBox.with { $0 } }, rateDivisor: {
            return divisorBox.with { $0 }
        }, linkFactory: links.factory)
        return Fixture(queue: queue, center: center, links: links, driver: driver, log: Log(), divisor: divisorBox, clock: clockBox)
    }

    private func add(_ fixture: Fixture, id: Int, framesPerSecond: Int, repeats: Bool = true) -> AnimatedStickerFrameDriver.Playback {
        var playback: AnimatedStickerFrameDriver.Playback?
        let log = fixture.log
        fixture.queue.sync {
            playback = fixture.driver.add(framesPerSecond: framesPerSecond, repeats: repeats, takeFrame: {
                log.frame(id)
                return { batch in
                    log.main(batch: batch)
                }
            }, prepareNextFrame: {
            }, skipFrames: { count in
                log.skip(id, count)
            })
        }
        guard let playback else {
            preconditionFailure("queue.sync ran the block")
        }
        return playback
    }

    private func spin(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
    }

    /// Fires `count` refreshes `interval` apart, starting two intervals after now, waiting for each tick to finish.
    private func fireRefreshes(_ fixture: Fixture, count: Int, interval: Double, from start: UInt64? = nil) -> UInt64 {
        var target = (start ?? DispatchTime.now().uptimeNanoseconds) + UInt64(2.0 * interval * 1e9)
        for _ in 0 ..< count {
            fixture.links.fire(target: target)
            fixture.queue.sync {}
            RunLoop.main.run(until: Date().addingTimeInterval(0.0005))
            target += UInt64(interval * 1e9)
        }
        fixture.queue.sync {}
        self.spin(0.02)
        return target
    }

    func testTheLinkIsAskedForOnceAtTheRateOfTheFastestSticker() {
        let fixture = self.makeFixture()
        let thirty = self.add(fixture, id: 1, framesPerSecond: 30)
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.requests, [30], "stickers up to 30 fps ask for the 15-30-30 range")
        let sixty = self.add(fixture, id: 2, framesPerSecond: 60)
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.requests, [30, 60], "a 60 fps sticker asks for 30-60-60")
        XCTAssertEqual(fixture.links.snapshot.live, 60)
        sixty.invalidate()
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.live, 30, "back to the lower hint when the fast one stops")
        thirty.invalidate()
        self.spin(0.05)
    }

    func testTheLinkGoesWhenNothingPlaysAndNothingTicksAfter() {
        let fixture = self.makeFixture()
        let playback = self.add(fixture, id: 1, framesPerSecond: 30)
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.live, 30)
        playback.invalidate()
        fixture.queue.sync {}
        self.spin(0.05)
        let snapshot = fixture.links.snapshot
        XCTAssertNil(snapshot.live, "no sticker plays: no link, no idle wake-ups")
        XCTAssertEqual(snapshot.invalidations, snapshot.requests.count)
        var isArmed = true
        fixture.queue.sync {
            isArmed = fixture.driver.isArmedForTesting
        }
        XCTAssertFalse(isArmed)
        // A sticker that starts again brings the link back.
        let again = self.add(fixture, id: 2, framesPerSecond: 60)
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.live, 60)
        again.invalidate()
        fixture.queue.sync {}
        self.spin(0.05)
    }

    func testEveryStickerKeepsItsOwnRateAndAllDueOnesShareOneMainBlockPerRefresh() {
        let fixture = self.makeFixture()
        let rates = [60, 30, 24, 20]
        var playbacks: [AnimatedStickerFrameDriver.Playback] = []
        for (index, rate) in rates.enumerated() {
            playbacks.append(self.add(fixture, id: index, framesPerSecond: rate))
        }
        self.spin(0.05)
        // Two seconds of 60 Hz refreshes.
        let refreshes = 120
        _ = self.fireRefreshes(fixture, count: refreshes, interval: 1.0 / 60.0)
        playbacks.forEach { $0.invalidate() }
        fixture.queue.sync {}
        let snapshot = fixture.log.snapshot
        for (index, rate) in rates.enumerated() {
            XCTAssertEqual(Double(snapshot.frames[index] ?? 0), Double(rate) * 2.0, accuracy: 4.0, "sticker \(index) keeps its \(rate) fps")
        }
        XCTAssertLessThanOrEqual(snapshot.batches, refreshes, "never more than one main-thread block per refresh")
        XCTAssertGreaterThan(snapshot.batches, 100, "the 60 fps sticker is due on nearly every refresh")
    }

    func testStickersOfOneRefreshGoToMainInOneBlockNotOneEach() {
        let fixture = self.makeFixture()
        var playbacks: [AnimatedStickerFrameDriver.Playback] = []
        for id in 0 ..< 6 {
            playbacks.append(self.add(fixture, id: id, framesPerSecond: 30))
            Thread.sleep(forTimeInterval: 0.003)
        }
        self.spin(0.05)
        _ = self.fireRefreshes(fixture, count: 60, interval: 1.0 / 60.0)
        playbacks.forEach { $0.invalidate() }
        fixture.queue.sync {}
        let snapshot = fixture.log.snapshot
        let total = snapshot.frames.values.reduce(0, +)
        XCTAssertGreaterThan(total, 6 * 25, "six stickers of 30 fps over a second")
        XCTAssertLessThanOrEqual(snapshot.batches, 60, "one block per refresh, not one per sticker")
        XCTAssertLessThan(snapshot.batches * 3, total, "the frames share blocks")
    }

    func testLowPowerModeHalvesEveryRateAndKeepsTheSpeedBySkippingFrames() {
        let fixture = self.makeFixture(divisor: 2)
        let sixty = self.add(fixture, id: 1, framesPerSecond: 60)
        let thirty = self.add(fixture, id: 2, framesPerSecond: 30)
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.requests, [30], "60 fps content halved to 30: the 15-30-30 range")
        _ = self.fireRefreshes(fixture, count: 120, interval: 1.0 / 60.0)
        sixty.invalidate()
        thirty.invalidate()
        fixture.queue.sync {}
        let snapshot = fixture.log.snapshot
        XCTAssertEqual(Double(snapshot.frames[1] ?? 0), 60.0, accuracy: 4.0, "30 shown frames a second over two seconds")
        XCTAssertEqual(Double(snapshot.frames[2] ?? 0), 30.0, accuracy: 4.0, "15 a second")
        // One content frame dropped for each shown one (more after a late tick): the animation keeps its speed.
        XCTAssertEqual(Double((snapshot.skipped[1] ?? 0) + (snapshot.frames[1] ?? 0)), 120.0, accuracy: 6.0)
        XCTAssertGreaterThanOrEqual(snapshot.skipped[1] ?? 0, snapshot.frames[1] ?? 0)
    }

    func testThePowerStateChangingMidPlayHalvesAndRestoresTheRate() {
        let fixture = self.makeFixture(divisor: 1)
        let playback = self.add(fixture, id: 1, framesPerSecond: 60)
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.live, 60)
        XCTAssertEqual(fixture.divisor.swap(2), 1)
        fixture.center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        fixture.queue.sync {}
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.live, 30, "serious thermal state: the hint drops to the 15-30-30 range")
        XCTAssertEqual(fixture.divisor.swap(1), 2)
        fixture.center.post(name: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil)
        fixture.queue.sync {}
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.live, 60, "and back")
        playback.invalidate()
        fixture.queue.sync {}
        self.spin(0.05)
    }

    func testNoLinkInTheBackgroundAndItReturnsWithTheStickers() {
        let fixture = self.makeFixture()
        let playback = self.add(fixture, id: 1, framesPerSecond: 30)
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.live, 30)
        fixture.center.post(name: self.background, object: nil)
        fixture.queue.sync {}
        self.spin(0.05)
        XCTAssertNil(fixture.links.snapshot.live)
        fixture.center.post(name: self.foreground, object: nil)
        fixture.queue.sync {}
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.live, 30)
        playback.invalidate()
        fixture.queue.sync {}
        self.spin(0.05)
    }

    func testAFirstFrameOnlyPlaybackFiresOnceAndReleasesTheLink() {
        let fixture = self.makeFixture()
        let playback = self.add(fixture, id: 1, framesPerSecond: 30, repeats: false)
        self.spin(0.05)
        _ = self.fireRefreshes(fixture, count: 20, interval: 1.0 / 60.0)
        XCTAssertEqual(fixture.log.snapshot.frames[1], 1)
        XCTAssertNil(fixture.links.snapshot.live, "its only frame went: no link")
        playback.invalidate()
    }

    func testTheTimerFlagKeepsTheOldPathAndAsksForNoLink() {
        let queue = Queue(name: "AnimatedStickerDisplayLinkClockTests.timer")
        let links = FakeLinks()
        let log = Log()
        let driver = AnimatedStickerFrameDriver(queue: queue, didEnterBackground: self.background, willEnterForeground: self.foreground, notificationCenter: NotificationCenter(), clock: { .timer }, rateDivisor: { 2 }, linkFactory: links.factory)
        var playback: AnimatedStickerFrameDriver.Playback?
        queue.sync {
            playback = driver.add(framesPerSecond: 60, repeats: true, takeFrame: {
                log.frame(1)
                return nil
            }, prepareNextFrame: {
            }, skipFrames: { count in
                log.skip(1, count)
            })
        }
        self.spin(0.5)
        playback?.invalidate()
        queue.sync {}
        XCTAssertTrue(links.snapshot.requests.isEmpty, "the timer clock never touches the display link")
        XCTAssertEqual(Double(log.snapshot.frames[1] ?? 0), 30.0, accuracy: 8.0, "60 fps on the timer, whatever the power state")
        XCTAssertNil(log.snapshot.skipped[1], "the timer clock never skips")
    }

    // MARK: speed independent of the link and of hitches

    /// Fires a link at `linkHz` for `seconds` of synthetic time (a 100 ms hitch with no refresh after one second) and returns
    /// the content frames the sticker moved on (shown and dropped) against what its rate says it should have.
    private func contentSpeed(fps: Int, divisor: Int, linkHz: Double, seconds: Double) -> (moved: Int, expected: Double) {
        let fixture = self.makeFixture(divisor: divisor)
        let begin = DispatchTime.now().uptimeNanoseconds
        let playback = self.add(fixture, id: 1, framesPerSecond: fps)
        self.spin(0.02)
        var t = 0.0
        var hitched = false
        var last = 0.0
        while t <= seconds {
            fixture.links.fire(target: begin + UInt64(t * 1e9))
            fixture.queue.sync {}
            last = t
            t += 1.0 / linkHz
            if !hitched && t >= 1.0 {
                hitched = true
                t += 0.1
            }
        }
        fixture.queue.sync {}
        self.spin(0.02)
        playback.invalidate()
        fixture.queue.sync {}
        let snapshot = fixture.log.snapshot
        let moved = (snapshot.frames[1] ?? 0) + (snapshot.skipped[1] ?? 0)
        return (moved, Double(fps) * last)
    }

    func testStickersKeepTheirSpeedOnLinksOf24To120HzWithAHitch() {
        for linkHz in [24.0, 40.0, 48.0, 80.0, 120.0] {
            for fps in [25, 30, 60] {
                let result = self.contentSpeed(fps: fps, divisor: 1, linkHz: linkHz, seconds: 3.0)
                XCTAssertEqual(Double(result.moved), result.expected, accuracy: 3.0, "\(fps) fps on a \(linkHz) Hz link")
            }
        }
    }

    func testHalvedStickersKeepTheirSpeedToo() {
        for linkHz in [30.0, 48.0, 60.0] {
            for fps in [25, 30, 60] {
                let result = self.contentSpeed(fps: fps, divisor: 2, linkHz: linkHz, seconds: 3.0)
                XCTAssertEqual(Double(result.moved), result.expected, accuracy: 4.0, "\(fps) fps halved on a \(linkHz) Hz link")
            }
        }
    }

    func testAOneShotUnderPowerSavingSkipsNothing() {
        let fixture = self.makeFixture(divisor: 2)
        let playback = self.add(fixture, id: 1, framesPerSecond: 30, repeats: false)
        self.spin(0.05)
        _ = self.fireRefreshes(fixture, count: 30, interval: 1.0 / 60.0)
        XCTAssertEqual(fixture.log.snapshot.frames[1], 1)
        XCTAssertNil(fixture.log.snapshot.skipped[1], "the frame a still or a first-frame playback was asked for is the frame it shows")
        playback.invalidate()
    }

    // MARK: the clock choice

    func testChangingTheClockWhileStickersPlayTakesEffectAtTheNextTick() {
        let fixture = self.makeFixture()
        let playback = self.add(fixture, id: 1, framesPerSecond: 30)
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.live, 30)
        XCTAssertEqual(fixture.clock.swap(.timer), .displayLink)
        // The next display-link tick notices and hands over to the timer: the link goes, frames keep coming.
        fixture.links.fire(target: DispatchTime.now().uptimeNanoseconds + 50_000_000)
        fixture.queue.sync {}
        self.spin(0.05)
        XCTAssertNil(fixture.links.snapshot.live, "the link is released")
        let before = fixture.log.snapshot.frames[1] ?? 0
        self.spin(0.5)
        fixture.queue.sync {}
        let after = fixture.log.snapshot.frames[1] ?? 0
        XCTAssertGreaterThan(after - before, 8, "the timer clock takes over and the sticker keeps playing")
        // And back.
        XCTAssertEqual(fixture.clock.swap(.displayLink), .timer)
        self.spin(0.2)
        fixture.queue.sync {}
        self.spin(0.1)
        XCTAssertEqual(fixture.links.snapshot.live, 30, "the display link is asked for again")
        playback.invalidate()
        fixture.queue.sync {}
        self.spin(0.05)
    }

    func testHalvedThirtyFpsStickersAskForTheThirtyHertzLinkAndKeepTheirSpeed() {
        let fixture = self.makeFixture(divisor: 2)
        let playback = self.add(fixture, id: 1, framesPerSecond: 30)
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.requests, [30], "effective 15 fps: still the 30 Hz link, the lowest there is")
        // 30 Hz refreshes for two seconds: 15 shown frames a second, 30 content frames a second.
        _ = self.fireRefreshes(fixture, count: 60, interval: 1.0 / 30.0)
        playback.invalidate()
        fixture.queue.sync {}
        let snapshot = fixture.log.snapshot
        XCTAssertEqual(Double(snapshot.frames[1] ?? 0), 30.0, accuracy: 3.0)
        XCTAssertEqual(Double((snapshot.skipped[1] ?? 0) + (snapshot.frames[1] ?? 0)), 60.0, accuracy: 6.0)
    }

    func testAMustDecodeStickerWhoseCacheBecomesCompleteCatchesUpFromThen() {
        let fixture = self.makeFixture()
        let isFree = Atomic<Bool>(value: false)
        let log = fixture.log
        var playback: AnimatedStickerFrameDriver.Playback?
        fixture.queue.sync {
            playback = fixture.driver.add(framesPerSecond: 30, repeats: true, canCatchUp: false, canCatchUpNow: { isFree.with { $0 } }, takeFrame: {
                log.frame(1)
                return { _ in
                }
            }, prepareNextFrame: {
            }, skipFrames: { count in
                log.skip(1, count)
            })
        }
        self.spin(0.05)
        // A refresh 300 ms late, twice: must-decode first, then free to skip.
        fixture.links.fire(target: DispatchTime.now().uptimeNanoseconds + 300_000_000)
        fixture.queue.sync {}
        let bounded = fixture.log.snapshot.skipped[1] ?? 0
        XCTAssertLessThanOrEqual(bounded, 1, "one extra frame at most")
        let _ = isFree.swap(true)
        fixture.links.fire(target: DispatchTime.now().uptimeNanoseconds + 700_000_000)
        fixture.queue.sync {}
        let free = (fixture.log.snapshot.skipped[1] ?? 0) - bounded
        XCTAssertGreaterThan(free, 5, "every frame that came due, passed")
        playback?.invalidate()
        fixture.queue.sync {}
        self.spin(0.05)
    }

    func testThePowerSavingSliderOffKeepsTheFullRateAndTheChangeIsPickedUp() {
        defer {
            AnimationFrameHalvingPolicy.update(activationThreshold: 15)
        }
        AnimationFrameHalvingPolicy.update(activationThreshold: 15)
        let fixture = self.makeFixture(divisor: 2)
        let playback = self.add(fixture, id: 1, framesPerSecond: 60)
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.live, 30, "halved while the system asks and the slider is not Off")
        XCTAssertEqual(fixture.divisor.swap(1), 2)
        fixture.center.post(name: AnimationFrameHalvingPolicy.didChangeNotification, object: nil)
        fixture.queue.sync {}
        self.spin(0.05)
        XCTAssertEqual(fixture.links.snapshot.live, 60, "the notification of the slider makes the driver read the divisor again")
        playback.invalidate()
        fixture.queue.sync {}
        self.spin(0.05)
        // The policy the clock reads: Off keeps 1 whatever the signals.
        AnimationFrameHalvingPolicy.update(activationThreshold: 0)
        XCTAssertEqual(AnimatedStickerClockPolicy.currentRateDivisor, 1)
    }
}

final class AnimatedStickerClockPolicyTests: XCTestCase {
    func testDivisorHalvesInLowPowerModeAndUnderThermalPressure() {
        XCTAssertEqual(AnimatedStickerClockPolicy.rateDivisor(isLowPowerMode: false, thermalState: .nominal, processorCount: 6), 1)
        XCTAssertEqual(AnimatedStickerClockPolicy.rateDivisor(isLowPowerMode: false, thermalState: .fair, processorCount: 6), 1)
        XCTAssertEqual(AnimatedStickerClockPolicy.rateDivisor(isLowPowerMode: true, thermalState: .nominal, processorCount: 6), 2)
        XCTAssertEqual(AnimatedStickerClockPolicy.rateDivisor(isLowPowerMode: false, thermalState: .serious, processorCount: 6), 2)
        XCTAssertEqual(AnimatedStickerClockPolicy.rateDivisor(isLowPowerMode: false, thermalState: .critical, processorCount: 6), 2)
        XCTAssertEqual(AnimatedStickerClockPolicy.rateDivisor(isLowPowerMode: false, thermalState: .nominal, processorCount: 2), 2)
    }

    func testEffectiveRatesRoundUpAndStayAboveZero() {
        XCTAssertEqual(AnimatedStickerClockPolicy.effectiveRate(contentFramesPerSecond: 60, divisor: 2), 30)
        XCTAssertEqual(AnimatedStickerClockPolicy.effectiveRate(contentFramesPerSecond: 30, divisor: 2), 15)
        XCTAssertEqual(AnimatedStickerClockPolicy.effectiveRate(contentFramesPerSecond: 25, divisor: 2), 13)
        XCTAssertEqual(AnimatedStickerClockPolicy.effectiveRate(contentFramesPerSecond: 1, divisor: 2), 1)
        XCTAssertEqual(AnimatedStickerClockPolicy.effectiveRate(contentFramesPerSecond: 30, divisor: 1), 30)
    }

    func testLinkRateFollowsTheHighestContentRate() {
        XCTAssertEqual(AnimatedStickerClockPolicy.linkFramesPerSecond(highestRate: 1), 30, "never below 30: the link does not run slower, and a lower request only made uneven intervals")
        XCTAssertEqual(AnimatedStickerClockPolicy.linkFramesPerSecond(highestRate: 12), 30)
        XCTAssertEqual(AnimatedStickerClockPolicy.linkFramesPerSecond(highestRate: 15), 30)
        XCTAssertEqual(AnimatedStickerClockPolicy.linkFramesPerSecond(highestRate: 16), 30)
        XCTAssertEqual(AnimatedStickerClockPolicy.linkFramesPerSecond(highestRate: 30), 30)
        XCTAssertEqual(AnimatedStickerClockPolicy.linkFramesPerSecond(highestRate: 31), 60)
        XCTAssertEqual(AnimatedStickerClockPolicy.linkFramesPerSecond(highestRate: 60), 60)
    }

    func testARefreshWithNothingDueDoesNotWakeTheDecodeQueue() {
        let now: UInt64 = 10_000_000_000
        XCTAssertFalse(AnimatedStickerFrameDriver.isAnythingDue(nextDue: nil, target: now), "nothing plays")
        XCTAssertFalse(AnimatedStickerFrameDriver.isAnythingDue(nextDue: now + 20_000_000, target: now))
        XCTAssertTrue(AnimatedStickerFrameDriver.isAnythingDue(nextDue: now + 500_000, target: now), "within the schedule's tolerance")
        XCTAssertTrue(AnimatedStickerFrameDriver.isAnythingDue(nextDue: now, target: now))
        XCTAssertTrue(AnimatedStickerFrameDriver.isAnythingDue(nextDue: now - 5_000_000, target: now), "late")
    }

    func testTheDefaultsAreTheDisplayLinkAndHardwareOn() {
        XCTAssertEqual(AnimatedStickerClock.processWide, .displayLink)
        XCTAssertTrue(VideoStickerHardwareVP9.isEnabled)
    }

    func testTheScheduleHalvesAndRestoresRates() {
        var schedule = AnimatedStickerFrameSchedule()
        let now: UInt64 = 10_000_000_000
        schedule.add(id: 1, framesPerSecond: 60, repeats: true, now: now)
        schedule.add(id: 2, framesPerSecond: 30, repeats: true, now: now)
        XCTAssertEqual(schedule.highestRate, 60)
        schedule.setRateDivisor(2, now: now)
        XCTAssertEqual(schedule.highestRate, 30)
        schedule.add(id: 3, framesPerSecond: 24, repeats: true, now: now)
        XCTAssertEqual(schedule.highestRate, 30, "a sticker added while saving power starts halved")
        schedule.setRateDivisor(1, now: now)
        XCTAssertEqual(schedule.highestRate, 60)
        schedule.remove(id: 1)
        XCTAssertEqual(schedule.highestRate, 30)
        schedule.remove(id: 2)
        schedule.remove(id: 3)
        XCTAssertNil(schedule.highestRate)
    }
}
