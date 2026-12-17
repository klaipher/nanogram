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
///
/// The grid is always the sticker's own content rate, exactly (no rounding of the rate), so its speed is exact at any tick
/// rate. While the device saves power a repeating sticker shows every `rateDivisor`-th content frame: the frame after
/// `gridIndex` that is due is `gridIndex + rateDivisor - 1`, and it comes `rateDivisor` content intervals after the last
/// one, exactly. With `catchesUp` (the display-link clock) a tick that comes late, or on a link that runs slower than the
/// content, advances the sticker by all the content frames that are due (a whole multiple of the divisor, the last of them
/// shown, the others dropped), so the speed does not depend on the tick rate or on main-thread hitches. A gap of more
/// than a second of content starts the grid over instead of dropping that many frames at once. The stickers that cannot
/// pass a frame without decoding it (delta-coded caches, VP9) catch up by one extra frame per tick at most (`boundedExtra`),
/// so a link a little slower than the content (a 24 Hz panel for 30 fps) or a short hitch keeps their speed at the cost of
/// one more decoded frame per tick, and a lag beyond `maximumLag` starts their grid over from the current time instead of
/// a burst of decoded and dropped frames.
struct AnimatedStickerFrameSchedule {
    private struct Entry {
        /// The sticker's own frame rate.
        let contentFramesPerSecond: UInt64
        let repeats: Bool
        /// Whether a late tick may advance this sticker by every frame it missed: only where passing a frame costs nothing.
        /// A sticker whose frames depend on the one before decodes every frame it passes, so it advances by one extra
        /// frame per tick at most and re-anchors to the current time when further behind.
        var canCatchUp: Bool
        /// Content frames per shown frame: the rate divisor for a repeating sticker, 1 for a one-shot.
        let divisor: UInt64
        /// The next content frame's index on the content rate's grid since uptime zero.
        var gridIndex: UInt64

        /// When the frame that is shown next comes.
        var due: UInt64 {
            return AnimatedStickerFrameSchedule.time(gridIndex: self.gridIndex + self.divisor - 1, framesPerSecond: self.contentFramesPerSecond)
        }
    }

    /// One sticker's part of a tick: how many content frames it moves on (the last is shown, the ones before it are dropped).
    struct Due: Equatable {
        let id: Int
        let advance: Int
        /// Whether the sticker keeps playing (a one-shot leaves with its frame).
        let repeats: Bool
    }

    /// Whether a tick that finds a sticker late advances it by every frame that came due (display-link clock).
    var catchesUp = false

    /// The frames a sticker that decodes everything it passes advances by beyond its divisor in one tick.
    static let boundedExtra = 1

    /// How far behind (content frames, at least this, or a quarter of a second of content) such a sticker may fall before its
    /// grid starts over.
    static func maximumLag(contentFramesPerSecond: UInt64) -> UInt64 {
        return max(3, contentFramesPerSecond / 4)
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
    mutating func add(id: Int, framesPerSecond: Int, repeats: Bool, canCatchUp: Bool = true, now: UInt64) {
        guard let rate = AnimatedStickerFrameSchedule.validRate(framesPerSecond) else {
            self.entries.removeValue(forKey: id)
            return
        }
        self.entries[id] = self.makeEntry(contentFramesPerSecond: framesPerSecond, rate: rate, repeats: repeats, canCatchUp: canCatchUp, now: now)
    }

    private func makeEntry(contentFramesPerSecond: Int, rate: UInt64, repeats: Bool, canCatchUp: Bool, now: UInt64) -> Entry {
        let divisor = repeats ? UInt64(self.rateDivisor) : 1
        let start = AnimatedStickerFrameSchedule.gridIndex(at: now, framesPerSecond: rate, roundingToNearest: true)
        return Entry(contentFramesPerSecond: rate, repeats: repeats, canCatchUp: canCatchUp, divisor: divisor, gridIndex: start + 1)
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
            self.entries[id] = self.makeEntry(contentFramesPerSecond: Int(entry.contentFramesPerSecond), rate: entry.contentFramesPerSecond, repeats: entry.repeats, canCatchUp: entry.canCatchUp, now: now)
        }
    }

