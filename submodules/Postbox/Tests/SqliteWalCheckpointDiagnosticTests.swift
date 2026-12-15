import Foundation
import XCTest
import DiskWriteAccounting
@testable import Postbox

/// The WAL checkpoint diagnostic (r1215 REPORT-wal-checkpoint.md, section 4): what a checkpoint at twice and three
/// times the threshold would copy is the union of the page sets of the last two or three checkpoints. Nothing here
/// changes the checkpoint behaviour.
final class SqliteWalCheckpointDiagnosticTests: XCTestCase {
    // MARK: the estimator

    private func record(_ estimator: SqliteWalCheckpointEstimator, _ pages: Set<UInt32>, frames: Int, salt: UInt32? = 0) -> SqliteWalCheckpointEstimate {
        var broke = false
        return estimator.record(pages: pages, frames: frames, subWindowDistinctSum: pages.count, salt: salt, didBreak: &broke)
    }

    func testTheScheduleIsSimulatedOverSegmentsOfAnyLength() {
        // T = 3000: the 2x window closes at 6000 frames, the 3x window at 9000.
        let estimator = SqliteWalCheckpointEstimator(thresholdFrames: 3000)
        let big = Set((0 ..< 5000).map { UInt32($0) })
        let first = self.record(estimator, big, frames: 20000)
        XCTAssertEqual(first.closed2x, SqliteWalCheckpointEstimate.Window(union: 5000, base: 5000, segments: 1, frames: 20000), "a segment of 2T or more closes the window alone")
        XCTAssertEqual(first.closed3x, SqliteWalCheckpointEstimate.Window(union: 5000, base: 5000, segments: 1, frames: 20000))
        XCTAssertEqual(estimator.heldPages, 0, "nothing is kept after a window closed")

        let second = self.record(estimator, [1, 2, 3], frames: 3000)
        XCTAssertNil(second.closed2x, "3000 of 6000 frames")
        XCTAssertNil(second.closed3x)
        let third = self.record(estimator, [3, 4], frames: 3000)
        XCTAssertEqual(third.closed2x, SqliteWalCheckpointEstimate.Window(union: 4, base: 5, segments: 2, frames: 6000), "{1,2,3} and {3,4} reach 6000 frames")
        XCTAssertNil(third.closed3x, "6000 of 9000 frames")
        XCTAssertEqual(estimator.heldPages, 4, "only the 3x window is still open")
        let fourth = self.record(estimator, [9], frames: 3000)
        XCTAssertNil(fourth.closed2x)
        XCTAssertEqual(fourth.closed3x, SqliteWalCheckpointEstimate.Window(union: 5, base: 6, segments: 3, frames: 9000))
    }

    func testShortSegmentsNeedMoreOfThemToCloseAWindow() {
        let estimator = SqliteWalCheckpointEstimator(thresholdFrames: 3000)
        var closed2x = 0
        // 1500-frame segments: four of them make one 2x window (6000 frames).
        for i in 0 ..< 8 {
            let estimate = self.record(estimator, [UInt32(i), 100], frames: 1500)
            if let window = estimate.closed2x {
                closed2x += 1
                XCTAssertEqual(window.segments, 4)
                XCTAssertEqual(window.union, 5, "four own pages and page 100")
                XCTAssertEqual(window.base, 8)
            }
        }
        XCTAssertEqual(closed2x, 2)
    }

    func testAWalGenerationWeDidNotSeeBreaksTheGroup() {
        let estimator = SqliteWalCheckpointEstimator(thresholdFrames: 10)
        var broke = false
        let _ = estimator.record(pages: [1, 2], frames: 5, subWindowDistinctSum: 2, salt: 7, didBreak: &broke)
        XCTAssertFalse(broke)
        // The same generation again, and the next one (the WAL restarted once): both are a stream we saw whole.
        let _ = estimator.record(pages: [2, 3], frames: 3, subWindowDistinctSum: 2, salt: 7, didBreak: &broke)
        XCTAssertFalse(broke)
        let _ = estimator.record(pages: [3, 4], frames: 2, subWindowDistinctSum: 2, salt: 8, didBreak: &broke)
        XCTAssertFalse(broke)
        XCTAssertFalse(estimator.isEmpty)
        // Salt 8 to 10: the generation 9 was checkpointed and restarted by someone else.
        let after = estimator.record(pages: [9], frames: 5, subWindowDistinctSum: 1, salt: 10, didBreak: &broke)
        XCTAssertTrue(broke, "a window was open")
        XCTAssertEqual(after.groupIndex, 1)
        XCTAssertNil(after.closed2x, "the pages before the jump are not unioned (5 frames of 20 only)")
    }

