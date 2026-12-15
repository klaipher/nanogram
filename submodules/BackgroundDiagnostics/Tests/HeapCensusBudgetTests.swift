import XCTest
@testable import BackgroundDiagnostics

final class HeapCensusBudgetTests: XCTestCase {
    private let megabyte: UInt64 = 1024 * 1024

    /// No census while the heap is small or its size is unknown: the normal working set is 200-400 MB, and a census
    /// below 800 MB would mostly describe it rather than what piled up.
    func testNeedsAGrownFootprint() {
        var budget = HeapCensusBudget()
        XCTAssertFalse(budget.shouldRun(footprint: nil, now: 0.0))
        XCTAssertFalse(budget.shouldRun(footprint: 0, now: 0.0))
        XCTAssertFalse(budget.shouldRun(footprint: 800 * self.megabyte - 1, now: 0.0))
        XCTAssertTrue(budget.shouldRun(footprint: 800 * self.megabyte, now: 0.0))
    }

    /// At most one census every 30 minutes, so a day of use writes a handful of lines.
    func testAtMostOnceEveryThirtyMinutes() {
        var budget = HeapCensusBudget()
        let high = 2048 * self.megabyte
        XCTAssertTrue(budget.shouldRun(footprint: high, now: 1000.0))
        XCTAssertFalse(budget.shouldRun(footprint: high, now: 1000.0 + 1799.0))
        XCTAssertTrue(budget.shouldRun(footprint: high, now: 1000.0 + 1800.0))
    }

    /// A refusal for a small heap does not start the wait: the first background with a grown heap gets its census.
    func testRefusalDoesNotStartTheWait() {
        var budget = HeapCensusBudget()
        XCTAssertFalse(budget.shouldRun(footprint: 100 * self.megabyte, now: 0.0))
        XCTAssertTrue(budget.shouldRun(footprint: 900 * self.megabyte, now: 10.0))
    }

    /// A clock behind the last census (it is monotonic, so only in tests) runs nothing.
    func testClockBehindRunsNothing() {
        var budget = HeapCensusBudget()
        XCTAssertTrue(budget.shouldRun(footprint: 900 * self.megabyte, now: 5000.0))
        XCTAssertFalse(budget.shouldRun(footprint: 900 * self.megabyte, now: 10.0))
    }

    /// A memory warning in the background (or while inactive) runs nothing and does not use up the one census.
    func testMemoryWarningNeedsTheForeground() {
        var budget = HeapCensusBudget()
        XCTAssertFalse(budget.shouldRunOnMemoryWarning(footprint: 2048 * self.megabyte, now: 0.0, isActive: false))
        XCTAssertTrue(budget.shouldRunOnMemoryWarning(footprint: 2048 * self.megabyte, now: 1.0, isActive: true))
    }

    /// A mostly compressed heap is skipped (the walk stalled for 10 s there) and does not use up the census.
    func testCompressedHeapSkipsTheCensus() {
        var budget = HeapCensusBudget()
        XCTAssertFalse(budget.shouldRunOnMemoryWarning(footprint: 2048 * self.megabyte, compressed: 257 * self.megabyte, now: 0.0, isActive: true))
        XCTAssertTrue(budget.shouldRunOnMemoryWarning(footprint: 2048 * self.megabyte, compressed: 256 * self.megabyte, now: 1.0, isActive: true))
    }

    /// Only the first warning of the process gets a census, even after the 30 minutes.
    func testOnlyTheFirstWarningRuns() {
        var budget = HeapCensusBudget()
        XCTAssertTrue(budget.shouldRunOnMemoryWarning(footprint: 2048 * self.megabyte, now: 0.0, isActive: true))
        XCTAssertFalse(budget.shouldRunOnMemoryWarning(footprint: 2048 * self.megabyte, now: 5000.0, isActive: true))
    }

    /// A small heap at the warning does not use up the census.
    func testSmallHeapAtWarningKeepsTheCensus() {
        var budget = HeapCensusBudget()
        XCTAssertFalse(budget.shouldRunOnMemoryWarning(footprint: 100 * self.megabyte, now: 0.0, isActive: true))
        XCTAssertTrue(budget.shouldRunOnMemoryWarning(footprint: 2048 * self.megabyte, now: 1.0, isActive: true))
    }
}
