import Foundation
import XCTest
import DiskWriteAccounting
@testable import Postbox

/// The WAL checkpoint diagnostic (r1215 REPORT-wal-checkpoint.md, section 4): what a checkpoint at twice and three
/// times the threshold would copy is the union of the page sets of the last two or three checkpoints. Nothing here
/// changes the checkpoint behaviour.
final class SqliteWalCheckpointDiagnosticTests: XCTestCase {
    // MARK: the estimator

    func testUnionEstimatesAreExactOnKnownPageSets() {
        let estimator = SqliteWalCheckpointEstimator()
        let first = estimator.record(pages: [1, 2, 3], subWindowDistinctSum: 4)
        XCTAssertEqual(first.pages, 3)
        XCTAssertEqual(first.pagesAt1k, 4)
        XCTAssertEqual(first.groupIndex, 1)
        XCTAssertNil(first.unionAt2x)
        XCTAssertNil(first.unionAt3x)
        XCTAssertFalse(first.closesPair)

        let second = estimator.record(pages: [3, 4], subWindowDistinctSum: 2)
        XCTAssertEqual(second.unionAt2x, 4, "{1,2,3} and {3,4} share page 3")
        XCTAssertEqual(second.baseAt2x, 5)
        XCTAssertNil(second.unionAt3x)
        XCTAssertTrue(second.closesPair)
        XCTAssertFalse(second.closesTriple)

        let third = estimator.record(pages: [4, 5, 6, 1], subWindowDistinctSum: 4)
        XCTAssertEqual(third.unionAt2x, 5, "{3,4} and {4,5,6,1}")
        XCTAssertEqual(third.baseAt2x, 6)
        XCTAssertEqual(third.unionAt3x, 6, "pages 1...6")
        XCTAssertEqual(third.baseAt3x, 9)
        XCTAssertFalse(third.closesPair, "odd position: pairs do not overlap")
        XCTAssertTrue(third.closesTriple)

        // Only the last three are kept: the fourth drops {1,2,3}.
        let fourth = estimator.record(pages: [9], subWindowDistinctSum: 1)
        XCTAssertEqual(fourth.unionAt3x, 6, "{3,4} {4,5,6,1} {9}: 1,3,4,5,6,9")
        XCTAssertEqual(fourth.baseAt3x, 7)
        XCTAssertTrue(fourth.closesPair)
        XCTAssertFalse(fourth.closesTriple)
    }

    func testABrokenGroupStartsOverAndSpansNothing() {
        let estimator = SqliteWalCheckpointEstimator()
        XCTAssertFalse(estimator.breakGroup(), "nothing recorded: not a broken group")
        let _ = estimator.record(pages: [1, 2], subWindowDistinctSum: 2)
        let _ = estimator.record(pages: [2, 3], subWindowDistinctSum: 2)
        XCTAssertTrue(estimator.breakGroup())
        XCTAssertTrue(estimator.isEmpty)
        let afterBreak = estimator.record(pages: [7, 8], subWindowDistinctSum: 2)
        XCTAssertEqual(afterBreak.groupIndex, 1)
        XCTAssertNil(afterBreak.unionAt2x, "the checkpoints before the break are not unioned")
    }

    func testTheEstimatorKeepsAtMostThreeSets() {
        let estimator = SqliteWalCheckpointEstimator()
        for i in 0 ..< 50 {
            let estimate = estimator.record(pages: Set((0 ..< 2000).map { UInt32(i * 2000 + $0) }), subWindowDistinctSum: 2000)
            if i >= 2 {
                XCTAssertEqual(estimate.unionAt3x, 6000)
            }
        }
    }

    // MARK: the page scan

    private func writeFakeWal(path: String, pages: [UInt32], pageSize: Int = 4096) {
        var data = Data(count: 32)
        for page in pages {
            var header = Data(count: 24)
            header[0] = UInt8((page >> 24) & 0xff)
            header[1] = UInt8((page >> 16) & 0xff)
            header[2] = UInt8((page >> 8) & 0xff)
            header[3] = UInt8(page & 0xff)
            data.append(header)
            data.append(Data(count: pageSize))
        }
        FileManager.default.createFile(atPath: path, contents: data)
    }