    func testABrokenGroupStartsOverAndSpansNothing() {
        let estimator = SqliteWalCheckpointEstimator(thresholdFrames: 100)
        XCTAssertFalse(estimator.breakGroup(), "nothing recorded: not a broken group")
        let _ = self.record(estimator, [1, 2], frames: 10)
        let _ = self.record(estimator, [2, 3], frames: 10)
        XCTAssertTrue(estimator.breakGroup())
        XCTAssertTrue(estimator.isEmpty)
        XCTAssertEqual(estimator.heldPages, 0)
        let afterBreak = self.record(estimator, [7, 8], frames: 10)
        XCTAssertEqual(afterBreak.groupIndex, 1)
        XCTAssertNil(afterBreak.closed2x, "the checkpoints before the break are not unioned")
    }

    func testTheEstimatorHoldsOnlyTheOpenWindows() {
        let estimator = SqliteWalCheckpointEstimator(thresholdFrames: 3000)
        for i in 0 ..< 50 {
            let _ = self.record(estimator, Set((0 ..< 2000).map { UInt32(i * 2000 + $0) }), frames: 2000)
            // The 2x window is open below 6000 frames, the 3x one below 9000: at most 2 * 2000 + 4 * 2000 pages.
            XCTAssertLessThanOrEqual(estimator.heldPages, 12000)
        }
    }

    // MARK: the wal-index header

    private func walIndexHeaderBytes(mxFrame: UInt32, rawPageSize: UInt16, isInit: UInt8 = 1) -> [UInt8] {
        var copy = [UInt8](repeating: 0, count: 48)
        func put32(_ value: UInt32, _ offset: Int) {
            withUnsafeBytes(of: value) { for i in 0 ..< 4 { copy[offset + i] = $0[i] } }
        }
        put32(3007000, 0)
        copy[12] = isInit
        withUnsafeBytes(of: rawPageSize) { copy[14] = $0[0]; copy[15] = $0[1] }
        put32(mxFrame, 16)
        return copy + copy
    }

    func testTheFramesAtOpenComeFromTheWalIndexHeader() {
        let header = SqliteWalIndexHeader.parse(self.walIndexHeaderBytes(mxFrame: 2750, rawPageSize: 4096))
        XCTAssertEqual(header, SqliteWalIndexHeader(mxFrame: 2750, pageSize: 4096))
        XCTAssertEqual(SqliteWalIndexHeader.parse(self.walIndexHeaderBytes(mxFrame: 0, rawPageSize: 1))?.pageSize, 65536, "szPage 1 means 64 KB")
        XCTAssertEqual(SqliteWalIndexHeader.parse(self.walIndexHeaderBytes(mxFrame: 9, rawPageSize: 8192))?.pageSize, 8192)
        XCTAssertNil(SqliteWalIndexHeader.parse(self.walIndexHeaderBytes(mxFrame: 5, rawPageSize: 4096, isInit: 0)), "not initialised")
        var torn = self.walIndexHeaderBytes(mxFrame: 5, rawPageSize: 4096)
        torn[48 + 16] = 99
        XCTAssertNil(SqliteWalIndexHeader.parse(torn), "the two copies disagree: a writer is in the middle of an update")
        XCTAssertNil(SqliteWalIndexHeader.parse([UInt8](repeating: 0, count: 10)))

        let directory = NSTemporaryDirectory() + "SqliteWalShm-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { let _ = try? FileManager.default.removeItem(atPath: directory) }
        FileManager.default.createFile(atPath: directory + "/db_sqlite-shm", contents: Data(self.walIndexHeaderBytes(mxFrame: 1234, rawPageSize: 4096) + [UInt8](repeating: 0, count: 32768)))
        XCTAssertEqual(SqliteWalIndexHeader.read(shmPath: directory + "/db_sqlite-shm")?.mxFrame, 1234)
        XCTAssertNil(SqliteWalIndexHeader.read(shmPath: directory + "/missing-shm"))
    }

