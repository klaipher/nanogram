import XCTest
import UIKit
@testable import Display

/// Debug Settings "Frame hitches: log with main-thread stacks": a frame is a hitch when the display link fires
/// later than the frame the system planned (its own `targetTimestamp - timestamp`), so a ProMotion rate change
/// is not counted, and only the longest stalls get a stack.
final class FrameHitchMonitorTests: XCTestCase {
    private func run(_ stats: inout FrameHitchStats, from t: inout Double, frames: Int, hz: Double) {
        for _ in 0 ..< frames {
            t += 1.0 / hz
            stats.record(timestamp: t, expectedDuration: 1.0 / hz)
        }
    }

    func testPassiveTimingDoesNotBridgeIdleOrCountRateChanges() {
        var window = AnimationTickWindow()
        window.record(timestamp: 2, expected: 1.0 / 60, work: 0, callbacks: 1)
        window.record(timestamp: 2 + 1.0 / 60, expected: 1.0 / 120, work: 0.006, callbacks: 3)
        window.record(timestamp: 2.05, expected: 1.0 / 120, work: 0.001, callbacks: 1)
        window.pause()
        window.record(timestamp: 2.3, expected: 1.0 / 60, work: 0, callbacks: 2)
        XCTAssertEqual(window.frameCount, 2)
        XCTAssertEqual(window.hitchSeconds, 0.025, accuracy: 0.00001)
        XCTAssertEqual(window.slowBatches, 1)
        XCTAssertEqual(window.peakCallbacks, 3)
        XCTAssertNil(window.takeReport(at: 2.3))
    }

    func testPassiveReportsAreThrottledAndBounded() {
        var window = AnimationTickWindow()
        for i in 0 ... 360 {
            window.record(timestamp: Double(i) / 60, expected: 1.0 / 60, work: 0, callbacks: 2)
        }
        let report = window.takeReport(at: 6)
        XCTAssertEqual(report?.millisecondsPerSecond, 0)
        XCTAssertEqual(window.frameCount, 0)
        for i in 361 ... 730 {
            window.record(timestamp: Double(i) / 60, expected: 1.0 / 60, work: 0, callbacks: 1)
        }
        XCTAssertNil(window.takeReport(at: 13))
        XCTAssertNotNil(window.takeReport(at: 66))
    }

    func test_steadyFramesHaveNoHitches() {
        var stats = FrameHitchStats(startTime: 0.0)
        var t = 0.0
        stats.record(timestamp: t, expectedDuration: 1.0 / 120.0)
        self.run(&stats, from: &t, frames: 120, hz: 120.0)
        XCTAssertEqual(stats.frames, 120)
        XCTAssertEqual(stats.hitches, 0)
        XCTAssertEqual(stats.hitchTime, 0.0, accuracy: 0.0001)
    }

    func test_aPlannedRateChangeIsNotAHitch() {
        var stats = FrameHitchStats(startTime: 0.0)
        var t = 0.0
        stats.record(timestamp: t, expectedDuration: 1.0 / 120.0)
        self.run(&stats, from: &t, frames: 30, hz: 120.0)
        self.run(&stats, from: &t, frames: 30, hz: 60.0)
        self.run(&stats, from: &t, frames: 10, hz: 20.0)
        XCTAssertEqual(stats.hitches, 0)
    }

    func test_aStallIsAHitchWithItsExtraTime() {
        var stats = FrameHitchStats(startTime: 0.0)
        var t = 0.0
        stats.record(timestamp: t, expectedDuration: 1.0 / 120.0)
        self.run(&stats, from: &t, frames: 10, hz: 120.0)
        let stallStart = t
        t += 0.050
        let stall = stats.record(timestamp: t, expectedDuration: 1.0 / 120.0)
        self.run(&stats, from: &t, frames: 10, hz: 120.0)
        XCTAssertEqual(stats.hitches, 1)
        XCTAssertEqual(stats.hitchTime, 0.050 - 1.0 / 120.0, accuracy: 0.0001)
        XCTAssertEqual(stats.longestInterval, 0.050, accuracy: 0.0001)
        XCTAssertEqual(stall?.start ?? 0.0, stallStart, accuracy: 0.0001)
        XCTAssertEqual(stall?.end ?? 0.0, t - 10.0 / 120.0, accuracy: 0.0001)
    }

