import Foundation

/// What one checkpoint copied, and which checkpoints at twice or three times the threshold (T) the schedule
/// simulated over the same frames closed with it (a diagnostic only: nothing here changes when or how the WAL is
/// checkpointed).
///
/// The frames a connection appends do not depend on the checkpoint schedule, so a checkpoint every k * T frames copies
/// the distinct pages of the frames it covers. The estimator replays that schedule over the real segments (the frames
/// each of our checkpoints backfilled, of any length: a partial-then-complete pair or a long WAL gives a segment of
/// more or fewer than T frames): for each k in {2, 3} it keeps one running union and a frame count, adds each segment,
/// and when the frames reach k * T it emits the union (one checkpoint at k * T) with the sum of the segments' own
/// page counts (what the actual checkpoints copied), and starts the next window. A segment of k * T or more frames
/// closes a window by itself.
///
/// Memory is bounded by the schedule: a window is open only below k * T frames, so each union holds at most
/// k * T - 1 + (one segment) page numbers, and the two together under 5 * T + 2 segments `UInt32` (for T = 3000 about
/// 15000 + segments, well under 1 MB with the set overhead); nothing is kept per segment. A group is a run of segments
/// on an unbroken stream of WAL generations; a checkpoint that ran elsewhere (the notification extension), a partial
/// one, an unreadable WAL or a WAL generation we did not see (salt jump) breaks it and the open windows are dropped,
/// so no estimate spans the gap.
///
/// A window at 2x or 3x holds up to 6000 or 9000 frames (about 24 or 37 MB at 4 KB pages), more than the 24 MB
/// `journal_size_limit`: the truncate-and-regrow cost of such a WAL is not counted in the estimate.
///
/// Not thread-safe by itself: it is driven from the Postbox queue, like `SqliteWalWriteAccounting` that owns it.
struct SqliteWalCheckpointEstimate: Equatable {
    /// A window of the simulated schedule that closed: one checkpoint at k * T.
    struct Window: Equatable {
        /// Distinct pages of the window (what one checkpoint at k * T copies).
        var union: Int
        /// The sum of the distinct pages of the segments in it (what the checkpoints at T copied).
        var base: Int
        var segments: Int
        var frames: Int
    }

    /// Distinct pages this checkpoint copied (the byte total is this times the page size).
    var pages: Int
    /// What a 1000-frame checkpoint would have copied over the same frames: the sum of the distinct pages of each
    /// 1000-frame sub-window of the segment.
    var pagesAt1k: Int
    /// 1-based position of this segment in the current unbroken group.
    var groupIndex: Int
    var closed2x: Window?
    var closed3x: Window?
}

final class SqliteWalCheckpointEstimator {
    private struct Schedule {
        let multiple: Int
        var union = Set<UInt32>()
        var frames = 0
        var base = 0
        var segments = 0

        init(multiple: Int) {
            self.multiple = multiple
        }

        mutating func add(pages: Set<UInt32>, frames segmentFrames: Int, thresholdFrames: Int) -> SqliteWalCheckpointEstimate.Window? {
            self.union.formUnion(pages)
            self.frames += segmentFrames
            self.base += pages.count
            self.segments += 1
            if self.frames >= self.multiple * thresholdFrames {
                let window = SqliteWalCheckpointEstimate.Window(union: self.union.count, base: self.base, segments: self.segments, frames: self.frames)
                self.reset()
                return window
            }
            return nil
        }

        mutating func reset() {
            self.union = Set()
            self.frames = 0
            self.base = 0
            self.segments = 0
        }
    }

    private let thresholdFrames: Int
    private var schedule2x = Schedule(multiple: 2)
    private var schedule3x = Schedule(multiple: 3)
    private var groupIndex = 0
    /// salt-1 of the WAL generation of the last recorded segment.
    private var lastSalt: UInt32?

    init(thresholdFrames: Int) {
        self.thresholdFrames = max(1, thresholdFrames)
    }

    /// Page numbers currently held by the open windows (the memory bound; for tests).
    var heldPages: Int {
        return self.schedule2x.union.count + self.schedule3x.union.count
    }

    var isEmpty: Bool {
        return self.groupIndex == 0
    }

