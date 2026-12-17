import Foundation
import XCTest
@testable import AnimatedStickerNode

/// The frame times of the playing stickers, which one shared timer follows (owner decision 2026-12-02). Each sticker
/// used to run its own repeating timer at 1/fps from its start: N stickers woke the decode queue N times per frame
/// period. A sticker's frames still come at its own rate with no drift, a late wake skips to the next frame time as
/// the repeating timer did, and stickers of a rate (and the 30/60 fps ones together) share their wake-ups.
private extension AnimatedStickerFrameSchedule {
    /// The ids of the stickers due at `now` (the tests of the timer clock only need who fires).
    mutating func takeDue(now: UInt64) -> [Int] {
        return self.takeDueFrames(now: now).map(\.id)
    }
}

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

    // MARK: exact content speed (display-link clock)

    /// Ticks of a link at `linkHz` for `seconds`, with a 100 ms hitch (no tick) after one second; returns the content frames
    /// the sticker moved on, the frames it showed and the time of the last tick since the start.
    private func runLink(fps: Int, divisor: Int, linkHz: Double, seconds: Double, hitch: Bool, repeats: Bool = true, canCatchUp: Bool = true, hitchLength: Double = 0.1) -> (advanced: Int, shown: Int, elapsed: Double) {
        var schedule = AnimatedStickerFrameSchedule()
        schedule.catchesUp = true
        let start: UInt64 = 1_000 * self.second + 123_456_789
        schedule.setRateDivisor(divisor, now: start)
        schedule.add(id: 1, framesPerSecond: fps, repeats: repeats, canCatchUp: canCatchUp, now: start)
        var advanced = 0, shown = 0
        var t = 0.0
        var hitched = false
        var last = 0.0
        while t <= seconds {
            let now = start + UInt64(t * 1e9)
            for due in schedule.takeDueFrames(now: now) {
                advanced += due.advance
                shown += 1
            }
            last = t
            t += 1.0 / linkHz
            if hitch && !hitched && t >= 1.0 {
                hitched = true
                t += hitchLength
            }
        }
        return (advanced, shown, last)
    }

    /// The refreshes a halved sticker is shown at, on a 60 Hz link: evenly spaced (within one refresh of the exact interval),
    /// each moving the content on by the divisor, whether the source can skip or must decode what it passes.
    func testHalvedStickersWhoseRateDoesNotDivideTheLinkAreShownAtEvenIntervals() {
        for fps in [20, 24, 25, 30, 60] {
            for canCatchUp in [true, false] {
                var schedule = AnimatedStickerFrameSchedule()
                schedule.catchesUp = true
                let start: UInt64 = 1_000 * self.second + 7
                schedule.setRateDivisor(2, now: start)
                schedule.add(id: 1, framesPerSecond: fps, repeats: true, canCatchUp: canCatchUp, now: start)
                var shownAt: [Int] = []
                for tick in 0 ..< 600 {
                    let now = start + UInt64(Double(tick) * 1e9 / 60.0)
                    for due in schedule.takeDueFrames(now: now) {
                        XCTAssertEqual(due.advance, 2, "\(fps) fps halved, canCatchUp \(canCatchUp), tick \(tick): the divisor, no extra frame")
                        shownAt.append(tick)
                    }
                }
                let intervals = zip(shownAt.dropFirst(), shownAt).map { $0 - $1 }
                let exact = 60.0 * 2.0 / Double(fps)
                XCTAssertGreaterThan(intervals.count, 50)
                for interval in intervals {
                    XCTAssertEqual(Double(interval), exact, accuracy: 1.0, "\(fps) fps halved, canCatchUp \(canCatchUp)")
                }
            }
        }
    }

    func testContentSpeedIsExactAtFullAndHalvedRateOnAnyLink() {
        for fps in [1, 12, 20, 24, 25, 30, 60] {
            for divisor in [1, 2] {
                for linkHz in [24.0, 30.0, 40.0, 48.0, 60.0, 80.0, 120.0] {
                    for hitch in [false, true] {
                        let result = self.runLink(fps: fps, divisor: divisor, linkHz: linkHz, seconds: 10.0, hitch: hitch)
                        // What the content should have moved on by the last tick: the rate times the time, within the
                        // grid's rounding at the start and the frames not yet due (up to one divisor's worth).
                        let expected = Double(fps) * result.elapsed
                        XCTAssertEqual(Double(result.advanced), expected, accuracy: Double(divisor) + 1.5, "\(fps) fps, divisor \(divisor), link \(linkHz) Hz, hitch \(hitch)")
                        if divisor == 2 && linkHz >= Double(fps) {
                            // A halved sticker shows half of its content frames, not (rate + 1) / 2 of them.
                            // (A catch-up shows one frame for several that came due, so a hitch only lowers the count.)
                            XCTAssertLessThanOrEqual(Double(result.shown), expected / 2.0 + 2.0, "\(fps) fps shown, divisor 2, link \(linkHz) Hz")
                            if !hitch {
                                XCTAssertEqual(Double(result.shown), expected / 2.0, accuracy: 3.0, "\(fps) fps shown, divisor 2, link \(linkHz) Hz")
                            }
                        }
                    }
                }
            }
        }
    }

    func testOddRatesDoNotSpeedUpWhenHalved() {
        // 25 fps halved was 13 fps shown with a frame dropped each time: 26 fps of content (+4 %). 1 fps was doubled.
        let odd = self.runLink(fps: 25, divisor: 2, linkHz: 60.0, seconds: 10.0, hitch: false)
        XCTAssertEqual(Double(odd.advanced), 250.0, accuracy: 3.5)
        XCTAssertEqual(Double(odd.shown), 125.0, accuracy: 2.0)
        let slow = self.runLink(fps: 1, divisor: 2, linkHz: 60.0, seconds: 10.0, hitch: false)
        XCTAssertEqual(Double(slow.advanced), 10.0, accuracy: 3.5)
    }

    func testALateTickAdvancesByTheFramesThatCameDueAndASlowLinkSkipsTheExtra() {
        var schedule = AnimatedStickerFrameSchedule()
        schedule.catchesUp = true
        let start: UInt64 = 10 * self.second
        schedule.add(id: 1, framesPerSecond: 30, repeats: true, now: start)
        // 100 ms with no tick: three frames came due, one is shown, two are dropped.
        let due = schedule.takeDueFrames(now: start + 100_000_000)
        XCTAssertEqual(due.map(\.advance), [3])
        // Without catching up (the timer clock) one fire is one frame, as before.
        var timer = AnimatedStickerFrameSchedule()
        timer.add(id: 1, framesPerSecond: 30, repeats: true, now: start)
        XCTAssertEqual(timer.takeDueFrames(now: start + 100_000_000).map(\.advance), [1])
    }

    func testAStickerThatMustDecodeToSkipCatchesUpByOneFrameAtMostAndStartsOverAfterALongHitch() {
        for divisor in [1, 2] {
            var schedule = AnimatedStickerFrameSchedule()
            schedule.catchesUp = true
            let start: UInt64 = 10 * self.second
            schedule.setRateDivisor(divisor, now: start)
            schedule.add(id: 1, framesPerSecond: 30, repeats: true, canCatchUp: false, now: start)
            // A 900 ms hitch: 27 frames came due; a sticker that decodes every frame it passes moves on by one frame more than
            // the divisor at most.
            let hitch = start + 900_000_000
            XCTAssertEqual(schedule.takeDueFrames(now: hitch).map(\.advance), [divisor + 1], "divisor \(divisor)")
            // And its grid starts over from now: no burst of fires over the following ticks, then the normal rate.
            var advanced = 0
            var fires = 0
            var t = hitch
            for _ in 0 ..< 60 {
                t += 16_666_667
                for due in schedule.takeDueFrames(now: t) {
                    XCTAssertEqual(due.advance, divisor)
                    advanced += due.advance
                    fires += 1
                }
            }
            // One second of 60 Hz ticks at 30 fps content: 30 content frames, within the grid's rounding.
            XCTAssertEqual(Double(advanced), 30.0, accuracy: 3.0, "divisor \(divisor)")
            XCTAssertLessThanOrEqual(fires, 30 / divisor + 2)
        }
        // The same hitch for a sticker that skips for free still catches up (27 frames, the last shown).
        var free = AnimatedStickerFrameSchedule()
        free.catchesUp = true
        let start: UInt64 = 10 * self.second
        free.add(id: 1, framesPerSecond: 30, repeats: true, now: start)
        XCTAssertEqual(free.takeDueFrames(now: start + 900_000_000).map(\.advance), [27])
    }

    /// A sticker whose frames depend on the one before (a delta-coded cache, VP9 while its cache is incomplete) must keep its
    /// content speed when the link is a little slower than the content, and after a short hitch: it re-anchored to the current
    /// time at every late tick before, so a 30 fps sticker played at 0.80x on a 24 Hz link, 0.67x at 20 Hz.
    func testAMustDecodeStickerKeepsItsSpeedOnSlowerLinksAndAfterAHitch() {
        for (fps, divisor, linkHz) in [(30, 1, 20.0), (30, 1, 24.0), (30, 1, 26.7), (30, 1, 30.0), (30, 1, 60.0), (30, 2, 12.0), (30, 2, 15.0), (30, 2, 20.0), (24, 2, 15.0), (24, 1, 20.0)] {
            for hitch in [false, true] {
                let result = self.runLink(fps: fps, divisor: divisor, linkHz: linkHz, seconds: 10.0, hitch: hitch, canCatchUp: false)
                let expected = Double(fps) * result.elapsed
                XCTAssertEqual(Double(result.advanced), expected, accuracy: expected * 0.02 + 2.0, "\(fps) fps, divisor \(divisor), link \(linkHz) Hz, hitch \(hitch)")
            }
        }
    }

    func testAMustDecodeStickerDecodesAtMostOneExtraFramePerTick() {
        for divisor in [1, 2] {
            var schedule = AnimatedStickerFrameSchedule()
            schedule.catchesUp = true
            let start: UInt64 = 10 * self.second
            schedule.setRateDivisor(divisor, now: start)
            schedule.add(id: 1, framesPerSecond: 30, repeats: true, canCatchUp: false, now: start)
            var t = start
            var biggest = 0
            // A 20 Hz link with a 400 ms hitch in the middle.
            for tick in 0 ..< 400 {
                t += 50_000_000
                if tick == 200 {
                    t += 400_000_000
                }
                for due in schedule.takeDueFrames(now: t) {
                    biggest = max(biggest, due.advance)
                }
            }
            XCTAssertLessThanOrEqual(biggest, divisor + 1, "divisor \(divisor)")
        }
    }

    func testASourceThatBecomesFreeToSkipCatchesUpFromThen() {
        var schedule = AnimatedStickerFrameSchedule()
        schedule.catchesUp = true
        let start: UInt64 = 10 * self.second
        schedule.add(id: 1, framesPerSecond: 30, repeats: true, canCatchUp: false, now: start)
        XCTAssertEqual(schedule.takeDueFrames(now: start + 300_000_000).map(\.advance), [2])
        // Its cache became complete: the next late tick advances by every frame that is due.
        schedule.setCanCatchUp(id: 1, true)
        let advance = schedule.takeDueFrames(now: start + 600_000_000).first?.advance ?? 0
        XCTAssertGreaterThan(advance, 10, "every frame that came due, not one more than usual")
    }

    func testAGapOfMoreThanASecondStartsOverInsteadOfDroppingThatManyFramesAtOnce() {
        var schedule = AnimatedStickerFrameSchedule()
        schedule.catchesUp = true
        let start: UInt64 = 10 * self.second
        schedule.add(id: 1, framesPerSecond: 30, repeats: true, now: start)
        let due = schedule.takeDueFrames(now: start + 20 * self.second)
        XCTAssertEqual(due.map(\.advance), [1])
        XCTAssertEqual(schedule.takeDueFrames(now: start + 20 * self.second), [])
    }

    func testAOneShotNeverAdvancesByMoreThanItsFrameWhateverTheDivisor() {
        var schedule = AnimatedStickerFrameSchedule()
        schedule.catchesUp = true
        let start: UInt64 = 10 * self.second
        schedule.setRateDivisor(2, now: start)
        schedule.add(id: 1, framesPerSecond: 30, repeats: false, now: start)
        guard let deadline = schedule.nextDeadline() else {
            return XCTFail("a deadline")
        }
        XCTAssertEqual(Double(deadline - start) / 1e9, 1.0 / 30.0, accuracy: 0.5 / 30.0 + 1e-9, "a one-shot is not halved")
        XCTAssertEqual(schedule.takeDueFrames(now: start + 500_000_000), [AnimatedStickerFrameSchedule.Due(id: 1, advance: 1, repeats: false)])
    }
}