    func testPageScanReturnsThePageSetAndTheSubWindowSum() {
        let directory = NSTemporaryDirectory() + "SqliteWalScan-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { let _ = try? FileManager.default.removeItem(atPath: directory) }
        let path = directory + "/db_sqlite-wal"
        //                       window 1      window 2   window 3 (short)
        self.writeFakeWal(path: path, pages: [1, 1, 2, 2, 3, 1, 5, 5, 9, 9])
        let scan = SqliteWalWriteAccounting.pageScan(walPath: path, frameSize: 24 + 4096, firstFrame: 0, frameCount: 10, subWindowFrames: 4)
        XCTAssertEqual(scan?.pages, [1, 2, 3, 5, 9])
        // [1,1,2,2] -> 2, [3,1,5,5] -> 3, [9,9] -> 1
        XCTAssertEqual(scan?.subWindowDistinctSum, 6)
        // The segment starts after the frames already backfilled.
        let tail = SqliteWalWriteAccounting.pageScan(walPath: path, frameSize: 24 + 4096, firstFrame: 6, frameCount: 4, subWindowFrames: 4)
        XCTAssertEqual(tail?.pages, [5, 9])
        XCTAssertEqual(tail?.subWindowDistinctSum, 2)
        XCTAssertNil(SqliteWalWriteAccounting.pageScan(walPath: path + "-missing", frameSize: 24 + 4096, firstFrame: 0, frameCount: 3, subWindowFrames: 4))
        XCTAssertEqual(SqliteWalWriteAccounting.distinctPages(walPath: path, frameSize: 24 + 4096, firstFrame: 0, frameCount: 10), 5)
    }

    // MARK: the ledger

    private func counterDelta(_ before: [String: Int64], _ name: String) -> Int64 {
        return (DiskWriteAccounting.shared.snapshot().counters[name] ?? 0) - (before[name] ?? 0)
    }

    /// A synthetic WAL generation per checkpoint, with known page sets: the 2x and 3x counters equal the unions
    /// computed here independently, and the byte total is untouched by the estimates.
    func testCheckpointsAtTheThresholdFeedExactUnionCountersAndLeaveBytesAlone() {
        let directory = NSTemporaryDirectory() + "SqliteWalLedger-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: directory + "/diag", withIntermediateDirectories: true)
        defer { let _ = try? FileManager.default.removeItem(atPath: directory) }
        let databasePath = directory + "/diag/db_sqlite"
        let accounting = SqliteWalWriteAccounting(databasePath: databasePath, handle: nil)
        let prefix = "wal.ckpt.\(DiskWriteCategory.databaseName(path: directory + "/diag"))."
        let beforeCounters = DiskWriteAccounting.shared.snapshot().counters
        let bytesBefore = DiskWriteAccounting.shared.bytesWritten(accounting.checkpointCategory)

        var generator = SystemRandomNumberGenerator()
        var segments: [[UInt32]] = []
        for _ in 0 ..< 9 {
            segments.append((0 ..< 40).map { _ in UInt32.random(in: 1 ... 60, using: &generator) })
        }
        for segment in segments {
            self.writeFakeWal(path: databasePath + "-wal", pages: segment)
            // The WAL restarted: the next generation is shorter than the last one at its first commit.
            accounting.committed(walFrames: 1)
            accounting.committed(walFrames: Int32(segment.count))
            accounting.checkpointed(backfilledFrames: Int32(segment.count), walFrames: Int32(segment.count), checkpointMicroseconds: 1500, resultCode: 0, idle: false)
        }
        let sets = segments.map { Set($0) }
        let expectedPages = sets.reduce(0) { $0 + $1.count }
        XCTAssertEqual(self.counterDelta(beforeCounters, prefix + "n"), 9)
        XCTAssertEqual(self.counterDelta(beforeCounters, prefix + "pages"), Int64(expectedPages))
        XCTAssertEqual(self.counterDelta(beforeCounters, prefix + "frames"), 9 * 40)
        XCTAssertEqual(DiskWriteAccounting.shared.bytesWritten(accounting.checkpointCategory) - bytesBefore, Int64(expectedPages * 4096), "the byte total counts the actual pages only")
        XCTAssertEqual(self.counterDelta(beforeCounters, prefix + "us"), 9 * 1500)

        // 2x: pairs (2,1), (4,3), (6,5), (8,7); the ninth is alone.
        var union2 = 0
        var base2 = 0
        for i in stride(from: 1, to: 8, by: 2) {
            union2 += sets[i].union(sets[i - 1]).count
            base2 += sets[i].count + sets[i - 1].count
        }
        XCTAssertEqual(self.counterDelta(beforeCounters, prefix + "pagesAt2x"), Int64(union2))
        XCTAssertEqual(self.counterDelta(beforeCounters, prefix + "basePages2x"), Int64(base2))
        XCTAssertEqual(self.counterDelta(beforeCounters, prefix + "n2x"), 4)

        // 3x: triples (3,2,1), (6,5,4), (9,8,7).
        var union3 = 0
        var base3 = 0
        for i in stride(from: 2, to: 9, by: 3) {
            union3 += sets[i].union(sets[i - 1]).union(sets[i - 2]).count
            base3 += sets[i].count + sets[i - 1].count + sets[i - 2].count
        }
        XCTAssertEqual(self.counterDelta(beforeCounters, prefix + "pagesAt3x"), Int64(union3))
        XCTAssertEqual(self.counterDelta(beforeCounters, prefix + "basePages3x"), Int64(base3))
        XCTAssertEqual(self.counterDelta(beforeCounters, prefix + "n3x"), 3)
        XCTAssertEqual(self.counterDelta(beforeCounters, prefix + "brokenGroups"), 0)
        XCTAssertEqual(self.counterDelta(beforeCounters, prefix + "partial"), 0)
        XCTAssertLessThanOrEqual(union2, base2)
        XCTAssertLessThanOrEqual(union3, base3)
    }