    /// The highest rate any sticker shows frames at now (its content rate divided by its divisor, rounded up: a hint for the
    /// display link only); nil when nothing plays.
    var highestRate: Int? {
        return self.entries.values.map { Int(AnimatedStickerClockPolicy.effectiveRate(contentFramesPerSecond: Int($0.contentFramesPerSecond), divisor: Int($0.divisor))) }.max()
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

    /// A sticker's source can pass frames without decoding them (a video sticker whose cache became complete) or no longer can.
    mutating func setCanCatchUp(id: Int, _ value: Bool) {
        self.entries[id]?.canCatchUp = value
    }

    /// The stickers whose frame is due at `now` (or within `tolerance` after it), in id order, each with the number of
    /// content frames it moves on. Each fires once and moves to its next frame time after that; a one-shot leaves.
    mutating func takeDueFrames(now: UInt64) -> [Due] {
        let horizon = now &+ AnimatedStickerFrameSchedule.tolerance
        var ids: [Int] = []
        for (id, entry) in self.entries where entry.due <= horizon {
            ids.append(id)
        }
        ids.sort()
        var result: [Due] = []
        for id in ids {
            guard var entry = self.entries[id] else {
                continue
            }
            if !entry.repeats {
                self.entries.removeValue(forKey: id)
                result.append(Due(id: id, advance: 1, repeats: false))
                continue
            }
            // The index of the last content frame whose time has come.
            let horizonIndex = AnimatedStickerFrameSchedule.gridIndex(at: horizon, framesPerSecond: entry.contentFramesPerSecond, roundingToNearest: false)
            let divisor = entry.divisor
            var advance = divisor
            if self.catchesUp && entry.canCatchUp {
                let available = horizonIndex >= entry.gridIndex ? horizonIndex - entry.gridIndex + 1 : 0
                if available > max(entry.contentFramesPerSecond, divisor) {
                    // More than a second late: start over from now.
                    entry.gridIndex = max(entry.gridIndex + divisor, horizonIndex + 1)
                } else {
                    advance = max(divisor, available / divisor * divisor)
                    entry.gridIndex += advance
                }
            } else if self.catchesUp {
                // Every frame it passes is decoded: at most `boundedExtra` more than usual per tick, and a lag that does not
                // shrink that way starts the grid over.
                let available = horizonIndex >= entry.gridIndex ? horizonIndex - entry.gridIndex + 1 : 0
                advance = max(divisor, min(available, divisor + UInt64(AnimatedStickerFrameSchedule.boundedExtra)))
                entry.gridIndex += advance
                let lag = horizonIndex + 1 > entry.gridIndex ? horizonIndex + 1 - entry.gridIndex : 0
                if lag > AnimatedStickerFrameSchedule.maximumLag(contentFramesPerSecond: entry.contentFramesPerSecond) {
                    entry.gridIndex = horizonIndex + 1
                }
            } else {
                // A late wake fires once and continues on the grid (re-anchored to now when it is behind).
                entry.gridIndex = max(entry.gridIndex + divisor, horizonIndex + 1)
            }
            self.entries[id] = entry
            result.append(Due(id: id, advance: Int(clamping: advance), repeats: true))
        }
        return result
    }

    /// Back from the background, where nothing ticked: every sticker's next frame comes one interval after `now` (on its
    /// grid), as the old timers started again on return, without a burst of the frames it missed.
    mutating func restart(now: UInt64) {
        for (id, entry) in self.entries {
            var entry = entry
            entry.gridIndex = AnimatedStickerFrameSchedule.gridIndex(at: now, framesPerSecond: entry.contentFramesPerSecond, roundingToNearest: true) + 1
            self.entries[id] = entry
        }
    }
}