    // MARK: the page scan

    private func writeFakeWal(path: String, pages: [UInt32], pageSize: Int = 4096, salt: UInt32 = 0) {
        var data = Data(count: 32)
        data[16] = UInt8((salt >> 24) & 0xff)
        data[17] = UInt8((salt >> 16) & 0xff)
        data[18] = UInt8((salt >> 8) & 0xff)
        data[19] = UInt8(salt & 0xff)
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
        XCTAssertEqual(scan?.salt, 0)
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
        let accounting = SqliteWalWriteAccounting(databasePath: databasePath, handle: nil, thresholdFrames: 40)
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
            accounting.checkpointed(backfilledFrames: Int32(segment.count), walFrames: Int32(segment.count), checkpointMicroseconds: 1500, resultCode: 0, deferred: false)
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
        accounting.checkpointed(backfilledFrames: 10, walFrames: 10, checkpointMicroseconds: 10, resultCode: 0, deferred: false)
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
        accounting.checkpointed(backfilledFrames: 4, walFrames: 4, checkpointMicroseconds: 10, resultCode: 0, deferred: false)
        // The next generation grows, then an extension checkpoints it all and restarts the WAL before we do.
        accounting.committed(walFrames: 1)
        XCTAssertEqual(self.counterDelta(before, prefix + "brokenGroups"), 0, "a normal restart after our own full checkpoint: not broken")
        accounting.committed(walFrames: 3)
        accounting.committed(walFrames: 2)
        XCTAssertEqual(self.counterDelta(before, prefix + "brokenGroups"), 1, "restart with frames we never backfilled")

        // Next checkpoint is the first of a new group: no 2x estimate.
        self.writeFakeWal(path: databasePath + "-wal", pages: [4, 5])
        accounting.checkpointed(backfilledFrames: 2, walFrames: 2, checkpointMicroseconds: 10, resultCode: 0, deferred: false)
        XCTAssertEqual(self.counterDelta(before, prefix + "n2x"), 0)

        // Partial: pnCkpt < pnLog.
        self.writeFakeWal(path: databasePath + "-wal", pages: [4, 5, 6, 7])
        accounting.committed(walFrames: 4)
        accounting.checkpointed(backfilledFrames: 3, walFrames: 4, checkpointMicroseconds: 10, resultCode: 0, deferred: false)
        XCTAssertEqual(self.counterDelta(before, prefix + "partial"), 1)
        XCTAssertEqual(self.counterDelta(before, prefix + "brokenGroups"), 2, "the partial checkpoint ended a group that had one recorded checkpoint")
        XCTAssertEqual(self.counterDelta(before, prefix + "n2x"), 0)
        XCTAssertEqual(self.counterDelta(before, prefix + "walPastT500"), 0)
    }

    private func makeAccounting(_ tag: String, thresholdFrames: Int = 3000) -> (accounting: SqliteWalWriteAccounting, databasePath: String, directory: String, prefix: String, name: String) {
        let directory = NSTemporaryDirectory() + tag + "-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: directory + "/diag", withIntermediateDirectories: true)
        let databasePath = directory + "/diag/db_sqlite"
        let accounting = SqliteWalWriteAccounting(databasePath: databasePath, handle: nil, thresholdFrames: thresholdFrames)
        accounting.nowNanoseconds = { 0 }
        let name = DiskWriteCategory.databaseName(path: directory + "/diag")
        return (accounting, databasePath, directory, "wal.ckpt.\(name).", name)
    }

