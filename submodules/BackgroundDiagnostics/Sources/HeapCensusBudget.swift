import Foundation

/// When the app takes a heap census (`heap_census_line` in the HeapCensus module) for the short log: on the first memory
/// warning of the process, while the app is in the foreground, once the footprint has reached 800 MB, at most once
/// every 30 minutes. The census lists every malloc block while holding each zone's lock, so other threads that allocate
/// wait (a few tens of milliseconds on a small heap, 10 s on an 800 MB heap with much of it compressed, 2026-12-08). It
/// never runs on entering the background: there the wait stalled the Postbox queue during the background drain. The
/// iOS memory warning arrives at about 2.7 GB, the size at which the owner of the growth is worth naming.
///
/// `now` is a monotonic time in seconds (`ProcessInfo.systemUptime`); a value behind the last census runs nothing.
public struct HeapCensusBudget: Sendable {
    public static let footprintThreshold: UInt64 = 800 * 1024 * 1024
    public static let interval: Double = 1800.0
    /// Above this much compressed memory the census is skipped: the 10 s walks of 2026-12-08 were on a heap that was mostly
    /// compressed (the walk faults it in while holding the zone lock). The ASCGImageBuffer size buckets and the live-object
    /// counters in the memory detail line name the owner without a walk. A walk that has started cannot be stopped.
    public static let compressedLimit: UInt64 = 256 * 1024 * 1024

    private var lastRun: Double?
    private var warningCensusDone = false

    public init() {
    }

    /// The census for a memory warning: only the first one of the process, and only while the app is in the foreground
    /// (`isActive`), so the zone locks never block the background drain, and only while the compressed memory is within
    /// `compressedLimit` (nil when unknown: runs). `footprint` in bytes, nil when unknown.
    public mutating func shouldRunOnMemoryWarning(footprint: UInt64?, compressed: UInt64? = nil, now: Double, isActive: Bool) -> Bool {
        guard isActive, !self.warningCensusDone else {
            return false
        }
        if let compressed, compressed > HeapCensusBudget.compressedLimit {
            return false
        }
        guard self.shouldRun(footprint: footprint, now: now) else {
            return false
        }
        self.warningCensusDone = true
        return true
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
