import Foundation

/// The transaction running on a Postbox queue, readable from any thread (`Postbox.runningTransaction()`) while that
/// queue is busy with it. iOS kills an app that is suspended while a transaction holds the SQLite lock of a database
/// in the shared container (0xdead10cc), so a background-task drain that times out logs what it was still waiting for.
public struct PostboxRunningTransaction {
    public let file: String
    public let line: Int
    /// `CFAbsoluteTimeGetCurrent()` when it began.
    public let startTime: Double

    public init(file: String, line: Int, startTime: Double) {
        self.file = file
        self.line = line
        self.startTime = startTime
    }

    /// The call site, as the transaction logs name it ("ChatListViewState.swift:1078").
    public var site: String {
        return TransactionWriteAttribution.siteName(file: self.file, line: self.line)
    }

    /// "ChatListViewState.swift:1078 for 4300 ms".
    public func logDescription(now: Double) -> String {
        let milliseconds = max(0.0, now - self.startTime) * 1000.0
        return "\(self.site) for \(String(format: "%.0f", milliseconds)) ms"
    }
}

/// Nanogram: the CPU time the calling thread has used so far, in nanoseconds (`CLOCK_THREAD_CPUTIME_ID`; 0 if it cannot
/// be read). A transaction's logged wall time also counts the time its thread waited to run: an app that has just gone
/// to the background is throttled and then suspended, so "took 4322 ms" logged then can be a few dozen ms of work.
func postboxThreadCPUTimeNanoseconds() -> UInt64 {
    return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
}

/// The milliseconds of CPU time between two readings of `postboxThreadCPUTimeNanoseconds()` on one thread; 0 when `end`
/// is not after `start` (a failed reading).
func postboxCPUMilliseconds(start: UInt64, end: UInt64) -> Double {
    guard end > start else {
        return 0.0
    }
    return Double(end - start) / 1_000_000.0
}