    func testCommitTimingsAndTheWalLength() {
        let (accounting, _, directory, _, name) = self.makeAccounting("SqliteWalTimes")
        defer { let _ = try? FileManager.default.removeItem(atPath: directory) }
        let before = DiskWriteAccounting.shared.snapshot().counters

        // An ordinary commit and the commit that restarts the WAL.
        accounting.committed(walFrames: 3000)
        accounting.commitFinished(microseconds: 2000)
        accounting.committed(walFrames: 3005)
        accounting.commitFinished(microseconds: 3000)
        accounting.checkpointed(backfilledFrames: 3005, walFrames: 3005, checkpointMicroseconds: 1, resultCode: 0, deferred: false)
        accounting.committed(walFrames: 4)
        accounting.commitFinished(microseconds: 30000)
        // A read-only transaction does not run the hook and is not a commit of this ledger.
        accounting.commitFinished(microseconds: 50)

        XCTAssertEqual(self.counterDelta(before, "wal.commit.\(name).n"), 2)
        XCTAssertEqual(self.counterDelta(before, "wal.commit.\(name).us"), 5000)
        XCTAssertEqual(self.counterDelta(before, "wal.commit.\(name).lt4ms"), 2)
        XCTAssertEqual(self.counterDelta(before, "wal.restartCommit.\(name).n"), 1)
        XCTAssertEqual(self.counterDelta(before, "wal.restartCommit.\(name).us"), 30000)
        XCTAssertEqual(self.counterDelta(before, "wal.restartCommit.\(name).lt32ms"), 1)

        accounting.committed(walFrames: 3700)
        accounting.checkpointed(backfilledFrames: 3500, walFrames: 3700, checkpointMicroseconds: 1, resultCode: 0, deferred: false)
        XCTAssertEqual(self.counterDelta(before, "wal.ckpt.\(name).walPastT500"), 1, "more than the threshold plus 500 frames in the WAL")
    }

    /// The hook also runs for a write outside a transaction (and a deferred checkpoint runs outside a commit): what it
    /// left behind is not the next COMMIT's.
    func testTheHookFlagsAreClearedRightBeforeACommit() {
        let (accounting, _, directory, _, name) = self.makeAccounting("SqliteWalFlags")
        defer { let _ = try? FileManager.default.removeItem(atPath: directory) }
        let before = DiskWriteAccounting.shared.snapshot().counters
        accounting.committed(walFrames: 10)
        accounting.committed(walFrames: 3)
        accounting.commitWillStart()
        accounting.commitFinished(microseconds: 500)
        XCTAssertEqual(self.counterDelta(before, "wal.commit.\(name).n"), 0)
        XCTAssertEqual(self.counterDelta(before, "wal.restartCommit.\(name).n"), 0)
    }

    /// A checkpoint run inside the COMMIT (the inline threshold checkpoint) and its page scan are not the commit's.
    func testTheCheckpointTimeInsideACommitIsTakenOut() {
        let (accounting, databasePath, directory, _, name) = self.makeAccounting("SqliteWalSubtract")
        defer { let _ = try? FileManager.default.removeItem(atPath: directory) }
        let before = DiskWriteAccounting.shared.snapshot().counters
        accounting.commitWillStart()
        accounting.committed(walFrames: 3000)
        self.writeFakeWal(path: databasePath + "-wal", pages: Array(repeating: 1, count: 3000))
        // The scan takes 0.5 ms on this clock, the checkpoint call 4 ms; the whole COMMIT 10 ms.
        var ticks: [UInt64] = [0, 500_000]
        accounting.nowNanoseconds = { ticks.isEmpty ? 500_000 : ticks.removeFirst() }
        accounting.checkpointed(backfilledFrames: 3000, walFrames: 3000, checkpointMicroseconds: 4000, resultCode: 0, deferred: false)
        accounting.commitFinished(microseconds: 10000)
        XCTAssertEqual(self.counterDelta(before, "wal.commit.\(name).us"), 10000 - 4000 - 500)
    }