    /// The 1000-frame predictor is the sum over sub-windows, against the actual pages of the same checkpoints.
    func testTheSubWindowPredictorHasItsOwnBaseline() {
        let directory = NSTemporaryDirectory() + "SqliteWalSub-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: directory + "/diag", withIntermediateDirectories: true)
        defer { let _ = try? FileManager.default.removeItem(atPath: directory) }
        let databasePath = directory + "/diag/db_sqlite"
        let accounting = SqliteWalWriteAccounting(databasePath: databasePath, handle: nil)
        accounting.subWindowFrames = 4
        let prefix = "wal.ckpt.\(DiskWriteCategory.databaseName(path: directory + "/diag"))."
        let before = DiskWriteAccounting.shared.snapshot().counters
        self.writeFakeWal(path: databasePath + "-wal", pages: [1, 1, 2, 2, 3, 1, 5, 5, 9, 9])
        accounting.committed(walFrames: 10)
        accounting.checkpointed(backfilledFrames: 10, walFrames: 10, checkpointMicroseconds: 10, resultCode: 0, idle: false)
        XCTAssertEqual(self.counterDelta(before, prefix + "pages"), 5)
        XCTAssertEqual(self.counterDelta(before, prefix + "pagesAt1k"), 6)
        XCTAssertEqual(self.counterDelta(before, prefix + "basePages1k"), 5)
    }