    func test_aOneFrameSlipIsAHitchButGetsNoStack() {
        var stats = FrameHitchStats(startTime: 0.0)
        var t = 0.0
        stats.record(timestamp: t, expectedDuration: 1.0 / 120.0)
        t += 2.0 / 120.0
        let stall = stats.record(timestamp: t, expectedDuration: 1.0 / 120.0)
        XCTAssertEqual(stats.hitches, 1)
        XCTAssertNil(stall, "a single dropped frame at 120 Hz is below the stack threshold")
    }

    func test_onlyTheLongestStallsAreKept() {
        var stats = FrameHitchStats(startTime: 0.0)
        var t = 0.0
        stats.record(timestamp: t, expectedDuration: 1.0 / 120.0)
        for gap in [0.030, 0.090, 0.040, 0.120, 0.060, 0.026] {
            t += gap
            if let stall = stats.record(timestamp: t, expectedDuration: 1.0 / 120.0) {
                stats.keep(stall, limit: 3)
            }
            t += 1.0 / 120.0
            stats.record(timestamp: t, expectedDuration: 1.0 / 120.0)
        }
        XCTAssertEqual(stats.keptStalls.map { Int(($0.end - $0.start) * 1000.0 + 0.5) }, [120, 90, 60])
    }

    func test_aPausedLinkIsNotAHitch() {
        var stats = FrameHitchStats(startTime: 0.0)
        stats.record(timestamp: 0.0, expectedDuration: 1.0 / 120.0)
        stats.record(timestamp: 5.0, expectedDuration: 1.0 / 120.0)
        stats.record(timestamp: 5.0 + 1.0 / 120.0, expectedDuration: 1.0 / 120.0)
        XCTAssertEqual(stats.frames, 1)
        XCTAssertEqual(stats.hitches, 0)
    }

    /// A stall inside one call (the tap that raises the keyboard) is timed directly and logged with the sampler's stack.
    func test_measureLogsASlowCallWithItsStack() {
        var lines: [String] = []
        var samplerStates: [Bool] = []
        FrameHitchMonitor.log = { lines.append($0) }
        FrameHitchMonitor.sampler = { samplerStates.append($0) }
        FrameHitchMonitor.capture = { _, _ in return "capture" as NSString }
        FrameHitchMonitor.report = { _ in return "tree" }
        defer {
            FrameHitchMonitor.isEnabled = false
            FrameHitchMonitor.log = nil
            FrameHitchMonitor.sampler = nil
            FrameHitchMonitor.capture = nil
            FrameHitchMonitor.report = nil
        }
        FrameHitchMonitor.isEnabled = true
        XCTAssertEqual(samplerStates, [true], "the sampler runs while the switch is on")
        let fast = FrameHitchMonitor.shared.measure("keyboardFocusTap") { 1 }
        XCTAssertEqual(fast, 1)
        XCTAssertTrue(lines.isEmpty, "a fast call logs nothing")
        var reportThreads: [Bool] = []
        let reported = self.expectation(description: "stack report")
        FrameHitchMonitor.report = { _ in
            reportThreads.append(Thread.isMainThread)
            reported.fulfill()
            return "tree"
        }
        FrameHitchMonitor.shared.measure("keyboardFocusTap") {
            Thread.sleep(forTimeInterval: 0.04)
        }
        XCTAssertEqual(lines.count, 1, "only the summary is written on the main thread: \(lines)")
        self.wait(for: [reported], timeout: 2.0)
        let deadline = Date().addingTimeInterval(2.0)
        while lines.count < 2 && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        // Building a stack report walks a 128-frame tree with dladdr: on the main thread it was itself a 10-30 ms stall
        // that the next window (a keyboard show after a hide) recorded (202611081037 logs: 111 samples).
        XCTAssertEqual(reportThreads, [false], "the stack report is built off the main thread")
        XCTAssertEqual(lines.count, 2, "\(lines)")
        XCTAssertTrue(lines.first?.hasPrefix("Frame hitches: window=keyboardFocusTap syncMs=") == true, lines.first ?? "")
        XCTAssertTrue(lines.last?.hasSuffix("\ntree") == true, lines.last ?? "")
        FrameHitchMonitor.isEnabled = false
        XCTAssertEqual(samplerStates, [true, false])
    }