    func testTheCheckpointOfAnUnseenRestartAndAnUnreadableWalBreakTheGroup() {
        let (accounting, databasePath, directory, prefix, _) = self.makeAccounting("SqliteWalUnseen", thresholdFrames: 10)
        defer { let _ = try? FileManager.default.removeItem(atPath: directory) }
        let before = DiskWriteAccounting.shared.snapshot().counters

        self.writeFakeWal(path: databasePath + "-wal", pages: Array(repeating: 1, count: 10))
        accounting.committed(walFrames: 10)
        accounting.checkpointed(backfilledFrames: 10, walFrames: 10, checkpointMicroseconds: 1, resultCode: 0, deferred: false)
        XCTAssertEqual(self.counterDelta(before, prefix + "pagesAt1k"), 1)

        // The checkpoint reports fewer backfilled frames than the last one: the WAL restarted without our seeing it
        // (restartedUnseen). Its pages are counted for the bytes but not recorded for the estimate.
        self.writeFakeWal(path: databasePath + "-wal", pages: [5, 6, 7])
        accounting.checkpointed(backfilledFrames: 3, walFrames: 3, checkpointMicroseconds: 1, resultCode: 0, deferred: false)
        XCTAssertEqual(self.counterDelta(before, prefix + "pages"), 1 + 3)
        XCTAssertEqual(self.counterDelta(before, prefix + "pagesAt1k"), 1, "not recorded in the estimate")
        XCTAssertEqual(self.counterDelta(before, prefix + "brokenGroups"), 1)

        // A fresh group, then a WAL that cannot be read.
        self.writeFakeWal(path: databasePath + "-wal", pages: Array(repeating: 2, count: 10))
        accounting.committed(walFrames: 10)
        accounting.checkpointed(backfilledFrames: 10, walFrames: 10, checkpointMicroseconds: 1, resultCode: 0, deferred: false)
        XCTAssertEqual(self.counterDelta(before, prefix + "pagesAt1k"), 2)
        let _ = try? FileManager.default.removeItem(atPath: databasePath + "-wal")
        accounting.committed(walFrames: 1)
        accounting.committed(walFrames: 12)
        accounting.checkpointed(backfilledFrames: 12, walFrames: 12, checkpointMicroseconds: 1, resultCode: 0, deferred: false)
        XCTAssertEqual(self.counterDelta(before, prefix + "pagesAt1k"), 2, "an unreadable WAL records nothing")
        XCTAssertEqual(self.counterDelta(before, prefix + "pages"), 1 + 3 + 1 + 12, "the frame count is the upper bound that is counted")
        XCTAssertEqual(self.counterDelta(before, prefix + "brokenGroups"), 2)
    }

    func testAWalGenerationSkippedBetweenCheckpointsBreaksTheGroupThroughTheSalt() {
        let (accounting, databasePath, directory, prefix, _) = self.makeAccounting("SqliteWalSalt", thresholdFrames: 5)
        defer { let _ = try? FileManager.default.removeItem(atPath: directory) }
        let before = DiskWriteAccounting.shared.snapshot().counters
        // Salt 1, 2: consecutive generations, as after a normal restart; each checkpoint is 5 frames = T.
        for salt in [UInt32(1), 2] {
            self.writeFakeWal(path: databasePath + "-wal", pages: [1, 2, 3, 4, 5], salt: salt)
            accounting.committed(walFrames: 1)
            accounting.committed(walFrames: 5)
            accounting.checkpointed(backfilledFrames: 5, walFrames: 5, checkpointMicroseconds: 1, resultCode: 0, deferred: false)
        }
        XCTAssertEqual(self.counterDelta(before, prefix + "n2x"), 1)
        XCTAssertEqual(self.counterDelta(before, prefix + "brokenGroups"), 0)
        // Salt 3 is the next generation; salt 5 skips generation 4, which came and went in the extension (its
        // checkpoint covered the frames, so the frame counts alone show a normal restart).
        for salt in [UInt32(3), 5] {
            self.writeFakeWal(path: databasePath + "-wal", pages: [1, 2, 3, 4, 5], salt: salt)
            accounting.committed(walFrames: 1)
            accounting.committed(walFrames: 5)
            accounting.checkpointed(backfilledFrames: 5, walFrames: 5, checkpointMicroseconds: 1, resultCode: 0, deferred: false)
        }
        XCTAssertEqual(self.counterDelta(before, prefix + "brokenGroups"), 1, "salt 3 to 5")
    }