    /// Records a complete checkpoint of one segment of `frames` frames. `salt` is salt-1 of the WAL header the segment
    /// was read from: SQLite adds 1 at every restart, so the same value (the WAL did not restart) or the next one is a
    /// stream we saw whole; anything else is a generation that was checkpointed and restarted without us (the
    /// notification extension) and breaks the group first (`didBreak`).
    func record(pages: Set<UInt32>, frames: Int, subWindowDistinctSum: Int, salt: UInt32?, didBreak: inout Bool) -> SqliteWalCheckpointEstimate {
        if let salt, let last = self.lastSalt {
            let step = salt &- last
            if step > 1 {
                didBreak = self.breakGroup()
            }
        }
        self.lastSalt = salt
        self.groupIndex += 1
        var estimate = SqliteWalCheckpointEstimate(pages: pages.count, pagesAt1k: subWindowDistinctSum, groupIndex: self.groupIndex)
        estimate.closed2x = self.schedule2x.add(pages: pages, frames: frames, thresholdFrames: self.thresholdFrames)
        estimate.closed3x = self.schedule3x.add(pages: pages, frames: frames, thresholdFrames: self.thresholdFrames)
        return estimate
    }

    /// Ends the group: no estimate may span what happened. Returns true when it dropped recorded checkpoints that were
    /// still in an open window (a break with nothing pending is not counted).
    @discardableResult
    func breakGroup() -> Bool {
        let hadPending = self.schedule2x.segments > 0 || self.schedule3x.segments > 0
        self.schedule2x.reset()
        self.schedule3x.reset()
        self.groupIndex = 0
        self.lastSalt = nil
        return hadPending
    }
}

/// The `-shm` file's wal-index header (two identical copies of 48 bytes in native byte order at offsets 0 and 48),
/// where SQLite keeps the number of valid WAL frames (`mxFrame`) and the page size (`szPage`; 1 means 65536) once
/// recovery has run. Valid only when both copies agree and `isInit` is set.
struct SqliteWalIndexHeader: Equatable {
    var mxFrame: Int
    var pageSize: Int

    static let size = 48

    /// `bytes` holds the first 96 bytes of the `-shm` file (both copies).
    static func parse(_ bytes: [UInt8]) -> SqliteWalIndexHeader? {
        if bytes.count < 2 * size || Array(bytes[0 ..< size]) != Array(bytes[size ..< 2 * size]) {
            return nil
        }
        func word(_ offset: Int) -> UInt32 {
            return bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
        }
        // iVersion 3007000, isInit at byte 12.
        if word(0) != 3007000 || bytes[12] != 1 {
            return nil
        }
        let rawPageSize = bytes.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 14, as: UInt16.self)) }
        let pageSize = rawPageSize == 1 ? 65536 : rawPageSize
        if pageSize < 512 {
            return nil
        }
        return SqliteWalIndexHeader(mxFrame: Int(word(16)), pageSize: pageSize)
    }

    /// Reads the header of `path` (the `-shm` file), or nil when it cannot be read or is not valid.
    static func read(shmPath: String) -> SqliteWalIndexHeader? {
        let descriptor = open(shmPath, O_RDONLY)
        if descriptor < 0 {
            return nil
        }
        defer {
            close(descriptor)
        }
        var bytes = [UInt8](repeating: 0, count: 2 * size)
        if pread(descriptor, &bytes, bytes.count, 0) != bytes.count {
            return nil
        }
        return parse(bytes)
    }
}

/// Wall time for the diagnostic timings (no sleep time, monotonic).
@inline(__always)
func walDiagnosticNowNanoseconds() -> UInt64 {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
}

enum SqliteWalDiagnosticBuckets {
    /// A time bucket for a counter that is safe to add across processes and days (a maximum is not): the ledger sums
    /// counters, so latency spread is kept as a histogram. Upper bounds in milliseconds.
    static let latencyNames = ["lt1ms", "lt4ms", "lt16ms", "lt32ms", "lt64ms", "lt128ms", "ge128ms"]

    static func latencyIndex(microseconds: Int) -> Int {
        let ms = Double(microseconds) / 1000.0
        if ms < 1 { return 0 }
        if ms < 4 { return 1 }
        if ms < 16 { return 2 }
        if ms < 32 { return 3 }
        if ms < 64 { return 4 }
        if ms < 128 { return 5 }
        return 6
    }

    static func latency(microseconds: Int) -> String {
        return latencyNames[latencyIndex(microseconds: microseconds)]
    }

    /// WAL frames found at open, in thousands, for the recovery-time table.
    static func openFrames(_ frames: Int?) -> String {
        guard let frames else { return "funknown" }
        if frames <= 0 { return "f0" }
        if frames < 1000 { return "f1to999" }
        if frames < 2000 { return "f1000to1999" }
        if frames < 3000 { return "f2000to2999" }
        return "f3000plus"
    }
}
