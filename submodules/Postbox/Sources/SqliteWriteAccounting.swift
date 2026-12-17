import Foundation
import sqlcipher
import DiskWriteAccounting

/// Counts what one SQLite connection makes the database write (DiskWriteAccounting): WAL frames appended by commits
/// (`sqlite.wal.<db>`) and frames copied into the database file by the checkpoints the WAL hook runs
/// (`sqlite.checkpoint.<db>`). Driven from `sqlite3_wal_hook`, which SQLite calls after every commit with the WAL's
/// current length in frames, so it costs nothing per statement. The WAL is shared with the app extensions, so frames
/// they appended between two of this connection's commits are counted here too; a WAL that was restarted in between
/// counts from its new start. The frames found at the connection's first commit were written before it opened (the
/// previous process counted them) and are not added to the byte totals.
///
/// SQLite reports a checkpoint's result as the WAL's total backfilled frames, not the frames that checkpoint copied.
/// While another connection reads (an extension), the WAL cannot restart and every commit past the autocheckpoint
/// threshold checkpoints again, so only the growth of that total is looked at. A checkpoint writes the newest copy of
/// each page once, however many of the new frames carry that page, so the bytes counted are the distinct page numbers
/// in the frames backfilled since the previous checkpoint (read from the frame headers of the `-wal` file, which a
/// PASSIVE checkpoint leaves in place until the next write restarts it) times the page size. If the file cannot be
/// read, the frame count is the upper bound that is counted.
///
/// Diagnostic (r1215, no behaviour change): the same page scan keeps the page set of each checkpoint and
/// `SqliteWalCheckpointEstimator` turns the last three into what a checkpoint at 2x and 3x the threshold would have
/// copied, next to the checkpoint and restart-commit timings and the recovery time at open (`wal.*` counters, one log
/// line per checkpoint). All of it runs on the Postbox queue.
final class SqliteWalWriteAccounting {
    let walCategory: String
    let checkpointCategory: String
    let frameSize: Int
    private let walPath: String
    private var lastFrames: Int32 = 0
    private var lastBackfilledFrames: Int32 = 0
    /// Int64: it accumulates the frames of every commit outside a transaction until taken, and `Int32 +=` traps.
    private var lastCommitAppendedFrames: Int64 = 0
    private var hasCommitted = false
    /// When set, the WAL hook only marks a threshold checkpoint as due (`isCheckpointDue`) instead of running it inside
    /// the COMMIT that crossed the threshold; the owner runs it right after (`SqliteValueBox.runDueCheckpoint`).
    var defersThresholdCheckpoint = false
    private(set) var isCheckpointDue = false
    /// A single commit, or a single checkpoint, that writes at least this many bytes gets a notice for the log.
    static let defaultLargeWriteBytes = 16 * 1024 * 1024
    /// Counter (`<prefix><db>`, in frames) for the frames a connection found in the WAL at its first commit.
    static let recoveredFramesCounterPrefix = "sqlite.walRecoveredFrames."
    private let largeWriteBytes: Int
    let databaseName: String
    /// Frames per sub-window of the 1000-frame predictor (tests shrink it).
    var subWindowFrames = 1000
    let checkpointThreshold: Int32
    private let estimator: SqliteWalCheckpointEstimator
    private let checkpointCounterPrefix: String
    /// Counter keys of the commit timings, built once (a commit is hot; no string is made per commit).
    private struct CommitCounterKeys {
        let count: String
        let microseconds: String
        let buckets: [String]

        init(prefix: String) {
            self.count = prefix + "n"
            self.microseconds = prefix + "us"
            self.buckets = SqliteWalDiagnosticBuckets.latencyNames.map { prefix + $0 }
        }
    }
    private let commitKeys: CommitCounterKeys
    private let restartCommitKeys: CommitCounterKeys
    /// The clock of the diagnostic timings (tests replace it).
    var nowNanoseconds: () -> UInt64 = walDiagnosticNowNanoseconds
    /// The partial and no-op checkpoint log lines are limited to one per this many nanoseconds; the rest are counted.
    static let quietLogIntervalNanoseconds: UInt64 = 60 * 1_000_000_000
    private var lastQuietLogAt: UInt64?
    private var suppressedQuietLogs = 0
    /// State of the COMMIT in progress, for the commit timings: the hook ran (the transaction wrote), the WAL
    /// restarted in it, and the checkpoint time spent inside it (inline threshold checkpoint) that is not the commit's.
    private var commitHookRan = false
    private var commitRestartedWal = false
    private var checkpointMicrosInCommit = 0