    /// The simulated schedule through the ledger: segments of 20000, 3000 and 3000 frames at T = 3000.
    func testSegmentLengthsDecideWhereTheSimulatedWindowsClose() {
        let (accounting, databasePath, directory, prefix, _) = self.makeAccounting("SqliteWalLengths")
        defer { let _ = try? FileManager.default.removeItem(atPath: directory) }
        let before = DiskWriteAccounting.shared.snapshot().counters
        let segments: [[UInt32]] = [
            (0 ..< 20000).map { UInt32($0 % 700) },
            (0 ..< 3000).map { UInt32(10000 + $0 % 50) },
            (0 ..< 3000).map { UInt32(10025 + $0 % 50) },
        ]
        for (index, segment) in segments.enumerated() {
            self.writeFakeWal(path: databasePath + "-wal", pages: segment, salt: UInt32(index))
            accounting.committed(walFrames: 1)
            accounting.committed(walFrames: Int32(segment.count))
            accounting.checkpointed(backfilledFrames: Int32(segment.count), walFrames: Int32(segment.count), checkpointMicroseconds: 1, resultCode: 0, deferred: false)
        }
        // 2x: the 20000-frame segment alone (700 pages), then 3000 + 3000 frames (50 + 50 pages, union 75).
        XCTAssertEqual(self.counterDelta(before, prefix + "n2x"), 2)
        XCTAssertEqual(self.counterDelta(before, prefix + "pagesAt2x"), 700 + 75)
        XCTAssertEqual(self.counterDelta(before, prefix + "basePages2x"), 700 + 100)
        // 3x: the first segment alone; the 6000 frames after it are still short of 9000.
        XCTAssertEqual(self.counterDelta(before, prefix + "n3x"), 1)
        XCTAssertEqual(self.counterDelta(before, prefix + "pagesAt3x"), 700)
    }

    func testPartialAndNoOpCheckpointLogLinesAreLimitedAndCounted() {
        let (accounting, databasePath, directory, prefix, _) = self.makeAccounting("SqliteWalQuiet")
        defer { let _ = try? FileManager.default.removeItem(atPath: directory) }
        let before = DiskWriteAccounting.shared.snapshot().counters
        var now: UInt64 = 1_000_000_000
        accounting.nowNanoseconds = { now }
        self.writeFakeWal(path: databasePath + "-wal", pages: Array(repeating: 1, count: 20))
        // The first of a burst is logged, the next nine inside the minute are only counted.
        for i in 0 ..< 10 {
            now += 1_000_000_000
            accounting.committed(walFrames: Int32(20))
            accounting.checkpointed(backfilledFrames: Int32(2 + i), walFrames: 20, checkpointMicroseconds: 1, resultCode: 0, deferred: false)
        }
        XCTAssertEqual(self.counterDelta(before, prefix + "partial"), 10, "every one is counted")
        XCTAssertEqual(self.counterDelta(before, prefix + "logSuppressed"), 9)
        // A no-op with an error code after the minute is logged again; inside it, counted.
        now += 61_000_000_000
        accounting.checkpointed(backfilledFrames: 11, walFrames: 20, checkpointMicroseconds: 1, resultCode: 5, deferred: true)
        XCTAssertEqual(self.counterDelta(before, prefix + "logSuppressed"), 9)
        accounting.checkpointed(backfilledFrames: 11, walFrames: 20, checkpointMicroseconds: 1, resultCode: 5, deferred: true)
        XCTAssertEqual(self.counterDelta(before, prefix + "logSuppressed"), 10)
        XCTAssertEqual(self.counterDelta(before, prefix + "noop"), 2)
    }

    func testTheOpenTimeIsKeptAgainstTheWalFramesAtOpen() {
        let name = "SqliteWalOpen-" + UUID().uuidString + "/open"
        let before = DiskWriteAccounting.shared.snapshot().counters
        SqliteWalWriteAccounting.recordOpen(databaseName: name, walFrames: 2500, microseconds: 7000)
        SqliteWalWriteAccounting.recordOpen(databaseName: name, walFrames: nil, microseconds: 100)
        XCTAssertEqual(self.counterDelta(before, "wal.open.\(name).n"), 2)
        XCTAssertEqual(self.counterDelta(before, "wal.open.\(name).us"), 7100)
        XCTAssertEqual(self.counterDelta(before, "wal.open.\(name).funknown.n"), 1)
        XCTAssertEqual(self.counterDelta(before, "wal.open.\(name).frames"), 2500)
        XCTAssertEqual(self.counterDelta(before, "wal.open.\(name).f2000to2999.n"), 1)
        XCTAssertEqual(self.counterDelta(before, "wal.open.\(name).f2000to2999.us"), 7000)
    }
}
