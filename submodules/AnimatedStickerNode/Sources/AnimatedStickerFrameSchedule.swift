import Foundation

/// The frame times of the playing stickers, which the one shared timer of `AnimatedStickerFrameDriver` follows (owner
/// decision 2026-12-02). Each sticker used to run its own repeating timer, so N stickers woke the decode queue (and then
/// the main thread) N times per frame period.
///
/// A sticker's frames come on its rate's own grid: the multiples of 1/fps s since uptime zero. So stickers of a rate
/// wake together, and every rate that divides 60 (60, 30, 20, 15 fps) lands on the same 60 Hz ticks; other rates (24,
/// 25 fps) keep their exact frame times. A sticker starts on the grid point nearest to the moment it starts, and its
/// first frame comes one interval after that, as the old timer's first fire came one interval after its start (within
/// half an interval). A late wake fires a sticker once and continues on its grid, as a repeating GCD timer coalesces the
/// fires it missed. Times are nanoseconds of uptime (`DispatchTime.uptimeNanoseconds`), in 128-bit intermediate math, so
/// nothing overflows however long the device has been up.
struct AnimatedStickerFrameSchedule {
    private struct Entry {
        /// The rate the sticker ticks at now: its content rate, halved while the device saves power.
        let framesPerSecond: UInt64
        /// The sticker's own frame rate.
        let contentFramesPerSecond: Int
        let repeats: Bool
        /// The next frame's index on the rate's grid since uptime zero.
        var gridIndex: UInt64

        var due: UInt64 {
            return AnimatedStickerFrameSchedule.time(gridIndex: self.gridIndex, framesPerSecond: self.framesPerSecond)
        }
    }

    /// A frame due this soon after a wake fires with it: absorbs the nanosecond rounding between grids.
    static let tolerance: UInt64 = 1_000_000

    private static let nanosecondsPerSecond: UInt64 = 1_000_000_000

    private var entries: [Int: Entry] = [:]

    /// 2 while the display-link clock halves the rates (Low Power Mode, thermal pressure); 1 otherwise.
    private(set) var rateDivisor: Int = 1

    var isEmpty: Bool {
        return self.entries.isEmpty
    }

    /// `gridIndex / framesPerSecond` seconds, in nanoseconds, rounded down.
    private static func time(gridIndex: UInt64, framesPerSecond: UInt64) -> UInt64 {
        let product = gridIndex.multipliedFullWidth(by: AnimatedStickerFrameSchedule.nanosecondsPerSecond)
        // The quotient is a time in nanoseconds of uptime: it fits.
        return framesPerSecond.dividingFullWidth(product).quotient
    }

    /// The grid index at `time`: rounded down, or to the nearest grid point.
    private static func gridIndex(at time: UInt64, framesPerSecond: UInt64, roundingToNearest: Bool) -> UInt64 {
        var product = time.multipliedFullWidth(by: framesPerSecond)
        if roundingToNearest {
            let (low, overflow) = product.low.addingReportingOverflow(AnimatedStickerFrameSchedule.nanosecondsPerSecond / 2)
            product = (overflow ? product.high + 1 : product.high, low)
        }
        return AnimatedStickerFrameSchedule.nanosecondsPerSecond.dividingFullWidth(product).quotient
    }

    /// The rates the old timer could not have run at are left alone: none (0 never fired) and absurd ones.
    private static func validRate(_ framesPerSecond: Int) -> UInt64? {
        guard let rate = UInt64(exactly: framesPerSecond), rate > 0, rate <= 1000 else {
            return nil
        }
        return rate
    }

    /// A sticker starts playing at `now`: its first frame comes one interval after the grid point nearest to `now`.
    /// A one-shot (`repeats` false) fires once. A rate of zero never fires, as the old 1/0 s timer never did.
    mutating func add(id: Int, framesPerSecond: Int, repeats: Bool, now: UInt64) {
        guard let rate = AnimatedStickerFrameSchedule.validRate(framesPerSecond) else {
            self.entries.removeValue(forKey: id)
            return
        }
        self.entries[id] = self.makeEntry(contentFramesPerSecond: framesPerSecond, rate: rate, repeats: repeats, now: now)
    }

    private func makeEntry(contentFramesPerSecond: Int, rate: UInt64, repeats: Bool, now: UInt64) -> Entry {
        let effective = UInt64(AnimatedStickerClockPolicy.effectiveRate(contentFramesPerSecond: Int(rate), divisor: self.rateDivisor))
        let start = AnimatedStickerFrameSchedule.gridIndex(at: now, framesPerSecond: effective, roundingToNearest: true)
        return Entry(framesPerSecond: effective, contentFramesPerSecond: contentFramesPerSecond, repeats: repeats, gridIndex: start + 1)
    }

    /// The rates change (Low Power Mode or thermal pressure began or ended): every sticker's next frame comes one
    /// interval of its new rate after `now`.
    mutating func setRateDivisor(_ divisor: Int, now: UInt64) {
        let divisor = max(1, divisor)
        if divisor == self.rateDivisor {
            return
        }
        self.rateDivisor = divisor
        for (id, entry) in self.entries {
            self.entries[id] = self.makeEntry(contentFramesPerSecond: entry.contentFramesPerSecond, rate: UInt64(entry.contentFramesPerSecond), repeats: entry.repeats, now: now)
        }
    }

    /// The highest rate any sticker ticks at now; nil when nothing plays.
    var highestRate: Int? {
        return self.entries.values.map { Int($0.framesPerSecond) }.max()
    }

    mutating func remove(id: Int) {
        self.entries.removeValue(forKey: id)
    }

    /// Whether the sticker still has frames to come (a one-shot leaves when it fired).
    func contains(id: Int) -> Bool {
        return self.entries[id] != nil
    }

    /// When the next frame of any sticker is due; nil when nothing plays (the timer then stops).
    func nextDeadline() -> UInt64? {
        return self.entries.values.lazy.map(\.due).min()
    }

    /// The stickers whose frame is due at `now` (or within `tolerance` after it), in id order. Each fires once and moves
    /// to its first frame time after `now`; a one-shot leaves.
    mutating func takeDue(now: UInt64) -> [Int] {
        let horizon = now &+ AnimatedStickerFrameSchedule.tolerance
        var result: [Int] = []
        for (id, entry) in self.entries where entry.due <= horizon {
            result.append(id)
        }
        result.sort()
        for id in result {
            guard var entry = self.entries[id] else {
                continue
            }
            if !entry.repeats {
                self.entries.removeValue(forKey: id)
                continue
            }
            let firstAfterHorizon = AnimatedStickerFrameSchedule.gridIndex(at: horizon, framesPerSecond: entry.framesPerSecond, roundingToNearest: false) + 1
            entry.gridIndex = max(entry.gridIndex + 1, firstAfterHorizon)
            self.entries[id] = entry
        }
        return result
    }

    /// Back from the background, where nothing ticked: every sticker's next frame comes one interval after `now` (on its
    /// grid), as the old timers started again on return, without a burst of the frames it missed.
    mutating func restart(now: UInt64) {
        for (id, entry) in self.entries {
            var entry = entry
            entry.gridIndex = AnimatedStickerFrameSchedule.gridIndex(at: now, framesPerSecond: entry.framesPerSecond, roundingToNearest: true) + 1
            self.entries[id] = entry
        }
    }
}