    /// A switch left on keeps a top-rate display link and a main-thread sampler running for days; it expires.
    func test_theSwitchTurnsItselfOffAfterTheTimeLimit() {
        var reasons: [FrameHitchMonitor.AutoDisableReason] = []
        var samplerStates: [Bool] = []
        let previousSeconds = FrameHitchMonitor.autoDisableSeconds
        FrameHitchMonitor.autoDisableSeconds = 0.05
        FrameHitchMonitor.log = { _ in }
        FrameHitchMonitor.sampler = { samplerStates.append($0) }
        FrameHitchMonitor.autoDisabled = { reasons.append($0) }
        defer {
            FrameHitchMonitor.isEnabled = false
            FrameHitchMonitor.autoDisableSeconds = previousSeconds
            FrameHitchMonitor.log = nil
            FrameHitchMonitor.sampler = nil
            FrameHitchMonitor.autoDisabled = nil
        }
        XCTAssertEqual(previousSeconds, 30.0 * 60.0)
        FrameHitchMonitor.isEnabled = true
        let deadline = Date().addingTimeInterval(3.0)
        while FrameHitchMonitor.isEnabled && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertFalse(FrameHitchMonitor.isEnabled)
        XCTAssertEqual(reasons, [.timeout])
        XCTAssertEqual(samplerStates, [true, false])
    }

    func test_theSwitchTurnsItselfOffInTheBackground() {
        var reasons: [FrameHitchMonitor.AutoDisableReason] = []
        var samplerStates: [Bool] = []
        FrameHitchMonitor.log = { _ in }
        FrameHitchMonitor.sampler = { samplerStates.append($0) }
        FrameHitchMonitor.autoDisabled = { reasons.append($0) }
        defer {
            FrameHitchMonitor.isEnabled = false
            FrameHitchMonitor.log = nil
            FrameHitchMonitor.sampler = nil
            FrameHitchMonitor.autoDisabled = nil
        }
        FrameHitchMonitor.isEnabled = true
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        let deadline = Date().addingTimeInterval(3.0)
        while FrameHitchMonitor.isEnabled && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertFalse(FrameHitchMonitor.isEnabled)
        XCTAssertEqual(reasons, [.background])
        XCTAssertEqual(samplerStates, [true, false])
    }

    func test_turningTheSwitchOffByHandDoesNotReportAnAutoDisable() {
        var reasons: [FrameHitchMonitor.AutoDisableReason] = []
        FrameHitchMonitor.log = { _ in }
        FrameHitchMonitor.autoDisabled = { reasons.append($0) }
        defer {
            FrameHitchMonitor.isEnabled = false
            FrameHitchMonitor.log = nil
            FrameHitchMonitor.autoDisabled = nil
        }
        FrameHitchMonitor.isEnabled = true
        FrameHitchMonitor.isEnabled = false
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(reasons, [])
    }

    /// A window whose `end` never comes (a list released mid-gesture) would keep the top-rate display link ticking.
    func test_aWindowThatNeverEndsExpires() {
        XCTAssertFalse(FrameHitchStats.isExpired(startTime: 100.0, now: 159.9))
        XCTAssertTrue(FrameHitchStats.isExpired(startTime: 100.0, now: 160.0))
    }

    /// The memory log reads these from a utility queue: open windows, kept captures and their bytes.
    func test_diagnosticsFollowOpenWindows() {
        FrameHitchMonitor.log = { _ in }
        defer {
            FrameHitchMonitor.isEnabled = false
            FrameHitchMonitor.log = nil
        }
        FrameHitchMonitor.isEnabled = true
        FrameHitchMonitor.shared.begin("chatScroll")
        XCTAssertEqual(FrameHitchMonitor.diagnostics.openSessions, 1)
        // The display link itself is not asserted: in the test host (no screen) `CADisplayLink(target:selector:)` gives
        // a nil link, while the app's logs show it running.
        FrameHitchMonitor.shared.end("chatScroll")
        XCTAssertEqual(FrameHitchMonitor.diagnostics.openSessions, 0)
        XCTAssertEqual(FrameHitchMonitor.diagnostics.storedCaptures, 0)
    }

