import Foundation

/// When the app takes a heap census (`heap_census_line` in the HeapCensus module) for the short log: on entering the
/// background, once the footprint has reached 800 MB, at most once every 30 minutes. The census lists every malloc
/// block (other threads that allocate wait for a few tens of milliseconds), so it runs only while the app is leaving
/// the screen, and only when the heap is large enough for whatever piles up to dominate it.
///
/// `now` is a monotonic time in seconds (`ProcessInfo.systemUptime`); a value behind the last census runs nothing.
public struct HeapCensusBudget: Sendable {
    public static let footprintThreshold: UInt64 = 800 * 1024 * 1024
    public static let interval: Double = 1800.0

    private var lastRun: Double?

    public init() {
    }

    /// `footprint` in bytes, nil when unknown (never runs).
    public mutating func shouldRun(footprint: UInt64?, now: Double) -> Bool {
        guard let footprint, footprint >= HeapCensusBudget.footprintThreshold else {
            return false
        }
        if let lastRun = self.lastRun, now - lastRun < HeapCensusBudget.interval {
            return false
        }
        self.lastRun = now
        return true
    }
}
