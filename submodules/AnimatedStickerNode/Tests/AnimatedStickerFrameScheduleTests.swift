import Foundation
import XCTest
@testable import AnimatedStickerNode

/// The frame times of the playing stickers, which one shared timer follows (owner decision 2026-12-02). Each sticker
/// used to run its own repeating timer at 1/fps from its start: N stickers woke the decode queue N times per frame
/// period. A sticker's frames still come at its own rate with no drift, a late wake skips to the next frame time as
/// the repeating timer did, and stickers of a rate (and the 30/60 fps ones together) share their wake-ups.
final class AnimatedStickerFrameScheduleTests: XCTestCase {
    private let second: UInt64 = 1_000_000_000

    /// Runs the schedule the way the driver does: wakes at each next deadline (late by `lateness` ns), fires what is due.
    private func run(_ schedule: inout AnimatedStickerFrameSchedule, until end: UInt64, lateness: UInt64 = 0) -> (wakes: [UInt64], fires: [Int: [UInt64]]) {
        var wakes: [UInt64] = []
        var fires: [Int: [UInt64]] = [:]
        while let deadline = schedule.nextDeadline(), deadline <= end {
            let now = deadline + lateness
            wakes.append(now)
            for id in schedule.takeDue(now: now) {
                fires[id, default: []].append(now)
            }
        }
        return (wakes, fires)
    }

    func testFramesComeAtTheStickersRateWithoutDrift() {
        for fps in [24, 25, 30, 50, 60] {
            var schedule = AnimatedStickerFrameSchedule()
            let start: UInt64 = 1_000 * self.second + 123_456_789
            schedule.add(id: 1, framesPerSecond: fps, repeats: true, now: start)
            let (_, fires) = self.run(&schedule, until: start + 600 * self.second)
            let times = fires[1] ?? []
            // Ten minutes at the rate: no frame gained or lost (the first one comes about one interval after the start).
            XCTAssertEqual(Double(times.count), 600.0 * Double(fps), accuracy: 1.0, "\(fps) fps")
            for i in 1 ..< times.count {
                let interval = Double(times[i] - times[i - 1]) / Double(self.second)
                XCTAssertEqual(interval, 1.0 / Double(fps), accuracy: 1e-6, "\(fps) fps, frame \(i)")
            }
            let first = Double((times.first ?? 0) - start) / Double(self.second)
            XCTAssertEqual(first, 1.0 / Double(fps), accuracy: 0.5 / Double(fps) + 1e-9, "the first frame one interval after the start, within half of one")
        }
    }

    func testStickersOfOneRateShareTheirWakeUps() {
        var schedule = AnimatedStickerFrameSchedule()
        let start: UInt64 = 50 * self.second
        // Ten stickers started at different moments within a second.
        for i in 0 ..< 10 {
            schedule.add(id: i, framesPerSecond: 30, repeats: true, now: start + UInt64(clamping: i) * 87_654_321)
        }
        let (wakes, fires) = self.run(&schedule, until: start + 11 * self.second)
        XCTAssertEqual(Double(wakes.count), 11.0 * 30.0, accuracy: 2.0, "one wake per frame time for all of them, not ten")
        for i in 0 ..< 10 {
            XCTAssertGreaterThan(fires[i]?.count ?? 0, 300)
        }
    }

    func testThirtyAndSixtyFramesPerSecondShareTheSixtyHertzTicks() {
        var schedule = AnimatedStickerFrameSchedule()
        let start: UInt64 = 77 * self.second + 3_000_001
        schedule.add(id: 1, framesPerSecond: 60, repeats: true, now: start)
        schedule.add(id: 2, framesPerSecond: 30, repeats: true, now: start + 5_000_000)
        schedule.add(id: 3, framesPerSecond: 30, repeats: true, now: start + 21_000_000)
        let (wakes, fires) = self.run(&schedule, until: start + 10 * self.second)
        XCTAssertEqual(Double(wakes.count), 600.0, accuracy: 2.0, "the 30 fps frames fall on 60 Hz ticks")
        XCTAssertEqual(Double(fires[2]?.count ?? 0), 300.0, accuracy: 2.0)
        XCTAssertEqual(Double(fires[3]?.count ?? 0), 300.0, accuracy: 2.0)
    }