    /// A partial checkpoint, one an extension ran (the WAL restarted before this connection's checkpoint covered it)
    /// and an unreadable WAL end the group: no estimate spans them.
    func testPartialAndForeignCheckpointsBreakTheGroup() {
        let directory = NSTemporaryDirectory() + "SqliteWalBreak-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: directory + "/diag", withIntermediateDirectories: true)
        defer { let _ = try? FileManager.default.removeItem(atPath: directory) }
        let databasePath = directory + "/diag/db_sqlite"
        let accounting = SqliteWalWriteAccounting(databasePath: databasePath, handle: nil)
        let prefix = "wal.ckpt.\(DiskWriteCategory.databaseName(path: directory + "/diag"))."
        let before = DiskWriteAccounting.shared.snapshot().counters

        // Checkpoint 1 is complete.
        self.writeFakeWal(path: databasePath + "-wal", pages: [1, 2, 3, 4])
        accounting.committed(walFrames: 4)
        accounting.checkpointed(backfilledFrames: 4, walFrames: 4, checkpointMicroseconds: 10, resultCode: 0, idle: false)
        // The next generation grows, then an extension checkpoints it all and restarts the WAL before we do.
        accounting.committed(walFrames: 1)
        XCTAssertEqual(self.counterDelta(before, prefix + "brokenGroups"), 0, "a normal restart after our own full checkpoint: not broken")
        accounting.committed(walFrames: 3)
        accounting.committed(walFrames: 2)
        XCTAssertEqual(self.counterDelta(before, prefix + "brokenGroups"), 1, "restart with frames we never backfilled")

        // Next checkpoint is the first of a new group: no 2x estimate.
        self.writeFakeWal(path: databasePath + "-wal", pages: [4, 5])
        accounting.checkpointed(backfilledFrames: 2, walFrames: 2, checkpointMicroseconds: 10, resultCode: 0, idle: false)
        XCTAssertEqual(self.counterDelta(before, prefix + "n2x"), 0)

        // Partial: pnCkpt < pnLog.
        self.writeFakeWal(path: databasePath + "-wal", pages: [4, 5, 6, 7])
        accounting.committed(walFrames: 4)
        accounting.checkpointed(backfilledFrames: 3, walFrames: 4, checkpointMicroseconds: 10, resultCode: 0, idle: false)
        XCTAssertEqual(self.counterDelta(before, prefix + "partial"), 1)
        XCTAssertEqual(self.counterDelta(before, prefix + "brokenGroups"), 2, "the partial checkpoint ended a group that had one recorded checkpoint")
        XCTAssertEqual(self.counterDelta(before, prefix + "n2x"), 0)
        XCTAssertEqual(self.counterDelta(before, prefix + "overT"), 0)
    }

    func testOverThresholdAndCommitTimings() {
        let directory = NSTemporaryDirectory() + "SqliteWalTimes-" + UUID().uuidString
        let accounting = SqliteWalWriteAccounting(databasePath: directory + "/diag/db_sqlite", handle: nil)
        let name = DiskWriteCategory.databaseName(path: directory + "/diag")
        let before = DiskWriteAccounting.shared.snapshot().counters

        // An ordinary commit and the commit that restarts the WAL.
        accounting.committed(walFrames: 3000)
        accounting.commitFinished(microseconds: 2000)
        accounting.committed(walFrames: 3005)
        accounting.commitFinished(microseconds: 3000)
        accounting.checkpointed(backfilledFrames: 3005, walFrames: 3005, checkpointMicroseconds: 1, resultCode: 0, idle: false)
        accounting.committed(walFrames: 4)
        accounting.commitFinished(microseconds: 30000)
        // A read-only transaction does not run the hook and is not a commit of this ledger.
        accounting.commitFinished(microseconds: 50)

        XCTAssertEqual(self.counterDelta(before, "wal.commit.\(name).n"), 2)
        XCTAssertEqual(self.counterDelta(before, "wal.commit.\(name).us"), 5000)
        XCTAssertEqual(self.counterDelta(before, "wal.restartCommit.\(name).n"), 1)
        XCTAssertEqual(self.counterDelta(before, "wal.restartCommit.\(name).us"), 30000)
        XCTAssertEqual(self.counterDelta(before, "wal.restartCommit.\(name).lt32ms"), 1)

        accounting.committed(walFrames: 3700)
        accounting.checkpointed(backfilledFrames: 3500, walFrames: 3700, checkpointMicroseconds: 1, resultCode: 0, idle: false)
        XCTAssertEqual(self.counterDelta(before, "wal.ckpt.\(name).overT"), 1, "more than the threshold plus 500 frames in the WAL")
    }

    func testTheOpenTimeIsKeptAgainstTheWalFramesAtOpen() {
        let name = "SqliteWalOpen-" + UUID().uuidString + "/open"
        let before = DiskWriteAccounting.shared.snapshot().counters
        SqliteWalWriteAccounting.recordOpen(databaseName: name, walFrames: 2500, microseconds: 7000)
        XCTAssertEqual(self.counterDelta(before, "wal.open.\(name).n"), 1)
        XCTAssertEqual(self.counterDelta(before, "wal.open.\(name).us"), 7000)
        XCTAssertEqual(self.counterDelta(before, "wal.open.\(name).frames"), 2500)
        XCTAssertEqual(self.counterDelta(before, "wal.open.\(name).f2000to2999.n"), 1)
        XCTAssertEqual(self.counterDelta(before, "wal.open.\(name).f2000to2999.us"), 7000)
    }
}