    func test_summaryLine() {
        var stats = FrameHitchStats(startTime: 10.0)
        var t = 10.0
        stats.record(timestamp: t, expectedDuration: 1.0 / 120.0)
        self.run(&stats, from: &t, frames: 119, hz: 120.0)
        t += 0.050
        stats.record(timestamp: t, expectedDuration: 1.0 / 120.0)
        let line = stats.summary(window: "chatScroll", context: "rowReuse=on")
        XCTAssertTrue(line.hasPrefix("Frame hitches: window=chatScroll frames=120 "), line)
        XCTAssertTrue(line.contains(" hitches=1 "), line)
        XCTAssertTrue(line.contains(" hitchMs=41.7 "), line)
        XCTAssertTrue(line.contains(" longestMs=50.0"), line)
        XCTAssertTrue(line.hasSuffix(" ab=rowReuse=on"), line)
    }

    /// A window opened in the middle of a stall (a push starts after the new screen was built in the same turn) counts
    /// that stall: its first interval runs from the last frame before the window.
    func test_aWindowSeededWithTheLastFrameCountsTheStallItOpensIn() {
        var stats = FrameHitchStats(startTime: 10.05, lastFrame: 10.0)
        let stall = stats.record(timestamp: 10.06, expectedDuration: 1.0 / 120.0)
        XCTAssertEqual(stats.frames, 1)
        XCTAssertEqual(stats.hitches, 1)
        XCTAssertNotNil(stall)
    }

    func test_anOldLastFrameIsNotUsedAsTheSeed() {
        var stats = FrameHitchStats(startTime: 12.0, lastFrame: 10.0)
        stats.record(timestamp: 12.01, expectedDuration: 1.0 / 120.0)
        XCTAssertEqual(stats.frames, 0, "a frame from before a pause is not this window's")
    }

    /// On a fast phone a scroll rarely misses a frame whatever the variant, so each line also says how much CPU the
    /// window cost: the main thread's and the whole app's, in ms and in ms per second of the window.
    func test_summaryLineCarriesTheCPUCostOfTheWindow() {
        var stats = FrameHitchStats(startTime: 10.0)
        var t = 10.0
        stats.record(timestamp: t, expectedDuration: 1.0 / 120.0)
        self.run(&stats, from: &t, frames: 240, hz: 120.0)
        let cpu = FrameHitchCPU(seconds: 2.0, mainThread: 0.5, app: 0.9)
        let line = stats.summary(window: "list:ChatListNode", context: "set=ours", cpu: cpu)
        XCTAssertTrue(line.contains(" mainCpuMs=500.0 mainCpuMsPerS=250.0 appCpuMsPerS=450.0 "), line)
        XCTAssertTrue(line.hasSuffix(" ab=set=ours"), line)
    }

    func test_theCPUClockOfTheCallingThreadAdvancesWithWork() {
        guard let before = FrameHitchCPU.Reading.current() else {
            return XCTFail("thread_info and getrusage are available")
        }
        var x: UInt64 = 1
        let end = Date().addingTimeInterval(0.05)
        while Date() < end {
            x = x &* 6364136223846793005 &+ 1442695040888963407
        }
        XCTAssertNotEqual(x, 0)
        guard let after = FrameHitchCPU.Reading.current() else {
            return XCTFail()
        }
        let cpu = FrameHitchCPU(from: before, to: after, seconds: 0.05)
        XCTAssertGreaterThan(cpu.mainThread, 0.02, "50 ms of busy work on this thread")
        XCTAssertGreaterThanOrEqual(cpu.app, cpu.mainThread - 0.001, "the process clock includes this thread (to the kernel's granularity)")
    }

    func testAWindowKeepsOnlyItsLongestStack() {
        XCTAssertEqual(FrameHitchMonitor.keptStallLimit, 1)
        var stats = FrameHitchStats(startTime: 0.0)
        XCTAssertTrue(stats.keep(FrameHitchStats.Stall(start: 1.0, end: 1.06), limit: FrameHitchMonitor.keptStallLimit))
        XCTAssertTrue(stats.keep(FrameHitchStats.Stall(start: 2.0, end: 2.12), limit: FrameHitchMonitor.keptStallLimit))
        XCTAssertFalse(stats.keep(FrameHitchStats.Stall(start: 3.0, end: 3.03), limit: FrameHitchMonitor.keptStallLimit))
        XCTAssertEqual(stats.keptStalls.count, 1)
        XCTAssertEqual(stats.keptStalls.first?.start, 2.0)
    }
}