    func testALateWakeFiresOnceAndKeepsThePhase() {
        var schedule = AnimatedStickerFrameSchedule()
        let start: UInt64 = 10 * self.second
        schedule.add(id: 1, framesPerSecond: 30, repeats: true, now: start)
        guard let first = schedule.nextDeadline() else {
            return XCTFail("a deadline")
        }
        // The queue was busy for three and a half frames: one frame, as a repeating GCD timer coalesces missed fires.
        let late = first + 3 * self.second / 30 + self.second / 60
        XCTAssertEqual(schedule.takeDue(now: late), [1])
        XCTAssertEqual(schedule.takeDue(now: late), [], "nothing more is due at once")
        guard let next = schedule.nextDeadline() else {
            return XCTFail("a deadline")
        }
        XCTAssertGreaterThan(next, late)
        // On the sticker's own grid: a whole number of intervals after the first frame time.
        let intervals = Double(next - first) * 30.0 / Double(self.second)
        XCTAssertEqual(intervals, intervals.rounded(), accuracy: 1e-6)
        XCTAssertEqual(intervals, 4.0, accuracy: 1e-6)
    }

    func testAOneShotFiresOnceAndLeaves() {
        var schedule = AnimatedStickerFrameSchedule()
        schedule.add(id: 7, framesPerSecond: 60, repeats: false, now: 3 * self.second)
        let (_, fires) = self.run(&schedule, until: 10 * self.second)
        XCTAssertEqual(fires[7]?.count, 1)
        XCTAssertTrue(schedule.isEmpty)
        XCTAssertNil(schedule.nextDeadline(), "nothing left: the timer stops")
    }

    func testARemovedStickerNeverFiresAndAnEmptyScheduleHasNoDeadline() {
        var schedule = AnimatedStickerFrameSchedule()
        schedule.add(id: 1, framesPerSecond: 30, repeats: true, now: self.second)
        schedule.add(id: 2, framesPerSecond: 30, repeats: true, now: self.second)
        schedule.remove(id: 1)
        let (_, fires) = self.run(&schedule, until: 2 * self.second)
        XCTAssertNil(fires[1])
        XCTAssertNotNil(fires[2])
        schedule.remove(id: 2)
        XCTAssertNil(schedule.nextDeadline())
    }

    func testAZeroRateNeverFires() {
        var schedule = AnimatedStickerFrameSchedule()
        schedule.add(id: 1, framesPerSecond: 0, repeats: true, now: self.second)
        XCTAssertNil(schedule.nextDeadline(), "as the old timer with a 1/0 s timeout")
    }

    func testRestartAfterTheBackgroundWaitsOneIntervalFromNow() {
        var schedule = AnimatedStickerFrameSchedule()
        schedule.add(id: 1, framesPerSecond: 30, repeats: true, now: self.second)
        let resume: UInt64 = 500 * self.second + 7_000_000
        schedule.restart(now: resume)
        guard let next = schedule.nextDeadline() else {
            return XCTFail("a deadline")
        }
        let wait = Double(next - resume) / Double(self.second)
        XCTAssertEqual(wait, 1.0 / 30.0, accuracy: 0.5 / 30.0 + 1e-9, "no burst of the frames missed in the background")
    }

    func testFarUptimesDoNotOverflow() {
        var schedule = AnimatedStickerFrameSchedule()
        let now: UInt64 = 20 * 365 * 24 * 3600 * self.second
        schedule.add(id: 1, framesPerSecond: 60, repeats: true, now: now)
        let (_, fires) = self.run(&schedule, until: now + self.second)
        XCTAssertEqual(Double(fires[1]?.count ?? 0), 60.0, accuracy: 1.0)
    }

    func testFramesStayInOrderAcrossStickersAddedTogether() {
        var schedule = AnimatedStickerFrameSchedule()
        for id in [5, 3, 9] {
            schedule.add(id: id, framesPerSecond: 60, repeats: true, now: self.second)
        }
        guard let deadline = schedule.nextDeadline() else {
            return XCTFail("a deadline")
        }
        XCTAssertEqual(schedule.takeDue(now: deadline), [3, 5, 9])
    }
}