    init(databasePath: String, handle: OpaquePointer?, largeWriteBytes: Int = SqliteWalWriteAccounting.defaultLargeWriteBytes, thresholdFrames: Int = Int(SqliteValueBox.walAutocheckpointFrames)) {
        let name = DiskWriteCategory.databaseName(path: (databasePath as NSString).deletingLastPathComponent)
        self.databaseName = name
        self.checkpointCounterPrefix = "wal.ckpt.\(name)."
        self.commitKeys = CommitCounterKeys(prefix: "wal.commit.\(name).")
        self.restartCommitKeys = CommitCounterKeys(prefix: "wal.restartCommit.\(name).")
        self.checkpointThreshold = Int32(clamping: thresholdFrames)
        self.estimator = SqliteWalCheckpointEstimator(thresholdFrames: thresholdFrames)
        self.largeWriteBytes = largeWriteBytes
        self.walCategory = DiskWriteCategory.sqliteWal(database: name)
        self.checkpointCategory = DiskWriteCategory.sqliteCheckpoint(database: name)
        self.walPath = databasePath + "-wal"
        var pageSize = 4096
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(handle, "PRAGMA page_size", -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW {
            pageSize = Int(sqlite3_column_int64(statement, 0))
        }
        sqlite3_finalize(statement)
        // Each WAL frame is a 24-byte header and one page.
        self.frameSize = 24 + max(512, pageSize)
    }

    private static func megabytes(_ bytes: Int) -> String {
        return String(format: "%.1f MB", Double(bytes) / 1048576.0)
    }

    /// Returns a line for the log when this commit made the WAL grow by `largeWriteBytes` or more, or when the WAL
    /// already held that much at this connection's first commit (written before it opened, such as by the previous
    /// process: the first commit then keeps all of it out of the byte totals, because the connection cannot tell
    /// whose frames they are; the few frames of the first commit itself are lost to the count).
    @discardableResult
    func committed(walFrames: Int32) -> String? {
        let isFirstCommit = !self.hasCommitted
        self.hasCommitted = true
        self.commitHookRan = true
        self.commitRestartedWal = false
        self.checkpointMicrosInCommit = 0
        let appended = walFrames >= self.lastFrames ? walFrames - self.lastFrames : walFrames
        if walFrames < self.lastFrames {
            self.commitRestartedWal = true
            if self.lastBackfilledFrames < self.lastFrames {
                // The WAL restarted although this connection's checkpoints did not cover its frames: another
                // process (the notification extension) checkpointed them. No estimate may span that.
                self.breakGroup()
            }
            // The WAL restarted: its backfilled frames count from zero again.
            self.lastBackfilledFrames = 0
        }
        self.lastFrames = walFrames
        // Frames found at the first commit were written before this connection (the previous process, an extension):
        // they are accounted as written, but not attributed to the transaction that happened to commit first.
        self.lastCommitAppendedFrames = self.lastCommitAppendedFrames &+ (isFirstCommit ? 0 : Int64(appended))
        if appended > 0 {
            if isFirstCommit {
                // Frames already in the WAL were counted by the process that wrote them: counting them again made
                // every cold launch look like a write of up to a whole WAL (cache-storage "11.5 MB (1 writes)" 12 s
                // after launch). They are kept apart as a counter (frames), outside the byte totals.
                DiskWriteAccounting.shared.addCounter(SqliteWalWriteAccounting.recoveredFramesCounterPrefix + self.databaseName, value: Int64(appended))
            } else {
                DiskWriteAccounting.shared.add(self.walCategory, bytes: Int(appended) * self.frameSize)
            }
        }
        let appendedBytes = Int(appended) * self.frameSize
        if appendedBytes < self.largeWriteBytes {
            return nil
        }
        if isFirstCommit {
            return "SQLite \(self.databaseName): the WAL held \(appended) frames (\(SqliteWalWriteAccounting.megabytes(appendedBytes))) at this connection's first commit; they were written before it opened (the previous process or an extension) and are not counted as written now"
        }
        // Another process (an extension) writing to the same WAL between two of our commits is counted here too.
        return "SQLite \(self.databaseName): the WAL grew by \(appended) frames (\(SqliteWalWriteAccounting.megabytes(appendedBytes))) at one commit (another process's writes in between count too), the WAL is now \(walFrames) frames"
    }

    func markCheckpointDue() {
        self.isCheckpointDue = true
    }

    /// True once after `markCheckpointDue`.
    func takeCheckpointDue() -> Bool {
        let due = self.isCheckpointDue
        self.isCheckpointDue = false
        return due
    }

    /// The frames the commits since the last call appended (several commits outside a transaction add up), once: a second call without a commit in between gives 0. Called on the
    /// connection's queue right after `COMMIT`, which is where the WAL hook ran.
    func takeLastCommitAppendedFrames() -> Int {
        let frames = Int(self.lastCommitAppendedFrames)
        self.lastCommitAppendedFrames = 0
        return frames
    }

    private func breakGroup() {
        if self.estimator.breakGroup() {
            DiskWriteAccounting.shared.addCounter(self.checkpointCounterPrefix + "brokenGroups")
        }
    }

    /// Called on the connection's queue right before `COMMIT`: the WAL hook may have run since the last one (a write
    /// outside a transaction, a deferred checkpoint), so what it left must not be taken for this commit's.
    func commitWillStart() {
        self.commitHookRan = false
        self.commitRestartedWal = false
        self.checkpointMicrosInCommit = 0
    }

    /// Called on the connection's queue right after `COMMIT` returned, with how long it took. Only commits that
    /// wrote (the WAL hook ran) are timed; the commit that restarted the WAL, which pays the third full fsync (the
    /// WAL header), is kept apart from the others, and a threshold checkpoint run inside the commit is taken out.
    func commitFinished(microseconds: Int) {
        let ran = self.commitHookRan
        let restarted = self.commitRestartedWal
        let checkpointMicros = self.checkpointMicrosInCommit
        self.commitHookRan = false
        self.commitRestartedWal = false
        self.checkpointMicrosInCommit = 0
        if !ran {
            return
        }
        let us = max(0, microseconds - checkpointMicros)
        let keys = restarted ? self.restartCommitKeys : self.commitKeys
        let accounting = DiskWriteAccounting.shared
        accounting.addCounter(keys.count)
        accounting.addCounter(keys.microseconds, value: Int64(us))
        accounting.addCounter(keys.buckets[SqliteWalDiagnosticBuckets.latencyIndex(microseconds: us)])
        if restarted {
            postboxLog("WAL restart commit \(self.databaseName): ms=\(String(format: "%.1f", Double(us) / 1000.0))")
        }
    }

    /// The time of the first read of a database (where SQLite recovers the `-shm` from the WAL) against the frames
    /// the WAL held at open (`mxFrame` of the `-shm`, nil when unreadable): the price of recovery. The connection is
    /// not set up yet at that point, hence static. Logged only when it is slow or there was something to recover (the
    /// notification extension opens a connection per push, and an empty open is the common case).
    static func recordOpen(databaseName: String, walFrames: Int?, microseconds: Int) {
        let accounting = DiskWriteAccounting.shared
        let prefix = "wal.open.\(databaseName)."
        let bucket = prefix + SqliteWalDiagnosticBuckets.openFrames(walFrames) + "."
        accounting.addCounter(prefix + "n")
        accounting.addCounter(prefix + "us", value: Int64(microseconds))
        if let walFrames {
            accounting.addCounter(prefix + "frames", value: Int64(walFrames))
        }
        accounting.addCounter(bucket + "n")
        accounting.addCounter(bucket + "us", value: Int64(microseconds))
        if microseconds >= 50_000 || (walFrames ?? 0) > 0 {
            postboxLog("WAL open \(databaseName): frames=\(walFrames.map { String($0) } ?? "?") ms=\(String(format: "%.1f", Double(microseconds) / 1000.0))")
        }
    }

    /// Partial and no-op checkpoints can come in bursts (a reader holds the WAL and every commit past the threshold
    /// checkpoints again): one log line per minute, the rest counted (`logSuppressed`, and `suppressed=` on the next line).
    private func quietLogAllowed() -> Int? {
        let now = self.nowNanoseconds()
        if let last = self.lastQuietLogAt, now >= last, now - last < SqliteWalWriteAccounting.quietLogIntervalNanoseconds {
            self.suppressedQuietLogs += 1
            DiskWriteAccounting.shared.addCounter(self.checkpointCounterPrefix + "logSuppressed")
            return nil
        }
        self.lastQuietLogAt = now
        let suppressed = self.suppressedQuietLogs
        self.suppressedQuietLogs = 0
        return suppressed
    }

    /// `backfilledFrames`: the WAL's total backfilled frames after a checkpoint (`sqlite3_wal_checkpoint_v2`'s
    /// `pnCkpt`). The other arguments only feed the diagnostic: `walFrames` is its `pnLog` (0 when unknown),
    /// `checkpointMicroseconds` the time of the call, `deferred` that the owner ran it as its own task after the
    /// commit that crossed the threshold (not inside that COMMIT).
    @discardableResult
    func checkpointed(backfilledFrames: Int32, walFrames: Int32 = 0, checkpointMicroseconds: Int = 0, resultCode: Int32 = 0, deferred: Bool = false) -> String? {
        let restartedUnseen = backfilledFrames < self.lastBackfilledFrames
        let firstFrame = backfilledFrames >= self.lastBackfilledFrames ? self.lastBackfilledFrames : 0
        let copied = backfilledFrames - firstFrame
        self.lastBackfilledFrames = max(0, backfilledFrames)
        let accounting = DiskWriteAccounting.shared
        self.checkpointMicrosInCommit += checkpointMicroseconds
        if copied <= 0 {
            accounting.addCounter(self.checkpointCounterPrefix + "noop")
            if resultCode != 0, let suppressed = self.quietLogAllowed() {
                postboxLog("WAL ckpt \(self.databaseName): rc=\(resultCode) log=\(walFrames) ckpt=\(backfilledFrames) frames=0 deferred=\(deferred ? 1 : 0) suppressed=\(suppressed)")
            }
            return nil
        }
        let pageSize = self.frameSize - SqliteWalWriteAccounting.frameHeaderSize
        let scanStart = self.nowNanoseconds()
        let scan = SqliteWalWriteAccounting.pageScan(walPath: self.walPath, frameSize: self.frameSize, firstFrame: Int(firstFrame), frameCount: Int(copied), subWindowFrames: self.subWindowFrames)
        let scanMicros = Int((self.nowNanoseconds() - scanStart) / 1000)
        self.checkpointMicrosInCommit += scanMicros
        let pages = scan?.pages.count ?? Int(copied)
        accounting.add(self.checkpointCategory, bytes: pages * pageSize)

        let partial = walFrames > 0 && backfilledFrames < walFrames
        let prefix = self.checkpointCounterPrefix
        accounting.addCounter(prefix + "n")
        accounting.addCounter(prefix + "frames", value: Int64(copied))
        accounting.addCounter(prefix + "pages", value: Int64(pages))
        accounting.addCounter(prefix + "us", value: Int64(checkpointMicroseconds))
        accounting.addCounter(prefix + "scanUs", value: Int64(scanMicros))
        accounting.addCounter(prefix + SqliteWalDiagnosticBuckets.latency(microseconds: checkpointMicroseconds))
        if partial {
            accounting.addCounter(prefix + "partial")
        }
        if Int64(walFrames) > Int64(self.checkpointThreshold) + 500 {
            // The WAL was more than 500 frames past the threshold when it was checkpointed: a long transaction, or a
            // reader (an extension) that delayed the checkpoint. It does not say the WAL could not restart.
            accounting.addCounter(prefix + "walPastT500")
        }

        var estimate: SqliteWalCheckpointEstimate?
        if let scan, !partial, !restartedUnseen {
            var saltBroke = false
            let recorded = self.estimator.record(pages: scan.pages, frames: Int(copied), subWindowDistinctSum: scan.subWindowDistinctSum, salt: scan.salt, didBreak: &saltBroke)
            if saltBroke {
                accounting.addCounter(prefix + "brokenGroups")
            }
            estimate = recorded
            accounting.addCounter(prefix + "pagesAt1k", value: Int64(recorded.pagesAt1k))
            accounting.addCounter(prefix + "basePages1k", value: Int64(recorded.pages))
            if let window = recorded.closed2x {
                accounting.addCounter(prefix + "n2x")
                accounting.addCounter(prefix + "pagesAt2x", value: Int64(window.union))
                accounting.addCounter(prefix + "basePages2x", value: Int64(window.base))
            }
            if let window = recorded.closed3x {
                accounting.addCounter(prefix + "n3x")
                accounting.addCounter(prefix + "pagesAt3x", value: Int64(window.union))
                accounting.addCounter(prefix + "basePages3x", value: Int64(window.base))
            }
        } else {
            self.breakGroup()
        }

        func window(_ window: SqliteWalCheckpointEstimate.Window?) -> String {
            if let window {
                return "\(window.union)/\(window.base)"
            }
            return "-"
        }
        // A partial checkpoint repeats while a reader holds the WAL: those lines are limited.
        let suppressed: Int? = partial ? self.quietLogAllowed() : 0
        if let suppressed {
            postboxLog("WAL ckpt \(self.databaseName): rc=\(resultCode) log=\(walFrames) ckpt=\(backfilledFrames) frames=\(copied) pages=\(pages) u1k=\(estimate.map { String($0.pagesAt1k) } ?? "-") w2x=\(window(estimate?.closed2x)) w3x=\(window(estimate?.closed3x)) grp=\(estimate?.groupIndex ?? 0) partial=\(partial ? 1 : 0) ms=\(String(format: "%.1f", Double(checkpointMicroseconds) / 1000.0)) scanMs=\(String(format: "%.1f", Double(scanMicros) / 1000.0)) deferred=\(deferred ? 1 : 0) suppressed=\(suppressed)")
        }

        if pages * pageSize >= self.largeWriteBytes {
            return "SQLite \(self.databaseName): a checkpoint copied \(pages) pages (\(SqliteWalWriteAccounting.megabytes(pages * pageSize))) from \(copied) WAL frames into the database file"
        }
        return nil
    }

    private static let walHeaderSize = 32
    private static let frameHeaderSize = 24

    /// The distinct page numbers in `frameCount` frames of the WAL file after the first `firstFrame` ones, and the sum
    /// of the distinct counts of each `subWindowFrames`-frame window of them (what checkpoints of that many frames
    /// would have copied), and the WAL header's salt-1, or nil when the file cannot be read. A frame starts with its
    /// page number as a big-endian 32-bit integer. One 4-byte `pread` per frame and one for the header salt.
    static func pageScan(walPath: String, frameSize: Int, firstFrame: Int, frameCount: Int, subWindowFrames: Int) -> (pages: Set<UInt32>, subWindowDistinctSum: Int, salt: UInt32?)? {
        let descriptor = open(walPath, O_RDONLY)
        if descriptor < 0 {
            return nil
        }
        defer {
            close(descriptor)
        }
        let window = max(1, subWindowFrames)
        // salt-1 of the WAL header (bytes 16 to 19, big-endian): SQLite adds one at every restart of the WAL.
        var saltBytes = [UInt8](repeating: 0, count: 4)
        var salt: UInt32?
        if pread(descriptor, &saltBytes, 4, 16) == 4 {
            salt = UInt32(saltBytes[0]) << 24 | UInt32(saltBytes[1]) << 16 | UInt32(saltBytes[2]) << 8 | UInt32(saltBytes[3])
        }
        var pages = Set<UInt32>()
        pages.reserveCapacity(min(frameCount, 4096))
        var windowPages = Set<UInt32>()
        var windowSum = 0
        var bytes = [UInt8](repeating: 0, count: 4)
        for index in firstFrame ..< firstFrame + frameCount {
            let offset = off_t(SqliteWalWriteAccounting.walHeaderSize + index * frameSize)
            if pread(descriptor, &bytes, 4, offset) != 4 {
                return nil
            }
            let page = UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
            pages.insert(page)
            windowPages.insert(page)
            if (index - firstFrame + 1) % window == 0 {
                windowSum += windowPages.count
                windowPages.removeAll(keepingCapacity: true)
            }
        }
        windowSum += windowPages.count
        return (pages, windowSum, salt)
    }

    /// The number of distinct page numbers in `frameCount` frames of the WAL file after the first `firstFrame` ones,
    /// or nil when the file cannot be read.
    static func distinctPages(walPath: String, frameSize: Int, firstFrame: Int, frameCount: Int) -> Int? {
        return SqliteWalWriteAccounting.pageScan(walPath: walPath, frameSize: frameSize, firstFrame: firstFrame, frameCount: frameCount, subWindowFrames: Int.max / 2)?.pages.count
    }
}
