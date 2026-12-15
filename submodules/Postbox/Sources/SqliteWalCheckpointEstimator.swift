import Foundation

/// What a checkpoint at the current threshold copied, and what one checkpoint at twice or three times the threshold
/// would have copied instead (a diagnostic only: nothing here changes when or how the WAL is checkpointed).
///
/// The frames a connection appends do not depend on the checkpoint schedule, so a checkpoint every k * T frames
/// copies the distinct pages of k consecutive T-frame segments: the union of the page sets of the last k checkpoints
/// at T. The estimator keeps the page sets of the last three checkpoints (a few thousand `UInt32` each, under 50 KB)
/// and nothing else. A group is a run of consecutive checkpoints this connection ran on an unbroken stream of
/// segments; a checkpoint that ran elsewhere (the notification extension), a partial one, or an unreadable WAL
/// breaks it, and the sets are dropped so no estimate spans the gap.
///
/// Not thread-safe by itself: it is driven from the Postbox queue, like `SqliteWalWriteAccounting` that owns it.
struct SqliteWalCheckpointEstimate: Equatable {
    /// Distinct pages this checkpoint copied (the byte total is this times the page size).
    var pages: Int
    /// What a 1000-frame checkpoint would have copied over the same frames: the sum of the distinct pages of each
    /// 1000-frame sub-window of the segment.
    var pagesAt1k: Int
    /// 1-based position in the current unbroken group.
    var groupIndex: Int
    /// |S_i ∪ S_(i-1)| and |S_i| + |S_(i-1)|: one checkpoint at 2x against the two at 1x. Nil for the first of a group.
    var unionAt2x: Int?
    var baseAt2x: Int?
    /// The same over the last three checkpoints. Nil until the group has three.
    var unionAt3x: Int?
    var baseAt3x: Int?

    /// The ledger takes the 2x estimate at every 2nd checkpoint of a group (so the pairs do not overlap) and the 3x
    /// one at every 3rd.
    var closesPair: Bool {
        return self.unionAt2x != nil && self.groupIndex % 2 == 0
    }

    var closesTriple: Bool {
        return self.unionAt3x != nil && self.groupIndex % 3 == 0
    }
}

final class SqliteWalCheckpointEstimator {
    /// The page sets of the last (up to) three checkpoints of the current group, oldest first.
    private var recent: [Set<UInt32>] = []
    private var groupIndex = 0

    var isEmpty: Bool {
        return self.recent.isEmpty
    }

    /// Records a complete checkpoint of one segment.
    func record(pages: Set<UInt32>, subWindowDistinctSum: Int) -> SqliteWalCheckpointEstimate {
        self.groupIndex += 1
        self.recent.append(pages)
        if self.recent.count > 3 {
            self.recent.removeFirst(self.recent.count - 3)
        }
        var estimate = SqliteWalCheckpointEstimate(pages: pages.count, pagesAt1k: subWindowDistinctSum, groupIndex: self.groupIndex)
        if self.recent.count >= 2 {
            let last2 = self.recent.suffix(2)
            estimate.unionAt2x = last2.reduce(into: Set<UInt32>()) { $0.formUnion($1) }.count
            estimate.baseAt2x = last2.reduce(0) { $0 + $1.count }
        }
        if self.recent.count >= 3 {
            estimate.unionAt3x = self.recent.reduce(into: Set<UInt32>()) { $0.formUnion($1) }.count
            estimate.baseAt3x = self.recent.reduce(0) { $0 + $1.count }
        }
        return estimate
    }

    /// Ends the group: no estimate may span what happened. Returns true when it dropped recorded checkpoints, that
    /// is, when a group was really broken (a break with nothing recorded is not counted).
    @discardableResult
    func breakGroup() -> Bool {
        let hadGroup = self.groupIndex > 0
        self.recent.removeAll()
        self.groupIndex = 0
        return hadGroup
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
    static func latency(microseconds: Int) -> String {
        let ms = Double(microseconds) / 1000.0
        if ms < 1 { return "lt1ms" }
        if ms < 4 { return "lt4ms" }
        if ms < 16 { return "lt16ms" }
        if ms < 32 { return "lt32ms" }
        if ms < 64 { return "lt64ms" }
        if ms < 128 { return "lt128ms" }
        return "ge128ms"
    }

    /// WAL frames found at open, in thousands, for the recovery-time table.
    static func openFrames(_ frames: Int) -> String {
        if frames <= 0 { return "f0" }
        if frames < 1000 { return "f1to999" }
        if frames < 2000 { return "f1000to1999" }
        if frames < 3000 { return "f2000to2999" }
        return "f3000plus"
    }
}
