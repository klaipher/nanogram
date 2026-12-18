import Foundation
import os
import sqlcipher
import SwiftSignalKit
import DiskWriteAccounting

private struct SqliteValueBoxTable {
    let table: ValueBoxTable
    let hasPrimaryKey: Bool
}

let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
let SQLITE_PREPARE_PERSISTENT: UInt32 = 1

private var valueBoxStrictErrorHandling: Bool = false

/// When enabled, BEGIN/COMMIT and statement failures crash the process (after flushing
/// logs) instead of being silently ignored in release builds. Intended for short-lived
/// extension processes (the notification service): continuing past a failed BEGIN under
/// cross-process lock contention produces non-atomic writes and a non-advancing account
/// state that livelocks the difference polling loop, while a crash safely falls back to
/// system push handling and self-heals on the next notification. Must be set before any
/// database is opened; never enable in the main app.
public func setValueBoxStrictErrorHandling(_ value: Bool) {
    valueBoxStrictErrorHandling = value
}

/// `mayTrap` is false for a disposable database (`SqliteValueBox.isDisposable`): the failure is
/// only logged, even under strict error handling.
private func checkTransactionResult(_ resultCode: Bool, database: Database, operation: String, mayTrap: Bool = true) {
    if !resultCode {
        let errorMessage: String
        if let error = sqlite3_errmsg(database.handle), let str = NSString(utf8String: error) {
            errorMessage = str as String
        } else {
            errorMessage = "unknown error"
        }
        postboxLog("SqliteValueBox: \(operation) failed: \(errorMessage)")
        if !mayTrap {
            return
        }
        if valueBoxStrictErrorHandling {
            postboxLogSync()
            preconditionFailure("SqliteValueBox: \(operation) failed: \(errorMessage)")
        }
    }
    assert(resultCode)
}

private func checkTableKey(_ table: ValueBoxTable, _ key: ValueBoxKey) {
    switch table.keyType {
        case .binary:
            break
        case .int64:
            precondition(key.length == 8)
    }
}

struct SqlitePreparedStatement {
    let statement: OpaquePointer?
    
    func bind(_ index: Int, data: UnsafeRawPointer, length: Int) {
        sqlite3_bind_blob(statement, Int32(index), data, Int32(length), SQLITE_TRANSIENT)
    }
    
    func bindText(_ index: Int, data: UnsafeRawPointer, length: Int) {
        sqlite3_bind_text(statement, Int32(index), data.assumingMemoryBound(to: Int8.self), Int32(length), SQLITE_TRANSIENT)
    }
    
    func bind(_ index: Int, number: Int64) {
        sqlite3_bind_int64(statement, Int32(index), number)
    }
    
    func bindNull(_ index: Int) {
        sqlite3_bind_null(statement, Int32(index))
    }
    
    func bind(_ index: Int, number: Int32) {
        sqlite3_bind_int(statement, Int32(index), number)
    }
    
    func reset() {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
    }
    
    func step(handle: OpaquePointer?, _ initial: Bool = false, pathToRemoveOnError: String?, mayTrap: Bool = true) -> Bool {
        let res = sqlite3_step(statement)
        if res != SQLITE_ROW && res != SQLITE_DONE {
            self.handleStepError(res, handle: handle, pathToRemoveOnError: pathToRemoveOnError, mayTrap: mayTrap)
        }
        return res == SQLITE_ROW
    }

    enum FullTextStepResult {
        case row
        case done
        case corruptIndex
        /// Any other error, already handled as `step` handles it.
        case failed
    }

    /// `step` for a statement on an FTS5 table. On the owning connection, damage inside the FTS5
    /// index (SQLITE_CORRUPT_VTAB) returns `.corruptIndex` so the index can be rebuilt; every
    /// other error, plain SQLITE_CORRUPT included, takes the same path as `step`.
    func stepFullText(handle: OpaquePointer?, pathToRemoveOnError: String?, mayTrap: Bool = true) -> FullTextStepResult {
        let res = sqlite3_step(statement)
        if res == SQLITE_ROW {
            return .row
        }
        if res == SQLITE_DONE {
            return .done
        }
        if pathToRemoveOnError != nil && isRebuildableFullTextCorruption(resultCode: res, extendedResultCode: sqlite3_extended_errcode(handle)) {
            if let error = sqlite3_errmsg(handle), let str = NSString(utf8String: error) {
                postboxLog("SQL error \(res): \(str) on step, full-text index is corrupt")
            } else {
                postboxLog("SQL error \(res) on step, full-text index is corrupt")
            }
            return .corruptIndex
        }
        self.handleStepError(res, handle: handle, pathToRemoveOnError: pathToRemoveOnError, mayTrap: mayTrap)
        return .failed
    }

    /// A corrupt database is deleted when `pathToRemoveOnError` is set. Without `mayTrap` (a
    /// disposable database) nothing traps: the connection keeps running on the deleted file and
    /// the next open starts a new one.
    private func handleStepError(_ res: Int32, handle: OpaquePointer?, pathToRemoveOnError: String?, mayTrap: Bool) {
        let errorString: String
        if let error = sqlite3_errmsg(handle), let str = NSString(utf8String: error) {
            errorString = "SQL error \(res): \(str) on step"
        } else {
            errorString = "SQL error \(res) on step"
        }
        postboxLog(errorString)

        if res == SQLITE_CORRUPT {
            if let path = pathToRemoveOnError {
                postboxLog("Corrupted DB at step, dropping")
                SqliteValueBox.removeDatabaseFiles(databasePath: path)
                if !mayTrap {
                    return
                }
                postboxLogSync()
                preconditionFailure()
            }
        }

        if mayTrap && valueBoxStrictErrorHandling {
            postboxLogSync()
            preconditionFailure(errorString)
        }
    }

    struct SqlError: Error {
        var code: Int32
    }
    
    func tryStep(handle: OpaquePointer?, _ initial: Bool = false, pathToRemoveOnError: String?, mayTrap: Bool = true) -> Result<Void, SqlError> {
        let res = sqlite3_step(statement)
        if res != SQLITE_ROW && res != SQLITE_DONE {
            if let error = sqlite3_errmsg(handle), let str = NSString(utf8String: error) {
                postboxLog("SQL error \(res): \(str) on step")
            } else {
                postboxLog("SQL error \(res) on step")
            }
            
            if res == SQLITE_CORRUPT {
                if let path = pathToRemoveOnError {
                    postboxLog("Corrupted DB at step, dropping")
                    SqliteValueBox.removeDatabaseFiles(databasePath: path)
                    if mayTrap {
                        postboxLogSync()
                        preconditionFailure()
                    }
                }
            }
        }
        if res == SQLITE_ROW || res == SQLITE_DONE {
            return .success(Void())
        } else {
            return .failure(SqlError(code: res))
        }
    }
    
    func int32At(_ index: Int) -> Int32 {
        return sqlite3_column_int(statement, Int32(index))
    }
    
    func int64At(_ index: Int) -> Int64 {
        return sqlite3_column_int64(statement, Int32(index))
    }
    
    func valueAt(_ index: Int) -> ReadBuffer {
        let valueLength = sqlite3_column_bytes(statement, Int32(index))
        let valueData = sqlite3_column_blob(statement, Int32(index))
        
        let valueMemory = malloc(Int(valueLength))!
        memcpy(valueMemory, valueData, Int(valueLength))
        return ReadBuffer(memory: valueMemory, length: Int(valueLength), freeWhenDone: true)
    }
    
    func stringAt(_ index: Int) -> String? {
        let valueLength = sqlite3_column_bytes(statement, Int32(index))
        if let valueData = sqlite3_column_blob(statement, Int32(index)) {
            return StrictUTF8String.decode(raw: valueData, count: Int(valueLength))
        } else {
            return nil
        }
    }
    
    func keyAt(_ index: Int) -> ValueBoxKey {
        let valueLength = sqlite3_column_bytes(statement, Int32(index))
        let valueData = sqlite3_column_blob(statement, Int32(index))
        
        let key = ValueBoxKey(length: Int(valueLength))
        memcpy(key.memory, valueData, Int(valueLength))
        return key
    }
    
    func int64KeyAt(_ index: Int) -> ValueBoxKey {
        let value = sqlite3_column_int64(statement, Int32(index))
        
        let key = ValueBoxKey(length: 8)
        key.setInt64(0, value: value)
        return key
    }
    
    func int64KeyValueAt(_ index: Int) -> Int64 {
        return sqlite3_column_int64(statement, Int32(index))
    }
    
    func destroy() {
        sqlite3_finalize(statement)
    }
}

/// Result codes that mean the database could not be reached right now: a lock held by
/// another process (the notification service extension shares this file with the app), an
/// I/O or resource failure. They are not a verdict about the file's content, so they must
/// never be read as "encrypted" or "wrong key", which is the reading that deletes the
/// database. Compared on the primary code so extended codes such as
/// `SQLITE_IOERR_SHORT_READ` match as well.
func isTransientSqliteResultCode(_ code: Int32) -> Bool {
    switch code & 0xff {
    case SQLITE_BUSY, SQLITE_LOCKED, SQLITE_IOERR, SQLITE_CANTOPEN, SQLITE_PROTOCOL, SQLITE_NOMEM, SQLITE_FULL, SQLITE_INTERRUPT:
        return true
    default:
        return false
    }
}

/// Whether a failed prepare, or a failed CREATE TABLE, with this result code is explained by the state of the device
/// (a full disk, an I/O error, a lock held elsewhere, memory pressure, a database file that was moved or removed under
/// the connection) and not by the statement or the file's content. The statement is then skipped, like a disposable
/// database's: a read finds nothing, a write is dropped, and the next one tries again (13.2 202611152047 trapped in
/// `prepareStatement` on the table of a CREATE that had failed).
func isSkippablePrepareFailureCode(_ code: Int32) -> Bool {
    return isTransientSqliteResultCode(code) || code & 0xff == SQLITE_READONLY
}

/// Whether a failed `sqlite3_open_v2` with this errno counts toward the open-failure valve.
/// EPERM (and, to be safe, EACCES) is what data protection returns while the device is
/// locked (a background launch before the first unlock), and the resource errnos clear on
/// their own; deleting the file fixes none of them, so they must never advance the valve.
/// Nothing in the sandbox breaks a file's permission bits, so excluding EACCES gives up no
/// real recovery. Anything else (EISDIR, EIO, an unknown errno) may be a problem with the
/// file itself.
func shouldCountOpenFailure(systemErrno: Int32) -> Bool {
    switch systemErrno {
    case EPERM, EACCES, EMFILE, ENFILE, ENOMEM, ENOSPC, EAGAIN, EINTR:
        return false
    default:
        return true
    }
}

/// The subset of transient results that a second attempt can actually clear: another
/// connection holds the file. Disk-full, out-of-memory, cannot-open and I/O failures are
/// transient in the sense of "not a verdict about the content", but nothing changes about
/// them within one open, so retrying only delays the failure.
func isLockContentionSqliteResultCode(_ code: Int32) -> Bool {
    switch code & 0xff {
    case SQLITE_BUSY, SQLITE_LOCKED, SQLITE_PROTOCOL:
        return true
    default:
        return false
    }
}

/// FTS5 reports damage inside its own index as SQLITE_CORRUPT_VTAB, which a rebuild from the
/// content table repairs. Plain SQLITE_CORRUPT, even from an FTS shadow table's B-tree, is
/// damage to the file itself and is not rebuildable.
func isRebuildableFullTextCorruption(resultCode: Int32, extendedResultCode: Int32) -> Bool {
    return resultCode & 0xff == SQLITE_CORRUPT && extendedResultCode == (SQLITE_CORRUPT | (1 << 8))
}

private let walCheckpointLog = OSLog(subsystem: "org.telegram.Postbox", category: .pointsOfInterest)

/// What a PASSIVE checkpoint reported (`sqlite3_wal_checkpoint_v2`'s result code, `pnLog` and `pnCkpt`) and how long
/// the call took; the diagnostic in `SqliteWalWriteAccounting` reads it, nothing else does.
private struct WalCheckpointOutcome {
    var resultCode: Int32
    var walFrames: Int32
    var checkpointedFrames: Int32
    var microseconds: Int
}

/// A PASSIVE checkpoint: copies what it can without waiting for readers or writers (no busy
/// handler), so it is bounded by the WAL size. checkpoint_fullfsync still applies.
@discardableResult
private func passiveWalCheckpoint(_ handle: OpaquePointer?, schema: UnsafePointer<CChar>?, idle: Bool) -> WalCheckpointOutcome {
    let signpostId = OSSignpostID(log: walCheckpointLog)
    os_signpost(.begin, log: walCheckpointLog, name: "WAL checkpoint", signpostID: signpostId, "idle %d", idle ? Int32(1) : Int32(0))
    var walFrames: Int32 = 0
    var checkpointedFrames: Int32 = 0
    let start = walDiagnosticNowNanoseconds()
    let result = sqlite3_wal_checkpoint_v2(handle, schema, SQLITE_CHECKPOINT_PASSIVE, &walFrames, &checkpointedFrames)
    let microseconds = Int((walDiagnosticNowNanoseconds() - start) / 1000)
    os_signpost(.end, log: walCheckpointLog, name: "WAL checkpoint", signpostID: signpostId, "result %d, %d of %d frames", result, checkpointedFrames, walFrames)
    return WalCheckpointOutcome(resultCode: result, walFrames: max(0, walFrames), checkpointedFrames: max(0, checkpointedFrames), microseconds: microseconds)
}

/// A commit or checkpoint that wrote a lot (see `SqliteWalWriteAccounting`) is logged at once and flushed: the
/// process may be suspended or killed right after, and the per-call-site summary only comes up to ten minutes later.
private func logLargeWrite(_ notice: String?) {
    guard let notice else {
        return
    }
    postboxLog(notice)
    postboxLogSync()
}

private struct TablePairKey: Hashable {
    let table1: Int32
    let table2: Int32
}

/// Thread-safe way to call `sqlite3_interrupt` on a value box's connection while its maintenance (VACUUM) runs.
/// The connection is confined to its queue, so while maintenance runs nothing else can be executing on it, and an
/// interrupt never hits an ordinary transaction. A no-op in every other state.
public final class SqliteInterruptGate {
    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var isMaintenanceRunning = false
    
    public init() {
    }
    
    func setHandle(_ handle: OpaquePointer?) {
        self.lock.lock()
        self.handle = handle
        self.lock.unlock()
    }
    
    func setMaintenanceRunning(_ value: Bool) {
        self.lock.lock()
        self.isMaintenanceRunning = value
        self.lock.unlock()
    }
    
    /// Makes the running maintenance statement stop with SQLITE_INTERRUPT (VACUUM rolls back and returns false).
    public func interrupt() {
        self.lock.lock()
        if self.isMaintenanceRunning, let handle = self.handle {
            sqlite3_interrupt(handle)
        }
        self.lock.unlock()
    }
}

public final class SqliteValueBox: ValueBox {
    private let lock = NSRecursiveLock()
    
    fileprivate let basePath: String
    private let isTemporary: Bool
    private let isReadOnly: Bool
    private let useCaches: Bool
    private let inMemory: Bool
    private let encryptionParameters: ValueBoxEncryptionParameters?
    var sessionRows: KeychainTable.Protection?
    /// Page cache size for this connection; nil keeps the default (32 pages without caches).
    private let cacheSizePages: Int?
    private let databasePath: String
    /// Whether this connection may delete the database to recover from an error. Folded from
    /// the caller's request and the connection kind: only the owning read-write connection
    /// (the main app) may do so. A read-only or temporary connection (widget, Siri, the
    /// notification extension) runs in another process against the app's live file.
    let removeDatabaseOnError: Bool
    /// The database is a cache its owner can rebuild (MediaBox's file indexes, a scratch table),
    /// so no failure of it may trap. An open that fails, or whose setup cannot be written,
    /// returns nil for the caller to handle. A statement that cannot be prepared is skipped and
    /// logged: reads find nothing, writes are dropped. A table whose creation failed is not
    /// recorded, so a later write creates it once the database is reachable again.
    public let isDisposable: Bool
    private var mayTrap: Bool {
        return !self.isDisposable
    }
    private var database: Database! {
        willSet {
            // The old connection may be closed as soon as it is released; nobody may interrupt a closed handle.
            self.interruptGate.setHandle(nil)
        }
        didSet {
            self.interruptGate.setHandle(self.database?.handle)
        }
    }
    
    /// Lets another thread stop the maintenance statement that is running on this connection. It holds no
    /// reference to the value box, which must be released on its own queue.
    public let interruptGate = SqliteInterruptGate()
    /// The current connection's write counter (also the WAL hook's context); the idle checkpoint reports to it too.
    private var walWriteAccounting: SqliteWalWriteAccounting?

    /// Bytes of one WAL frame (header and page); 0 before the connection is set up.
    var walFrameSize: Int {
        return self.walWriteAccounting?.frameSize ?? 0
    }

    /// WAL frames the last commit on this connection appended (0 for a read-only transaction), once.
    func takeLastCommitAppendedFrames() -> Int {
        return self.walWriteAccounting?.takeLastCommitAppendedFrames() ?? 0
    }

    /// Removes the database together with its `-wal` and `-shm`, never `db_sqlite` alone.
    /// Another process may still hold the WAL/shm pair open; a connection created at this
    /// path afterwards would then share that process's `-shm` (the dead-man lock stops SQLite
    /// from truncating it) while writing to a different WAL file, i.e. one wal-index over two
    /// WAL files, which reads back as SQLITE_CORRUPT and repeats the deletion.
    /// The open-failure valve. A failed `sqlite3_open_v2` says nothing about the file's
    /// content, so the owner does not delete on the first failure: a locked device or an
    /// exhausted descriptor table would otherwise wipe the account. It does record the
    /// failure, and after this many consecutive counted failures it gives up on the file so
    /// a database that has become unopenable does not lock the user out forever. One
    /// successful open resets the count.
    static let openFailureWipeThreshold = 3

    /// How long a statement waits for another connection's lock before it fails with
    /// SQLITE_BUSY. Tests shorten it to simulate a database that stays locked.
    nonisolated(unsafe) static var busyTimeoutMilliseconds: Int32 = 5 * 1000
    nonisolated(unsafe) static var openRetryBusyTimeoutMilliseconds: Int32 = 1000

    /// WAL frames after which a commit checkpoints. SQLite's default, and upstream's, is 1000 (about 4 MB).
    /// A checkpoint copies the newest version of each page in the WAL into the database file once, so the pages
    /// that most commits touch again (the transaction-state counter, the chat-list and peer-state pages, the
    /// busy history leaves) are copied once per checkpoint, not once per commit: a longer WAL copies them fewer
    /// times per day, and runs the checkpoint's three full fsyncs less often (the WAL before the copy, the database
    /// after it, and the WAL header when the WAL restarts, which the next commit pays). 6000 frames (about 25 MB) is six
    /// times the window (3000 until 2026-12-17; the device's own estimate over 43 checkpoints said a doubled window copies
    /// 14.5% fewer pages, a tripled one 23.7% fewer: `w2x`/`w3x` in the "WAL ckpt" lines). The app and its extensions share the WAL and all use this value: an extension with a
    /// lower one would take over the checkpoints (three full fsyncs each) inside its short time budget.
    ///
    /// Durability is unchanged in kind. The WAL is still `synchronous=NORMAL`: a commit is not synced, the
    /// checkpoint syncs the WAL and then the database (checkpoint_fullfsync). An app crash, a jetsam kill or a
    /// suspension loses nothing, the written WAL belongs to the kernel and recovery replays it at the next open.
    /// Only a power loss or kernel panic can drop commits, and those the ones written since the last checkpoint:
    /// with 1000 frames that was the last ~1000 pages of commits, now the last ~6000 (the database stays
    /// consistent at an earlier commit either way). A WAL that is up to six times longer is also read six
    /// times longer when an unclean exit leaves it to be recovered (about 25 MB, tens of milliseconds:
    /// `SqliteValueBoxConnectionTests.testRecoveringAKilledProcessesWalIsFast`).
    static let walAutocheckpointFrames: Int32 = 6000
    private let checkpointThreshold: Int32
    /// A WAL that grew past this in a burst is cut back to it when it next restarts. About twice
    /// what the autocheckpoint lets it reach, so the steady state is never truncated.
    static let walJournalSizeLimit: Int = 52 * 1024 * 1024

    private static func openFailuresPath(databasePath: String) -> String {
        return databasePath + "-open-failures"
    }

    static func consecutiveOpenFailures(databasePath: String) -> Int {
        guard let text = try? String(contentsOfFile: self.openFailuresPath(databasePath: databasePath), encoding: .utf8) else {
            return 0
        }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    static func clearOpenFailures(databasePath: String) {
        let _ = try? FileManager.default.removeItem(atPath: self.openFailuresPath(databasePath: databasePath))
    }

    /// Records one open failure (if its errno is one deleting could fix) and reports whether
    /// the valve has tripped.
    static func shouldWipeAfterOpenFailure(databasePath: String, systemErrno: Int32) -> Bool {
        guard shouldCountOpenFailure(systemErrno: systemErrno) else {
            return false
        }
        let failures = self.consecutiveOpenFailures(databasePath: databasePath) + 1
        let _ = try? Data(String(failures).utf8).write(to: URL(fileURLWithPath: self.openFailuresPath(databasePath: databasePath)), options: .atomic)
        return failures >= self.openFailureWipeThreshold
    }

    static func removeDatabaseFiles(databasePath: String) {
        for suffix in ["", "-shm", "-wal", "-open-failures"] {
            let _ = try? FileManager.default.removeItem(atPath: databasePath + suffix)
        }
    }

    /// Deletes the database file set and creates a fresh, empty database at `path`, keyed
    /// the same way `openDatabase` keys an existing one. Only the owning connection may
    /// call this; the caller checks `removeDatabaseOnError`.
    private func recreateEncryptedDatabase(path: String, hexKey: String) -> Database {
        precondition(self.removeDatabaseOnError)
        SqliteValueBox.removeDatabaseFiles(databasePath: path)
        let database = Database(path, readOnly: false)!

        var resultCode = database.execute("PRAGMA cipher_plaintext_header_size=32")
        assert(resultCode)
        resultCode = database.execute("PRAGMA cipher_default_plaintext_header_size=32")
        assert(resultCode)
        resultCode = database.execute("PRAGMA key=\"x'\(hexKey)'\"")
        assert(resultCode)
        return database
    }
    private var tables: [Int32: SqliteValueBoxTable] = [:]
    private var fullTextTables: [Int32: ValueBoxFullTextTable] = [:]
    private var getStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var getRowIdStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var rangeKeyAscStatementsLimit: [Int32 : SqlitePreparedStatement] = [:]
    private var rangeKeyAscStatementsNoLimit: [Int32 : SqlitePreparedStatement] = [:]
    private var rangeKeyDescStatementsLimit: [Int32 : SqlitePreparedStatement] = [:]
    private var rangeKeyDescStatementsNoLimit: [Int32 : SqlitePreparedStatement] = [:]
    private var deleteRangeStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var rangeValueAscStatementsLimit: [Int32 : SqlitePreparedStatement] = [:]
    private var rangeValueAscStatementsNoLimit: [Int32 : SqlitePreparedStatement] = [:]
    private var rangeValueDescStatementsLimit: [Int32 : SqlitePreparedStatement] = [:]
    private var rangeValueDescStatementsNoLimit: [Int32 : SqlitePreparedStatement] = [:]
    private var scanStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var scanKeysStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var existsStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var updateStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var insertOrReplacePrimaryKeyStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var insertOrReplaceIndexKeyStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var insertOrIgnorePrimaryKeyStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var insertOrIgnoreIndexKeyStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var deleteStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var copyStatements: [TablePairKey : SqlitePreparedStatement] = [:]
    private var fullTextInsertStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var fullTextDeleteStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var fullTextMatchGlobalStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var fullTextMatchCollectionStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var fullTextMatchCollectionTagsStatements: [Int32 : SqlitePreparedStatement] = [:]
    private var preparedPageCountStatement: SqlitePreparedStatement?
    private var beginStatement: SqlitePreparedStatement?
    private var commitStatement: SqlitePreparedStatement?
    /// FTS tables this connection has rebuilt; one that is corrupt again is left alone.
    private var rebuiltFullTextTables = Set<Int32>()
    
    private var secureDeleteEnabled: Bool = false
    
    private var pageSize: Int?
    
    private let checkpoints = MetaDisposable()
    
    private let queue: Queue
    
    public convenience init?(basePath: String, queue: Queue, isTemporary: Bool, isReadOnly: Bool, useCaches: Bool, removeDatabaseOnError: Bool, encryptionParameters: ValueBoxEncryptionParameters?, cacheSizePages: Int? = nil, upgradeProgress: (Float) -> Void, inMemory: Bool = false, isDisposable: Bool = false) {
        self.init(basePath: basePath, queue: queue, isTemporary: isTemporary, isReadOnly: isReadOnly, useCaches: useCaches, removeDatabaseOnError: removeDatabaseOnError, encryptionParameters: encryptionParameters, cacheSizePages: cacheSizePages, upgradeProgress: upgradeProgress, inMemory: inMemory, isDisposable: isDisposable, checkpointThreshold: SqliteValueBox.walAutocheckpointFrames)
    }

    init?(basePath: String, queue: Queue, isTemporary: Bool, isReadOnly: Bool, useCaches: Bool, removeDatabaseOnError: Bool, encryptionParameters: ValueBoxEncryptionParameters?, cacheSizePages: Int? = nil, upgradeProgress: (Float) -> Void, inMemory: Bool = false, isDisposable: Bool = false, checkpointThreshold: Int32) {
        self.checkpointThreshold = checkpointThreshold
        self.basePath = basePath
        self.isDisposable = isDisposable
        self.isTemporary = isTemporary
        self.isReadOnly = isReadOnly
        self.useCaches = useCaches
        self.removeDatabaseOnError = removeDatabaseOnError && !isReadOnly && !isTemporary
        self.inMemory = inMemory
        self.encryptionParameters = encryptionParameters
        self.cacheSizePages = cacheSizePages
        self.databasePath = basePath + "/db_sqlite"
        self.queue = queue
        if let database = self.openDatabase(encryptionParameters: encryptionParameters, isTemporary: isTemporary, isReadOnly: isReadOnly, upgradeProgress: upgradeProgress) {
            self.database = database
            // Property observers do not run inside the initializer.
            self.interruptGate.setHandle(database.handle)
        } else {
            return nil
        }
    }
    
    deinit {
        precondition(self.queue.isCurrent())
        self.clearStatements()
        checkpoints.dispose()
    }
    
    func internalClose() {
        self.clearStatements()
        self.database = nil
    }
    
    private func openDatabase(encryptionParameters: ValueBoxEncryptionParameters?, isTemporary: Bool, isReadOnly: Bool, upgradeProgress: (Float) -> Void) -> Database? {
        precondition(self.queue.isCurrent())
        
        checkpoints.set(nil)
        lock.lock()
        defer {
            lock.unlock()
        }
        
        let _ = try? FileManager.default.createDirectory(atPath: basePath, withIntermediateDirectories: true, attributes: nil)
        let path = basePath + "/db_sqlite"

        postboxLog("Instance \(self) opening sqlite at \(path)")

        var ownerLock: SqliteValueBoxOwnerLock?
        if self.removeDatabaseOnError && !self.inMemory, let encryptionParameters = encryptionParameters, encryptionParameters.forceEncryptionIfNoSet || encryptionParameters.previous != nil {
            ownerLock = SqliteValueBoxOwnerLock.acquire(databasePath: path, timeout: SqliteValueBox.ownerLockTimeout)
            if ownerLock == nil {
                postboxLog("Opening without the owner lock")
            }
        }
        defer {
            ownerLock?.release()
        }
        
        #if DEBUG
        let exists = FileManager.default.fileExists(atPath: path)
        postboxLog("Opening \(path), exists: \(exists)")
        if exists {
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
                postboxLog("\(path) size: \(data.count)")
            } catch let e {
                postboxLog("Couldn't open database: \(e)")
            }
        }
        let walExists = FileManager.default.fileExists(atPath: path + "-wal")
        postboxLog("Opening \(path)-wal, exists: \(walExists)")
        if walExists {
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: path + "-wal"), options: .mappedIfSafe)
                postboxLog("\(path)-wal size: \(data.count)")
            } catch let e {
                postboxLog("Couldn't open database: \(e)")
            }
        }
        #endif
        
        var database: Database
        switch Database.open(self.inMemory ? ":memory:" : path, readOnly: isReadOnly) {
        case let .success(result):
            database = result
        case let .failure(openError):
            postboxLog("Couldn't open DB: sqlite \(openError.code), errno \(openError.systemErrno)")
            
            if encryptionParameters?.sessionProtection != nil {
                return nil
            }
            if isReadOnly {
                postboxLog("Readonly, exiting")
                return nil
            }
            // A non-owner (an extension) reports no database, as for every other failure it sees: the app may hold
            // the file, or protected data is unavailable. Only the owner crashes and relaunches.
            if !self.removeDatabaseOnError {
                postboxLog("Not the owner, exiting")
                postboxLogSync()
                return nil
            }
            // A disposable database reports no database. The valve still counts the failure, so a
            // file that keeps failing to open for a reason deleting fixes is replaced.
            if self.isDisposable {
                if !self.inMemory && SqliteValueBox.shouldWipeAfterOpenFailure(databasePath: path, systemErrno: openError.systemErrno) {
                    postboxLog("Couldn't open disposable database \(SqliteValueBox.openFailureWipeThreshold) times in a row, dropping")
                    SqliteValueBox.removeDatabaseFiles(databasePath: path)
                }
                postboxLog("Couldn't open disposable database, reporting none")
                return nil
            }
            
            let tempPath = basePath + "_test\(arc4random())"
            enum TempError: Error {
                case generic
            }
            do {
                try FileManager.default.createDirectory(atPath: tempPath, withIntermediateDirectories: true, attributes: nil)
                let testDatabase = Database(tempPath + "/test_db", readOnly: false)!
                var resultCode = testDatabase.execute("PRAGMA journal_mode=WAL")
                if !resultCode {
                    throw TempError.generic
                }
                resultCode = testDatabase.execute("PRAGMA user_version=123")
                if !resultCode {
                    throw TempError.generic
                }
            } catch {
                let _ = try? FileManager.default.removeItem(atPath: tempPath)
                postboxLog("Don't have write access to database folder")
                postboxLogSync()
                preconditionFailure("Don't have write access to database folder")
            }
            
            // sqlite3_open_v2 reads at most the file header, so its failure says nothing
            // about the content. The owner leaves the files untouched unless the same
            // (deletion-fixable) failure has now repeated openFailureWipeThreshold times.
            if encryptionParameters?.sessionProtection == nil && self.removeDatabaseOnError && !self.inMemory && SqliteValueBox.shouldWipeAfterOpenFailure(databasePath: path, systemErrno: openError.systemErrno) {
                postboxLog("Couldn't open database \(SqliteValueBox.openFailureWipeThreshold) times in a row, dropping")
                SqliteValueBox.removeDatabaseFiles(databasePath: path)
            }
            postboxLogSync()
            preconditionFailure("Couldn't open database")
        }

        postboxLog("Did open DB at \(path)")
        if !self.inMemory {
            // The database's size on disk, once per open (no SQL: the file attributes only), so logs show how big it is.
            let fileSize: (String) -> Int64 = { filePath in
                return ((try? FileManager.default.attributesOfItem(atPath: filePath))?[.size] as? NSNumber)?.int64Value ?? 0
            }
            postboxLog(String(format: "DB size at %@: %.1f MB, WAL %.1f MB", (path as NSString).lastPathComponent, Double(fileSize(path)) / 1048576.0, Double(fileSize(path + "-wal")) / 1048576.0))
        }
        if self.removeDatabaseOnError && !self.inMemory {
            SqliteValueBox.clearOpenFailures(databasePath: path)
            SqliteValueBox.removeStaleReencryptionDirectory(databasePath: path)
        }

        sqlite3_busy_timeout(database.handle, SqliteValueBox.busyTimeoutMilliseconds)
        
        var resultCode: Bool = true
        
        resultCode = database.execute("PRAGMA cipher_plaintext_header_size=32")
        assert(resultCode)
        resultCode = database.execute("PRAGMA cipher_default_plaintext_header_size=32")
        assert(resultCode)

        postboxLog("Did set up cipher")

        // Diagnostic: the first read of the database is where SQLite rebuilds the `-shm` from the WAL, so its time
        // against the WAL's frames at open is the price of recovery (`SqliteWalWriteAccounting.recordOpen`).
        let openProbeStart = walDiagnosticNowNanoseconds()
        let initialProbe = self.probeEncryptionWithRetries(database)
        if !self.inMemory {
            let openMicroseconds = Int((walDiagnosticNowNanoseconds() - openProbeStart) / 1000)
            // No frame count from the `-shm`: opening and closing any descriptor of it drops every POSIX lock this process
            // holds on it, SQLite's dead-man-switch read lock included, and the next process to open the database (the
            // notification extension, on every push) then truncates the `-shm` under our mapping: SIGBUS "FS pagein
            // error" in walFindFrame, a crash loop on TestFlight 202612162201 (2026-12-17). Never open, read or close a
            // database's `-shm`, `-journal` or main file outside SQLite in a process that holds a connection.
            SqliteWalWriteAccounting.recordOpen(databaseName: DiskWriteCategory.databaseName(path: (path as NSString).deletingLastPathComponent), walFrames: nil, microseconds: openMicroseconds)
        }
        if case let .unavailable(code) = initialProbe {
            return self.failForUnavailableDatabase(code: code)
        }

        if case .unreadable = initialProbe {
            postboxLog("Database is encrypted")

            if let encryptionParameters = encryptionParameters {
                precondition(encryptionParameters.salt.data.count == 16)
                precondition(encryptionParameters.key.data.count == 32)

                let hexKey = hexString(encryptionParameters.key.data + encryptionParameters.salt.data)

                resultCode = database.execute("PRAGMA key=\"x'\(hexKey)'\"")
                assert(resultCode)

                postboxLog("Setting encryption key")

                let keyedProbe = self.probeEncryptionWithRetries(database)
                if case let .unavailable(code) = keyedProbe {
                    return self.failForUnavailableDatabase(code: code)
                }
                if case .unreadable = keyedProbe {
                    postboxLog("Encryption key is invalid")

                    var openedWithPreviousKey = false
                    if let previous = encryptionParameters.previous, !self.inMemory {
                        let previousHexKey = SqliteValueBox.cipherHexKey(key: previous.key, salt: previous.salt)
                        switch SqliteValueBox.openCipherConnection(path: path, readOnly: isReadOnly, hexKey: previousHexKey) {
                        case let .success(previousDatabase):
                            switch SqliteValueBox.probeSchema(previousDatabase) {
                            case .readable:
                                database = previousDatabase
                                openedWithPreviousKey = true
                                if self.removeDatabaseOnError {
                                    postboxLog("Database opens with the previous encryption key, reencrypting it to the current key")
                                    guard let reencryptedDatabase = self.reencryptOwnedDatabase(database, path: path, sourceHexKey: previousHexKey, encryptionParameters: encryptionParameters) else {
                                        return nil
                                    }
                                    database = reencryptedDatabase
                                } else {
                                    postboxLog("Database opens with the previous encryption key; this connection does not own it, keeping the previous key")
                                }
                            case let .unavailable(code):
                                let _ = SqliteValueBox.closeConnection(previousDatabase)
                                return self.failForUnavailableDatabase(code: code)
                            case .unreadable:
                                let _ = SqliteValueBox.closeConnection(previousDatabase)
                                postboxLog("Previous encryption key is invalid too")
                            }
                        case let .failure(openError):
                            postboxLog("Couldn't open DB for the previous encryption key: sqlite \(openError.code), errno \(openError.systemErrno)")
                            return self.failForUnavailableDatabase(code: openError.code)
                        }
                    }

                    if !openedWithPreviousKey && !self.inMemory {
                        switch SqliteValueBox.openCipherConnection(path: path, readOnly: isReadOnly, hexKey: hexKey) {
                        case let .success(currentDatabase):
                            switch SqliteValueBox.probeSchema(currentDatabase) {
                            case .readable:
                                postboxLog("Database was replaced while opening, it opens with the current encryption key")
                                database = currentDatabase
                                openedWithPreviousKey = true
                            case let .unavailable(code):
                                let _ = SqliteValueBox.closeConnection(currentDatabase)
                                return self.failForUnavailableDatabase(code: code)
                            case .unreadable:
                                let _ = SqliteValueBox.closeConnection(currentDatabase)
                            }
                        case let .failure(openError):
                            postboxLog("Couldn't reopen DB for the current encryption key: sqlite \(openError.code), errno \(openError.systemErrno)")
                            return self.failForUnavailableDatabase(code: openError.code)
                        }
                    }

                    if !openedWithPreviousKey {
                        // A locked or mismatched vault is never evidence of database corruption.
                        if encryptionParameters.sessionProtection != nil {
                            postboxLog("Protected database could not be authenticated; preserving files")
                            return nil
                        }
                        // removeDatabaseOnError already folds in isReadOnly / isTemporary.
                        if !self.removeDatabaseOnError {
                            return nil
                        }

                        if !self.inMemory && SqliteValueBox.hasMoved(database) {
                            postboxLog("Database was replaced while opening and opens with no known key, files left untouched")
                            return self.failForUnavailableDatabase(code: SQLITE_BUSY)
                        }

                        database = self.recreateEncryptedDatabase(path: path, hexKey: hexKey)
                    }
                }
            } else {
                postboxLog("Encryption key is required")
                if !self.removeDatabaseOnError {
                    return nil
                }
                if !self.inMemory && SqliteValueBox.hasMoved(database) {
                    postboxLog("Database was replaced while opening, files left untouched")
                    return self.failForUnavailableDatabase(code: SQLITE_BUSY)
                }
                
                // An unreadable file is an expected case for a disposable database.
                assert(self.isDisposable)
                SqliteValueBox.removeDatabaseFiles(databasePath: path)

                let maybeDatabase = Database(path, readOnly: false)
                if let maybeDatabase = maybeDatabase {
                    database = maybeDatabase
                } else {
                    SqliteValueBox.removeDatabaseFiles(databasePath: path)
                    if self.isDisposable {
                        guard let recreated = Database(path, readOnly: false) else {
                            postboxLog("Couldn't recreate disposable database, reporting none")
                            return nil
                        }
                        database = recreated
                    } else {
                        database = Database(path, readOnly: false)!
                    }
                }
                
                resultCode = database.execute("PRAGMA cipher_plaintext_header_size=32")
                assert(resultCode)
                resultCode = database.execute("PRAGMA cipher_default_plaintext_header_size=32")
                assert(resultCode)
            }
        } else if let encryptionParameters = encryptionParameters, encryptionParameters.forceEncryptionIfNoSet {
            postboxLog("Not encrypted")

            let hexKey = hexString(encryptionParameters.key.data + encryptionParameters.salt.data)
            
            let isEmptyOwnedDatabase = self.removeDatabaseOnError && !self.inMemory && SqliteValueBox.isEmptyDatabaseFile(databasePath: path)
            if FileManager.default.fileExists(atPath: path) && !isEmptyOwnedDatabase {
                // Rewriting the file in place is the owner's job: a read-only or temporary
                // connection runs in another process against the app's live database.
                if !self.removeDatabaseOnError {
                    postboxLog("Not encrypted, but this connection does not own the database; not reencrypting")
                    return nil
                }
                
                postboxLog("Reencrypting database")
                guard let reencryptedDatabase = self.reencryptOwnedDatabase(database, path: path, sourceHexKey: nil, encryptionParameters: encryptionParameters) else {
                    return nil
                }
                database = reencryptedDatabase
            } else {
                precondition(encryptionParameters.salt.data.count == 16)
                precondition(encryptionParameters.key.data.count == 32)
                if self.inMemory {
                    resultCode = database.execute("PRAGMA key=\"x'\(hexKey)'\"")
                    assert(resultCode)
                } else {
                    postboxLog("Empty database, setting the encryption key")
                    let _ = SqliteValueBox.closeConnection(database)
                    switch SqliteValueBox.openCipherConnection(path: path, readOnly: isReadOnly, hexKey: hexKey) {
                    case let .success(keyedDatabase):
                        database = keyedDatabase
                    case let .failure(openError):
                        postboxLog("Couldn't reopen the empty DB with the encryption key: sqlite \(openError.code), errno \(openError.systemErrno)")
                        return self.failForUnavailableDatabase(code: openError.code)
                    }
                }

                let freshProbe = self.probeEncryption(database)
                if case let .unavailable(code) = freshProbe {
                    return self.failForUnavailableDatabase(code: code)
                }
                if case .unreadable = freshProbe {
                    postboxLog("Encryption setup failed")
                    //assert(false)

                    if !self.removeDatabaseOnError || encryptionParameters.sessionProtection != nil {
                        return nil
                    }

                    database = self.recreateEncryptedDatabase(path: path, hexKey: hexKey)
                }
            }
        }

        postboxLog("Did set up encryption")

        if let cacheSizePages = self.cacheSizePages {
            resultCode = database.execute("PRAGMA cache_size=\(cacheSizePages)")
            assert(resultCode)
        } else if !self.useCaches {
            resultCode = database.execute("PRAGMA cache_size=32")
            assert(resultCode)
        }
        resultCode = database.execute("PRAGMA mmap_size=0")
        assert(resultCode)
        resultCode = database.execute("PRAGMA synchronous=NORMAL")
        assert(resultCode)
        resultCode = database.execute("PRAGMA temp_store=MEMORY")
        assert(resultCode)
        resultCode = database.execute("PRAGMA journal_mode=WAL")
        if !resultCode && self.isReadOnly {
            postboxLog("Read-only connection could not switch the database to WAL, reading it in its current journal mode")
        } else {
            assert(resultCode)
        }
        resultCode = database.execute("PRAGMA cipher_memory_security = OFF")
        assert(resultCode)
        
        self.pageSize = self.runPragma(database, "page_size").flatMap { Int($0) }

        postboxLog("Did set up pragmas")

        resultCode = database.execute("PRAGMA journal_size_limit=\(SqliteValueBox.walJournalSizeLimit)")
        assert(resultCode)
        // Same threshold as SQLite's own autocheckpoint, with a signpost around each checkpoint.
        // The hook also counts the connection's writes (DiskWriteAccounting). Its context lives as long as the
        // process: SQLite may call the hook until the connection closes, and a connection is opened a few times
        // per process at most.
        let walWriteAccounting = SqliteWalWriteAccounting(databasePath: self.databasePath, handle: database.handle, thresholdFrames: Int(self.checkpointThreshold))
        self.walWriteAccounting = walWriteAccounting
        let writeAccounting = Unmanaged.passRetained(walWriteAccounting).toOpaque()
        sqlite3_wal_hook(database.handle, { context, handle, schema, frames in
            let writeAccounting = context.flatMap { Unmanaged<SqliteWalWriteAccounting>.fromOpaque($0).takeUnretainedValue() }
            logLargeWrite(writeAccounting?.committed(walFrames: frames))
            if frames >= (writeAccounting?.checkpointThreshold ?? SqliteValueBox.walAutocheckpointFrames) {
                if let writeAccounting, writeAccounting.defersThresholdCheckpoint {
                    // Not inside the COMMIT (which holds the write lock and the Postbox queue with up to three full fsyncs):
                    // the owner runs it as its own queue task (`runDueCheckpoint`).
                    writeAccounting.markCheckpointDue()
                    return SQLITE_OK
                }
                let outcome = passiveWalCheckpoint(handle, schema: schema, idle: false)
                logLargeWrite(writeAccounting?.checkpointed(backfilledFrames: outcome.checkpointedFrames, walFrames: outcome.walFrames, checkpointMicroseconds: outcome.microseconds, resultCode: outcome.resultCode, deferred: false))
            }
            return SQLITE_OK
        }, writeAccounting)
        
        /*#if DEBUG
        var statement: OpaquePointer? = nil
        sqlite3_prepare_v2(database.handle, "PRAGMA integrity_check", -1, &statement, nil)
        let preparedStatement = SqlitePreparedStatement(statement: statement)
        while preparedStatement.step(handle: database.handle, path: self.databasePath) {
            let value = preparedStatement.valueAt(0)
            let text = String(data: Data(bytes: value.memory.assumingMemoryBound(to: UInt8.self), count: value.length), encoding: .utf8)
            print("integrity_check: \(text ?? "")")
            assert(text == "ok")
            //let value = preparedStatement.stringAt(0)
            //print("integrity_check: \(value)")
        }
        preparedStatement.destroy()
        #endif*/
        
        let _ = self.runPragma(database, "checkpoint_fullfsync = 1")
        assert(self.runPragma(database, "checkpoint_fullfsync") == "1")

        postboxLog("Did set up checkpoint_fullfsync")
        
        // A disposable database whose setup cannot be read or written (locked by another
        // process, I/O error) reports no database; closing the connection rolls the setup back.
        // A non-owner (an extension) that cannot take the write lock while opening reports no database, as for every
        // other open failure it sees: nothing has been written yet, and the app or another extension holds the lock.
        // It waits once more, briefly, in case the lock was just released. Every later BEGIN still traps.
        let mayFailOpen = self.isDisposable || !self.removeDatabaseOnError || encryptionParameters?.sessionProtection != nil
        if !self.beginInternal(database: database, mayTrapOverride: mayFailOpen ? false : nil) && mayFailOpen {
            postboxLog("Could not begin the opening transaction, retrying once")
            sqlite3_busy_timeout(database.handle, SqliteValueBox.openRetryBusyTimeoutMilliseconds)
            let retried = self.beginInternal(database: database, mayTrapOverride: false)
            sqlite3_busy_timeout(database.handle, SqliteValueBox.busyTimeoutMilliseconds)
            if !retried {
                postboxLogSync()
                return self.failDisposableSetup("begin")
            }
        }

        postboxLog("Did begin transaction")
        
        guard let result = self.getUserVersion(database) else {
            return self.failDisposableSetup("user_version")
        }
        
        if result < 3 {
            resultCode = database.execute("CREATE TABLE __meta_fulltext_tables (name INTEGER)")
            if !resultCode && self.isDisposable {
                return self.failDisposableSetup("create __meta_fulltext_tables")
            }
            assert(resultCode)
        }
        
        if result < 4 {
            resultCode = database.execute("PRAGMA user_version=4")
            if !resultCode && self.isDisposable {
                return self.failDisposableSetup("user_version=4")
            }
            assert(resultCode)
        }
        
        guard let tables = self.listTables(database) else {
            return self.failDisposableSetup("list tables")
        }
        for table in tables {
            self.tables[table.table.id] = table
        }
        for table in self.listFullTextTables(database) {
            self.fullTextTables[table.id] = table
        }

        postboxLog("Did load tables")
        
        if !self.commitInternal(database: database) && self.isDisposable {
            self.tables.removeAll()
            self.fullTextTables.removeAll()
            return self.failDisposableSetup("commit")
        }

        postboxLog("Did commit final")

        return database
    }
    
    public func beginStats() {
    }
    
    public func endStats() {
    }
    
    public func begin() {
        let _ = self.tryBegin()
    }

    public func commit() {
        let _ = self.tryCommit()
    }

    /// `begin()` that reports whether the transaction began (a disposable database does not trap).
    public func tryBegin() -> Bool {
        precondition(self.queue.isCurrent())
        let sql = self.isReadOnly ? "BEGIN DEFERRED" : "BEGIN IMMEDIATE"
        let resultCode = self.runTransactionStatement(sql, cached: &self.beginStatement)
        checkTransactionResult(resultCode, database: self.database, operation: sql, mayTrap: self.mayTrap)
        return resultCode
    }

    /// `commit()` that reports whether the transaction committed.
    public func tryCommit() -> Bool {
        precondition(self.queue.isCurrent())
        // The COMMIT is where the WAL hook runs and where the restarting commit pays its fsync: timed here (two clock
        // reads), not in `commitInternal`, which only runs once per open.
        self.walWriteAccounting?.commitWillStart()
        let commitStart = walDiagnosticNowNanoseconds()
        let resultCode = self.runTransactionStatement("COMMIT", cached: &self.commitStatement)
        self.walWriteAccounting?.commitFinished(microseconds: Int((walDiagnosticNowNanoseconds() - commitStart) / 1000))
        checkTransactionResult(resultCode, database: self.database, operation: "COMMIT", mayTrap: self.mayTrap)
        if !resultCode {
            // Upstream 13.5: a failed COMMIT rolls back the tables it created, which the table caches still list.
            // No explicit ROLLBACK: SQLITE_FULL/IOERR/NOMEM already rolled back inside SQLite, and after SQLITE_BUSY the
            // open transaction can still be committed by the next attempt; rolling it back would drop writes that the
            // in-memory caches and the sync state already treat as committed.
            self.reloadTables(database: self.database)
        }
        return resultCode
    }

    private func reloadTables(database: Database) {
        // A listing that fails (a disposable database) leaves the caches as they are.
        guard let listedTables = self.listTables(database) else {
            return
        }
        var tables: [Int32: SqliteValueBoxTable] = [:]
        for table in listedTables {
            tables[table.table.id] = table
        }
        self.tables = tables
        var fullTextTables: [Int32: ValueBoxFullTextTable] = [:]
        for table in self.listFullTextTables(database) {
            fullTextTables[table.id] = table
        }
        self.fullTextTables = fullTextTables
    }

    /// Runs BEGIN or COMMIT through a statement prepared once per connection instead of
    /// parsing the SQL on every transaction.
    private func runTransactionStatement(_ sql: String, cached: inout SqlitePreparedStatement?) -> Bool {
        let preparedStatement: SqlitePreparedStatement
        if let cached {
            preparedStatement = cached
        } else {
            var statement: OpaquePointer? = nil
            let status = sqlite3_prepare_v3(self.database.handle, sql, -1, SQLITE_PREPARE_PERSISTENT, &statement, nil)
            guard status == SQLITE_OK, statement != nil else {
                sqlite3_finalize(statement)
                return self.database.execute(sql)
            }
            preparedStatement = SqlitePreparedStatement(statement: statement)
            cached = preparedStatement
        }
        let result = sqlite3_step(preparedStatement.statement)
        sqlite3_reset(preparedStatement.statement)
        return result == SQLITE_DONE
    }
    
    /// Frees the page-cache memory SQLite does not need right now; pages are read back on demand.
    /// Called when the app enters the background or gets a memory warning. It does not
    /// checkpoint: that takes the database locks and up to three full syncs, and on entering the
    /// background it would run right before suspension, where iOS kills a process still holding a
    /// file lock (0xdead10cc). The autocheckpoint and journal_size_limit keep the WAL bounded.
    public func releaseMemory() {
        precondition(self.queue.isCurrent())
        if let handle = self.database?.handle {
            sqlite3_db_release_memory(handle)
        }
    }
    
    /// Bytes held by this connection's page cache (for tests).
    func pageCacheMemoryUsed() -> Int {
        precondition(self.queue.isCurrent())
        guard let handle = self.database?.handle else {
            return 0
        }
        var current: Int32 = 0
        var highwater: Int32 = 0
        sqlite3_db_status(handle, SQLITE_DBSTATUS_CACHE_USED, &current, &highwater, 0)
        return Int(current)
    }
    
    /// Makes the WAL hook leave the threshold checkpoint to `runDueCheckpoint` (see `SqliteWalWriteAccounting`).
    public func setDefersThresholdCheckpoint(_ defers: Bool) {
        precondition(self.queue.isCurrent())
        self.walWriteAccounting?.defersThresholdCheckpoint = defers
    }

    /// True when a commit crossed the checkpoint threshold and `setDefersThresholdCheckpoint` left the checkpoint to the owner.
    public var isCheckpointDue: Bool {
        precondition(self.queue.isCurrent())
        return self.walWriteAccounting?.isCheckpointDue ?? false
    }

    /// Runs the checkpoint a commit left due, outside any transaction. Nothing happens when none is due.
    public func runDueCheckpoint() {
        precondition(self.queue.isCurrent())
        if self.database != nil, self.walWriteAccounting?.takeCheckpointDue() == true {
            self.runCheckpoint(deferred: true)
        }
    }

    public func checkpoint() {
        precondition(self.queue.isCurrent())
        self.runCheckpoint(deferred: false)
    }

    private func runCheckpoint(deferred: Bool) {
        let outcome = passiveWalCheckpoint(self.database.handle, schema: "main", idle: true)
        logLargeWrite(self.walWriteAccounting?.checkpointed(backfilledFrames: outcome.checkpointedFrames, walFrames: outcome.walFrames, checkpointMicroseconds: outcome.microseconds, resultCode: outcome.resultCode, deferred: deferred))
    }
    
    @discardableResult
    private func beginInternal(database: Database, mayTrapOverride: Bool? = nil) -> Bool {
        precondition(self.queue.isCurrent())
        let sql = self.isReadOnly ? "BEGIN DEFERRED" : "BEGIN IMMEDIATE"
        let resultCode = database.execute(sql)
        checkTransactionResult(resultCode, database: database, operation: sql, mayTrap: mayTrapOverride ?? self.mayTrap)
        return resultCode
    }

    @discardableResult
    private func commitInternal(database: Database) -> Bool {
        precondition(self.queue.isCurrent())
        let resultCode = database.execute("COMMIT")
        checkTransactionResult(resultCode, database: database, operation: "COMMIT", mayTrap: self.mayTrap)
        return resultCode
    }

    /// Ends the open of a database whose setup failed. Reached for a disposable database and, at the opening
    /// transaction only, for a non-owner connection; every other database traps at the failing step.
    private func failDisposableSetup(_ step: String) -> Database? {
        postboxLog("Disposable database setup failed at \(step), reporting none [\(self.databasePath)]")
        return nil
    }

    /// Prepares `sql` on this connection. A statement that cannot be prepared traps with
    /// SQLite's message, unless the database is disposable or the failure is a device condition
    /// (`isSkippablePrepareFailureCode`): then it is logged and nil returned, and the caller
    /// skips its read or write.
    private func prepareStatement(_ sql: String, database: Database? = nil, persistent: Bool = true) -> SqlitePreparedStatement? {
        let handle = (database ?? self.database).handle
        var statement: OpaquePointer? = nil
        let status = sqlite3_prepare_v3(handle, sql, -1, persistent ? SQLITE_PREPARE_PERSISTENT : 0, &statement, nil)
        if status == SQLITE_OK, statement != nil {
            return SqlitePreparedStatement(statement: statement)
        }
        sqlite3_finalize(statement)
        let errorText: String
        if let error = sqlite3_errmsg(handle), let str = NSString(utf8String: error) {
            errorText = "SQL error \(str)"
        } else {
            errorText = "SQL error \(status)"
        }
        postboxLog("SqliteValueBox: could not prepare (\(status), extended \(sqlite3_extended_errcode(handle))) \(sql): \(errorText)")
        // Only a statement that is wrong, or a damaged file, traps; a device condition skips the statement.
        if self.mayTrap && !isSkippablePrepareFailureCode(status) && !isSkippablePrepareFailureCode(sqlite3_extended_errcode(handle)) {
            postboxLogSync()
            preconditionFailure(errorText)
        }
        return nil
    }
    
    private enum EncryptionProbeResult {
        /// The schema is readable as the connection is currently keyed.
        case readable
        /// Not readable as keyed: encrypted with no key set, wrong key, or damaged content.
        case unreadable
        /// The file could not be reached at all (lock held elsewhere, I/O or resource
        /// failure). Says nothing about the key, so must never lead to deletion.
        case unavailable(Int32)
    }

    private func probeEncryption(_ database: Database) -> EncryptionProbeResult {
        var statement: OpaquePointer? = nil
        postboxLog("probeEncryption prepare...")

        // Diagnostic only. This used to delete the database and crash after 15 s, but a
        // read can legitimately wait that long on another process's lock (5 s busy timeout
        // plus the WAL reader's own retry loop), and deleting on a slow open turned lock
        // contention into total local data loss.
        let allIsOk = Atomic<Bool>(value: false)
        let databasePath = self.databasePath
        DispatchQueue.global().asyncAfter(deadline: .now() + 15.0, execute: {
            if allIsOk.with({ $0 }) == false {
                postboxLog("probeEncryption: still waiting after 15 s [\(databasePath)]")
            }
        })
        let status = sqlite3_prepare_v2(database.handle, "SELECT * FROM sqlite_master LIMIT 1", -1, &statement, nil)
        let _ = allIsOk.swap(true)
        postboxLog("probeEncryption prepare done")
        if statement == nil {
            postboxLog("probeEncryption: sqlite3_prepare_v2 status = \(status) [\(self.databasePath)]")
            if isTransientSqliteResultCode(status) {
                if status & 0xff == SQLITE_CANTOPEN {
                    printOpenFiles()
                }
                return .unavailable(status)
            }
            return .unreadable
        }
        let preparedStatement = SqlitePreparedStatement(statement: statement)
        defer {
            preparedStatement.destroy()
        }
        switch preparedStatement.tryStep(handle: database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
        case .success:
            break
        case let .failure(error):
            postboxLog("probeEncryption: tryStep result is \(error.code) [\(self.databasePath)]")
            if isTransientSqliteResultCode(error.code) {
                return .unavailable(error.code)
            }
            return .unreadable
        }
        postboxLog("probeEncryption step done")
        return .readable
    }

    /// Probes the schema and, if another connection held the file, tries once more. Each
    /// attempt already waits out the 5 s busy timeout, so no extra sleep is added and the
    /// open is held for at most ~10 s; other unavailable codes are not retried because
    /// nothing about them changes within the open.
    private func probeEncryptionWithRetries(_ database: Database) -> EncryptionProbeResult {
        let result = self.probeEncryption(database)
        if case let .unavailable(code) = result, isLockContentionSqliteResultCode(code) {
            postboxLog("probeEncryption: database locked by another connection (\(code)), retrying once [\(self.databasePath)]")
            return self.probeEncryption(database)
        }
        return result
    }

    /// The database exists but cannot be reached. The files are left exactly as they are:
    /// another process is most likely using them. The owning connection fails hard so the
    /// launch is retried rather than continuing with an empty database (or hanging on a
    /// never-finishing open); a non-owning connection simply reports no database.
    private func failForUnavailableDatabase(code: Int32) -> Database? {
        postboxLog("Database unavailable (sqlite result \(code)), files left untouched [\(self.databasePath)]")
        if self.removeDatabaseOnError && !self.isDisposable && self.encryptionParameters?.sessionProtection == nil {
            postboxLogSync()
            preconditionFailure("Database unavailable (sqlite result \(code))")
        }
        return nil
    }

    private var pathToRemoveOnError: String? {
        return self.removeDatabaseOnError && self.encryptionParameters?.sessionProtection == nil ? self.databasePath : nil
    }
    
    private func getUserVersion(_ database: Database) -> Int64? {
        precondition(self.queue.isCurrent())
        guard let preparedStatement = self.prepareStatement("PRAGMA user_version", database: database, persistent: false) else {
            return nil
        }
        let _ = preparedStatement.step(handle: database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap)
        let value = preparedStatement.int64At(0)
        preparedStatement.destroy()
        return value
    }
    
    private func runPragma(_ database: Database, _ pragma: String) -> String? {
        precondition(self.queue.isCurrent())
        guard let preparedStatement = self.prepareStatement("PRAGMA \(pragma)", database: database, persistent: false) else {
            return nil
        }
        var result: String?
        if preparedStatement.step(handle: database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
            result = preparedStatement.stringAt(0)
        }
        preparedStatement.destroy()
        return result ?? ""
    }
    
    private func listTables(_ database: Database) -> [SqliteValueBoxTable]? {
        precondition(self.queue.isCurrent())
        guard let preparedStatement = self.prepareStatement("SELECT name, type, sql FROM sqlite_master", database: database, persistent: false) else {
            return nil
        }
        var tables: [SqliteValueBoxTable] = []
        
        while preparedStatement.step(handle: database.handle, true, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
            guard let name = preparedStatement.stringAt(0) else {
                assertionFailure()
                continue
            }
            guard let type = preparedStatement.stringAt(1), type == "table" else {
                continue
            }
            guard let sql = preparedStatement.stringAt(2) else {
                assertionFailure()
                continue
            }
            
            if name.hasPrefix("t") {
                if let intName = Int(String(name[name.index(after: name.startIndex)...])) {
                    let keyType: ValueBoxKeyType
                    var hasPrimaryKey = false
                    if sql.range(of: "(key INTEGER") != nil {
                        keyType = .int64
                        hasPrimaryKey = true
                    } else if sql.range(of: "(key BLOB") != nil {
                        keyType = .binary
                        if sql.range(of: "(key BLOB PRIMARY KEY") != nil {
                            hasPrimaryKey = true
                        }
                    } else {
                        assertionFailure()
                        continue
                    }
                    let isCompact = sql.range(of: "WITHOUT ROWID") != nil
                    tables.append(SqliteValueBoxTable(table: ValueBoxTable(id: Int32(intName), keyType: keyType, compactValuesOnCreation: isCompact), hasPrimaryKey: hasPrimaryKey))
                }
            }
        }
        preparedStatement.destroy()
        
        return tables
    }
    
    private func listFullTextTables(_ database: Database) -> [ValueBoxFullTextTable] {
        precondition(self.queue.isCurrent())
        var statement: OpaquePointer? = nil
        let status = sqlite3_prepare_v2(database.handle, "SELECT name FROM __meta_fulltext_tables", -1, &statement, nil)
        if status != SQLITE_OK && self.isDisposable {
            sqlite3_finalize(statement)
            return []
        }
        assert(status == SQLITE_OK)
        let preparedStatement = SqlitePreparedStatement(statement: statement)
        var tables: [ValueBoxFullTextTable] = []
        
        while preparedStatement.step(handle: database.handle, true, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
            let value = preparedStatement.int64At(0)
            tables.append(ValueBoxFullTextTable(id: Int32(value)))
        }
        preparedStatement.destroy()
        return tables
    }
    
    /// The table, created if needed. Nil only for a disposable database, or a CREATE that failed for a device
    /// condition (`isSkippablePrepareFailureCode`); it is not recorded, so the next write tries again.
    private func checkTable(_ table: ValueBoxTable) -> SqliteValueBoxTable? {
        precondition(self.queue.isCurrent())
        if let currentTable = self.tables[table.id] {
            precondition(currentTable.table.keyType == table.keyType)
            return currentTable
        } else {
            if !self.createTable(database: self.database, table: table) {
                // A CREATE that failed for a device condition is not recorded either: recording it made the next
                // statement on the table trap on "no such table" (SQLITE_ERROR, which no longer says why).
                let code = sqlite3_extended_errcode(self.database.handle)
                if self.isDisposable || isSkippablePrepareFailureCode(code) {
                    postboxLog("SqliteValueBox: could not create t\(table.id) (\(code)), skipping [\(self.databasePath)]")
                    return nil
                }
            }
            let resultTable = SqliteValueBoxTable(table: table, hasPrimaryKey: true)
            self.tables[table.id] = resultTable
            return resultTable
        }
    }
    
    /// Creates `table` if it does not exist yet and reports whether it exists now. `set` records a table whose
    /// CREATE failed and then traps preparing its INSERT ("no such table"); here a failure is logged with SQLite's
    /// error and not recorded, so the caller can recover. openPostbox writes a fresh database's first row through it.
    func createTableIfNeeded(_ table: ValueBoxTable) -> Bool {
        precondition(self.queue.isCurrent())
        if let currentTable = self.tables[table.id] {
            precondition(currentTable.table.keyType == table.keyType)
            return true
        }
        if !self.createTable(database: self.database, table: table, mayFail: true) {
            let handle = self.database.handle
            let message: String
            if let error = sqlite3_errmsg(handle), let str = NSString(utf8String: error) {
                message = str as String
            } else {
                message = "unknown error"
            }
            postboxLog("SqliteValueBox: could not create t\(table.id) (\(sqlite3_extended_errcode(handle))): \(message) [\(self.databasePath)]")
            return false
        }
        self.tables[table.id] = SqliteValueBoxTable(table: table, hasPrimaryKey: true)
        return true
    }

    private func createTable(database: Database, table: ValueBoxTable, mayFail: Bool = false) -> Bool {
        let resultCode: Bool
        switch table.keyType {
            case .binary:
                var createStatement = "CREATE TABLE IF NOT EXISTS t\(table.id) (key BLOB PRIMARY KEY, value BLOB)"
                if table.compactValuesOnCreation {
                    createStatement += " WITHOUT ROWID"
                }
                resultCode = database.execute(createStatement)
            case .int64:
                resultCode = database.execute("CREATE TABLE IF NOT EXISTS t\(table.id) (key INTEGER PRIMARY KEY, value BLOB)")
        }
        assert(resultCode || self.isDisposable || mayFail || isSkippablePrepareFailureCode(sqlite3_extended_errcode(database.handle)))
        return resultCode
    }
    
    private func checkFullTextTable(_ table: ValueBoxFullTextTable) {
        precondition(self.queue.isCurrent())
        if let _ = self.fullTextTables[table.id] {
        } else {
            var resultCode = self.database.execute("CREATE VIRTUAL TABLE IF NOT EXISTS ft\(table.id) USING fts5(collectionId, itemId, contents, tags)")
            precondition(resultCode)
            self.fullTextTables[table.id] = table
            resultCode = self.database.execute("INSERT OR IGNORE INTO __meta_fulltext_tables(name) VALUES (\(table.id))")
            precondition(resultCode)
        }
    }
    
    private func getStatement(_ table: ValueBoxTable, key: ValueBoxKey) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        checkTableKey(table, key)
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.getStatements[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("SELECT value FROM t\(table.id) WHERE key=?") else {
                return nil
            }
            self.getStatements[table.id] = preparedStatement
            resultStatement =  preparedStatement
        }
        
        resultStatement.reset()
        
        switch table.keyType {
            case .binary:
                resultStatement.bind(1, data: key.memory, length: key.length)
            case .int64:
                resultStatement.bind(1, number: key.getInt64(0))
        }
        
        return resultStatement
    }
    
    private func getRowIdStatement(_ table: ValueBoxTable, key: ValueBoxKey) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        checkTableKey(table, key)
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.getRowIdStatements[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("SELECT rowid FROM t\(table.id) WHERE key=?") else {
                return nil
            }
            self.getRowIdStatements[table.id] = preparedStatement
            resultStatement =  preparedStatement
        }
        
        resultStatement.reset()
        
        switch table.keyType {
            case .binary:
                resultStatement.bind(1, data: key.memory, length: key.length)
            case .int64:
                resultStatement.bind(1, number: key.getInt64(0))
        }
        
        return resultStatement
    }
    
    private func rangeKeyAscStatementLimit(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey, limit: Int) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        checkTableKey(table, start)
        checkTableKey(table, end)
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.rangeKeyAscStatementsLimit[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("SELECT key FROM t\(table.id) WHERE key > ? AND key < ? ORDER BY key ASC LIMIT ?") else {
                return nil
            }
            self.rangeKeyAscStatementsLimit[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        resultStatement.reset()
        
        switch table.keyType {
            case .binary:
                resultStatement.bind(1, data: start.memory, length: start.length)
                resultStatement.bind(2, data: end.memory, length: end.length)
            case .int64:
                resultStatement.bind(1, number: start.getInt64(0))
                resultStatement.bind(2, number: end.getInt64(0))
        }
        resultStatement.bind(3, number: Int32(limit))
        
        return resultStatement
    }
    
    private func rangeKeyAscStatementNoLimit(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        checkTableKey(table, start)
        checkTableKey(table, end)
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.rangeKeyAscStatementsNoLimit[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("SELECT key FROM t\(table.id) WHERE key > ? AND key < ? ORDER BY key ASC") else {
                return nil
            }
            self.rangeKeyAscStatementsNoLimit[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        switch table.keyType {
            case .binary:
                resultStatement.bind(1, data: start.memory, length: start.length)
                resultStatement.bind(2, data: end.memory, length: end.length)
            case .int64:
                resultStatement.bind(1, number: start.getInt64(0))
                resultStatement.bind(2, number: end.getInt64(0))
        }
        
        return resultStatement
    }
    
    private func rangeKeyDescStatementLimit(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey, limit: Int) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        let resultStatement: SqlitePreparedStatement
        checkTableKey(table, start)
        checkTableKey(table, end)
        
        if let statement = self.rangeKeyDescStatementsLimit[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("SELECT key FROM t\(table.id) WHERE key > ? AND key < ? ORDER BY key DESC LIMIT ?") else {
                return nil
            }
            self.rangeKeyDescStatementsLimit[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        switch table.keyType {
            case .binary:
                resultStatement.bind(1, data: start.memory, length: start.length)
                resultStatement.bind(2, data: end.memory, length: end.length)
            case .int64:
                resultStatement.bind(1, number: start.getInt64(0))
                resultStatement.bind(2, number: end.getInt64(0))
        }
        resultStatement.bind(3, number: Int32(limit))
        
        return resultStatement
    }
    
    private func rangeKeyDescStatementNoLimit(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        let resultStatement: SqlitePreparedStatement
        checkTableKey(table, start)
        checkTableKey(table, end)
        
        if let statement = self.rangeKeyDescStatementsNoLimit[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("SELECT key FROM t\(table.id) WHERE key > ? AND key < ? ORDER BY key DESC") else {
                return nil
            }
            self.rangeKeyDescStatementsNoLimit[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        switch table.keyType {
            case .binary:
                resultStatement.bind(1, data: start.memory, length: start.length)
                resultStatement.bind(2, data: end.memory, length: end.length)
            case .int64:
                resultStatement.bind(1, number: start.getInt64(0))
                resultStatement.bind(2, number: end.getInt64(0))
        }
        
        return resultStatement
    }
    
    private func rangeDeleteStatement(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        let resultStatement: SqlitePreparedStatement
        checkTableKey(table, start)
        checkTableKey(table, end)
        precondition(start <= end)
        
        if let statement = self.deleteRangeStatements[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("DELETE FROM t\(table.id) WHERE key >= ? AND key <= ?") else {
                return nil
            }
            self.deleteRangeStatements[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        switch table.keyType {
            case .binary:
                resultStatement.bind(1, data: start.memory, length: start.length)
                resultStatement.bind(2, data: end.memory, length: end.length)
            case .int64:
                resultStatement.bind(1, number: start.getInt64(0))
                resultStatement.bind(2, number: end.getInt64(0))
        }
        
        return resultStatement
    }
    
    private func rangeValueAscStatementLimit(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey, limit: Int) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        checkTableKey(table, start)
        checkTableKey(table, end)
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.rangeValueAscStatementsLimit[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("SELECT key, value FROM t\(table.id) WHERE key > ? AND key < ? ORDER BY key ASC LIMIT ?") else {
                return nil
            }
            self.rangeValueAscStatementsLimit[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        resultStatement.reset()
        
        switch table.keyType {
            case .binary:
                resultStatement.bind(1, data: start.memory, length: start.length)
                resultStatement.bind(2, data: end.memory, length: end.length)
            case .int64:
                resultStatement.bind(1, number: start.getInt64(0))
                resultStatement.bind(2, number: end.getInt64(0))
        }
        resultStatement.bind(3, number: Int32(limit))
        
        return resultStatement
    }
    
    private func rangeValueAscStatementNoLimit(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        checkTableKey(table, start)
        checkTableKey(table, end)
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.rangeValueAscStatementsNoLimit[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("SELECT key, value FROM t\(table.id) WHERE key > ? AND key < ? ORDER BY key ASC") else {
                return nil
            }
            self.rangeValueAscStatementsNoLimit[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        switch table.keyType {
            case .binary:
                resultStatement.bind(1, data: start.memory, length: start.length)
                resultStatement.bind(2, data: end.memory, length: end.length)
            case .int64:
                resultStatement.bind(1, number: start.getInt64(0))
                resultStatement.bind(2, number: end.getInt64(0))
        }
        
        return resultStatement
    }
    
    private func rangeValueDescStatementLimit(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey, limit: Int) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        checkTableKey(table, start)
        checkTableKey(table, end)
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.rangeValueDescStatementsLimit[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("SELECT key, value FROM t\(table.id) WHERE key > ? AND key < ? ORDER BY key DESC LIMIT ?") else {
                return nil
            }
            self.rangeValueDescStatementsLimit[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        switch table.keyType {
            case .binary:
                resultStatement.bind(1, data: start.memory, length: start.length)
                resultStatement.bind(2, data: end.memory, length: end.length)
            case .int64:
                resultStatement.bind(1, number: start.getInt64(0))
                resultStatement.bind(2, number: end.getInt64(0))
        }
        resultStatement.bind(3, number: Int32(limit))
        
        return resultStatement
    }
    
    private func rangeValueDescStatementNoLimit(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        checkTableKey(table, start)
        checkTableKey(table, end)
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.rangeValueDescStatementsNoLimit[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("SELECT key, value FROM t\(table.id) WHERE key > ? AND key < ? ORDER BY key DESC") else {
                return nil
            }
            self.rangeValueDescStatementsNoLimit[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        switch table.keyType {
            case .binary:
                resultStatement.bind(1, data: start.memory, length: start.length)
                resultStatement.bind(2, data: end.memory, length: end.length)
            case .int64:
                resultStatement.bind(1, number: start.getInt64(0))
                resultStatement.bind(2, number: end.getInt64(0))
        }
        
        return resultStatement
    }
    
    private func scanStatement(_ table: ValueBoxTable) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.scanStatements[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("SELECT key, value FROM t\(table.id) ORDER BY key ASC") else {
                return nil
            }
            self.scanStatements[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        return resultStatement
    }
    
    private func scanKeysStatement(_ table: ValueBoxTable) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.scanKeysStatements[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("SELECT key FROM t\(table.id) ORDER BY key ASC") else {
                return nil
            }
            self.scanKeysStatements[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        return resultStatement
    }
    
    private func existsStatement(_ table: ValueBoxTable, key: ValueBoxKey) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        checkTableKey(table, key)
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.existsStatements[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("SELECT 1 FROM t\(table.id) WHERE key=?") else {
                return nil
            }
            self.existsStatements[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        switch table.keyType {
            case .binary:
                resultStatement.bind(1, data: key.memory, length: key.length)
            case .int64:
                resultStatement.bind(1, number: key.getInt64(0))
        }
        
        return resultStatement
    }
    
    private func updateStatement(_ table: ValueBoxTable, key: ValueBoxKey, value: MemoryBuffer) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        checkTableKey(table, key)
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.updateStatements[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("UPDATE t\(table.id) SET value=? WHERE key=?") else {
                return nil
            }
            self.updateStatements[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()

        resultStatement.bind(1, data: value.memory, length: value.length)
        switch table.keyType {
            case .binary:
                resultStatement.bind(2, data: key.memory, length: key.length)
            case .int64:
                resultStatement.bind(2, number: key.getInt64(0))
        }
        
        return resultStatement
    }
    
    private func insertOrReplaceStatement(_ table: SqliteValueBoxTable, key: ValueBoxKey, value: MemoryBuffer) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        checkTableKey(table.table, key)
        
        let resultStatement: SqlitePreparedStatement
        
        if table.table.keyType == .int64 || table.hasPrimaryKey {
            if let statement = self.insertOrReplacePrimaryKeyStatements[table.table.id] {
                resultStatement = statement
            } else {
                guard let preparedStatement = self.prepareStatement("INSERT INTO t\(table.table.id) (key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value") else {
                    return nil
                }
                self.insertOrReplacePrimaryKeyStatements[table.table.id] = preparedStatement
                resultStatement = preparedStatement
            }
        } else {
            if let statement = self.insertOrReplaceIndexKeyStatements[table.table.id] {
                resultStatement = statement
            } else {
                guard let preparedStatement = self.prepareStatement("INSERT INTO t\(table.table.id) (key, value) VALUES(?, ?)") else {
                    return nil
                }
                self.insertOrReplaceIndexKeyStatements[table.table.id] = preparedStatement
                resultStatement = preparedStatement
            }
        }
        
        resultStatement.reset()
        
        switch table.table.keyType {
            case .binary:
                resultStatement.bind(1, data: key.memory, length: key.length)
            case .int64:
                resultStatement.bind(1, number: key.getInt64(0))
        }
        if value.length == 0 {
            resultStatement.bindNull(2)
        } else {
            resultStatement.bind(2, data: value.memory, length: value.length)
        }
        
        return resultStatement
    }
    
    private func insertOrIgnoreStatement(_ table: SqliteValueBoxTable, key: ValueBoxKey, value: MemoryBuffer) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        checkTableKey(table.table, key)
        
        let resultStatement: SqlitePreparedStatement
        
        if table.table.keyType == .int64 || table.hasPrimaryKey {
            if let statement = self.insertOrIgnorePrimaryKeyStatements[table.table.id] {
                resultStatement = statement
            } else {
                guard let preparedStatement = self.prepareStatement("INSERT INTO t\(table.table.id) (key, value) VALUES(?, ?) ON CONFLICT(key) DO NOTHING") else {
                    return nil
                }
                self.insertOrIgnorePrimaryKeyStatements[table.table.id] = preparedStatement
                resultStatement = preparedStatement
            }
        } else {
            if let statement = self.insertOrIgnoreIndexKeyStatements[table.table.id] {
                resultStatement = statement
            } else {
                guard let preparedStatement = self.prepareStatement("INSERT INTO t\(table.table.id) (key, value) VALUES(?, ?)") else {
                    return nil
                }
                self.insertOrIgnoreIndexKeyStatements[table.table.id] = preparedStatement
                resultStatement = preparedStatement
            }
        }
        
        resultStatement.reset()
        
        switch table.table.keyType {
            case .binary:
                resultStatement.bind(1, data: key.memory, length: key.length)
            case .int64:
                resultStatement.bind(1, number: key.getInt64(0))
        }
        if value.length == 0 {
            resultStatement.bindNull(2)
        } else {
            resultStatement.bind(2, data: value.memory, length: value.length)
        }
        
        return resultStatement
    }
    
    private func deleteStatement(_ table: ValueBoxTable, key: ValueBoxKey) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        checkTableKey(table, key)
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.deleteStatements[table.id] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("DELETE FROM t\(table.id) WHERE key=?") else {
                return nil
            }
            self.deleteStatements[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        switch table.keyType {
            case .binary:
                resultStatement.bind(1, data: key.memory, length: key.length)
            case .int64:
                resultStatement.bind(1, number: key.getInt64(0))
        }
        
        return resultStatement
    }
    
    private func copyStatement(fromTable: ValueBoxTable, fromKey: ValueBoxKey, toTable: ValueBoxTable, toKey: ValueBoxKey) -> SqlitePreparedStatement? {
        precondition(self.queue.isCurrent())
        guard self.checkTable(fromTable) != nil, self.checkTable(toTable) != nil else {
            return nil
        }
        checkTableKey(fromTable, fromKey)
        checkTableKey(toTable, toKey)
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.copyStatements[TablePairKey(table1: fromTable.id, table2: toTable.id)] {
            resultStatement = statement
        } else {
            guard let preparedStatement = self.prepareStatement("INSERT INTO t\(toTable.id) (key, value) SELECT ?, t\(fromTable.id).value FROM t\(fromTable.id) WHERE t\(fromTable.id).key=?") else {
                return nil
            }
            self.copyStatements[TablePairKey(table1: fromTable.id, table2: toTable.id)] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        switch toTable.keyType {
            case .binary:
                resultStatement.bind(1, data: toKey.memory, length: toKey.length)
            case .int64:
                resultStatement.bind(1, number: toKey.getInt64(0))
        }
        
        switch fromTable.keyType {
            case .binary:
                resultStatement.bind(2, data: fromKey.memory, length: fromKey.length)
            case .int64:
                resultStatement.bind(2, number: fromKey.getInt64(0))
        }
        
        return resultStatement
    }
    
    private func fullTextInsertStatement(_ table: ValueBoxFullTextTable, collectionId: Data, itemId: Data, contents: Data, tags: Data) -> SqlitePreparedStatement {
        precondition(self.queue.isCurrent())
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.fullTextInsertStatements[table.id] {
            resultStatement = statement
        } else {
            var statement: OpaquePointer? = nil
            let status = sqlite3_prepare_v3(self.database.handle, "INSERT INTO ft\(table.id) (collectionId, itemId, contents, tags) VALUES(?, ?, ?, ?)", -1, SQLITE_PREPARE_PERSISTENT, &statement, nil)
            precondition(status == SQLITE_OK)
            let preparedStatement = SqlitePreparedStatement(statement: statement)
            self.fullTextInsertStatements[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        collectionId.withUnsafeBytes { rawBytes -> Void in
            let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
            resultStatement.bindText(1, data: bytes, length: collectionId.count)
        }
        
        itemId.withUnsafeBytes { rawBytes -> Void in
            let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
            resultStatement.bindText(2, data: bytes, length: itemId.count)
        }
        
        contents.withUnsafeBytes { rawBytes -> Void in
            let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
            resultStatement.bindText(3, data: bytes, length: contents.count)
        }
        
        tags.withUnsafeBytes { rawBytes -> Void in
            let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
            resultStatement.bindText(4, data: bytes, length: tags.count)
        }
        
        return resultStatement
    }
    
    private func fullTextDeleteStatement(_ table: ValueBoxFullTextTable, itemId: Data) -> SqlitePreparedStatement {
        precondition(self.queue.isCurrent())
        
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.fullTextDeleteStatements[table.id] {
            resultStatement = statement
        } else {
            var statement: OpaquePointer? = nil
            let status = sqlite3_prepare_v3(self.database.handle, "DELETE FROM ft\(table.id) WHERE itemId=?", -1, SQLITE_PREPARE_PERSISTENT, &statement, nil)
            precondition(status == SQLITE_OK)
            let preparedStatement = SqlitePreparedStatement(statement: statement)
            self.fullTextDeleteStatements[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        itemId.withUnsafeBytes { rawBytes -> Void in
            let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
            resultStatement.bindText(1, data: bytes, length: itemId.count)
        }
        
        return resultStatement
    }
    
    private func fullTextMatchGlobalStatement(_ table: ValueBoxFullTextTable, contents: Data) -> SqlitePreparedStatement {
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.fullTextMatchGlobalStatements[table.id] {
            resultStatement = statement
        } else {
            var statement: OpaquePointer? = nil
            let status = sqlite3_prepare_v3(self.database.handle, "SELECT collectionId, itemId FROM ft\(table.id) WHERE ft\(table.id) MATCH 'contents:\"' || ? || '\"'", -1, SQLITE_PREPARE_PERSISTENT, &statement, nil)
            if status != SQLITE_OK {
                self.printError()
                assertionFailure()
            }
            let preparedStatement = SqlitePreparedStatement(statement: statement)
            self.fullTextMatchGlobalStatements[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        contents.withUnsafeBytes { rawBytes -> Void in
            let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
            resultStatement.bindText(1, data: bytes, length: contents.count)
        }
        
        return resultStatement
    }
    
    private func fullTextMatchCollectionStatement(_ table: ValueBoxFullTextTable, collectionId: Data, contents: Data) -> SqlitePreparedStatement {
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.fullTextMatchCollectionStatements[table.id] {
            resultStatement = statement
        } else {
            var statement: OpaquePointer? = nil
            let status = sqlite3_prepare_v3(self.database.handle, "SELECT collectionId, itemId FROM ft\(table.id) WHERE ft\(table.id) MATCH 'contents:\"' || ? || '\" AND collectionId:\"' || ? || '\"'", -1, SQLITE_PREPARE_PERSISTENT, &statement, nil)
            precondition(status == SQLITE_OK)
            let preparedStatement = SqlitePreparedStatement(statement: statement)
            self.fullTextMatchCollectionStatements[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        contents.withUnsafeBytes { rawBytes -> Void in
            let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
            resultStatement.bindText(1, data: bytes, length: contents.count)
        }
        
        collectionId.withUnsafeBytes { rawBytes -> Void in
            let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
            resultStatement.bindText(2, data: bytes, length: collectionId.count)
        }
        
        return resultStatement
    }
    
    private func fullTextMatchCollectionTagsStatement(_ table: ValueBoxFullTextTable, collectionId: Data, contents: Data, tags: Data) -> SqlitePreparedStatement {
        let resultStatement: SqlitePreparedStatement
        
        if let statement = self.fullTextMatchCollectionTagsStatements[table.id] {
            resultStatement = statement
        } else {
            var statement: OpaquePointer? = nil
            let status = sqlite3_prepare_v3(self.database.handle, "SELECT collectionId, itemId FROM ft\(table.id) WHERE ft\(table.id) MATCH 'contents:\"' || ? || '\" AND collectionId:\"' || ? || '\" AND tags:\"' || ? || '\"'", -1, SQLITE_PREPARE_PERSISTENT, &statement, nil)
            precondition(status == SQLITE_OK)
            let preparedStatement = SqlitePreparedStatement(statement: statement)
            self.fullTextMatchCollectionTagsStatements[table.id] = preparedStatement
            resultStatement = preparedStatement
        }
        
        resultStatement.reset()
        
        contents.withUnsafeBytes { rawBytes -> Void in
            let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
            resultStatement.bindText(1, data: bytes, length: contents.count)
        }
        
        collectionId.withUnsafeBytes { rawBytes -> Void in
            let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
            resultStatement.bindText(2, data: bytes, length: collectionId.count)
        }
        
        tags.withUnsafeBytes { rawBytes -> Void in
            let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
            resultStatement.bindText(3, data: bytes, length: tags.count)
        }
        
        return resultStatement
    }
    
    public func getDatabaseSize() -> Int {
        precondition(self.queue.isCurrent())
        
        guard let pageSize = self.pageSize else {
            return 0
        }
        
        let preparedStatement: SqlitePreparedStatement
        if let current = self.preparedPageCountStatement {
            preparedStatement = current
        } else {
            guard let statement = self.prepareStatement("PRAGMA page_count") else {
                return 0
            }
            preparedStatement = statement
            self.preparedPageCountStatement = preparedStatement
        }
        
        preparedStatement.reset()
        
        let _ = preparedStatement.step(handle: database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap)
        let value = preparedStatement.int64At(0)
        
        return Int(value) * pageSize
    }
    
    public func get(_ table: ValueBoxTable, key: ValueBoxKey) -> ReadBuffer? {
        precondition(self.queue.isCurrent())
        if let _ = self.tables[table.id], let statement = self.getStatement(table, key: key) {
            var buffer: ReadBuffer?
            
            while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
                buffer = statement.valueAt(0)
                break
            }
            
            statement.reset()
            
            return buffer
        }
        
        withExtendedLifetime(key, {})
        
        return nil
    }
    
    public func read(_ table: ValueBoxTable, key: ValueBoxKey, _ process: (Int, (UnsafeMutableRawPointer, Int, Int) -> Void) -> Void) {
        precondition(self.queue.isCurrent())
        if let _ = self.tables[table.id], let statement = self.getRowIdStatement(table, key: key) {
            
            if statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
                let rowId = statement.int64At(0)
                var blobHandle: OpaquePointer?
                sqlite3_blob_open(database.handle, "main", "t\(table.id)", "value", rowId, 0, &blobHandle)
                if let blobHandle = blobHandle {
                    let length = sqlite3_blob_bytes(blobHandle)
                    process(Int(length), { buffer, offset, length in
                        sqlite3_blob_read(blobHandle, buffer, Int32(length), Int32(offset))
                    })
                    sqlite3_blob_close(blobHandle)
                }
            }
            statement.reset()
        }
    }
    
    public func readWrite(_ table: ValueBoxTable, key: ValueBoxKey, _ process: (Int, (UnsafeMutableRawPointer, Int, Int) -> Void, (UnsafeRawPointer, Int, Int) -> Void) -> Void) {
        precondition(self.queue.isCurrent())
        if let _ = self.tables[table.id], let statement = self.getRowIdStatement(table, key: key) {
            
            if statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
                let rowId = statement.int64At(0)
                var blobHandle: OpaquePointer?
                sqlite3_blob_open(database.handle, "main", "t\(table.id)", "value", rowId, 1, &blobHandle)
                if let blobHandle = blobHandle {
                    let length = sqlite3_blob_bytes(blobHandle)
                    process(Int(length), { buffer, offset, length in
                        sqlite3_blob_read(blobHandle, buffer, Int32(length), Int32(offset))
                    }, { buffer, offset, length in
                        sqlite3_blob_write(blobHandle, buffer, Int32(length), Int32(offset))
                    })
                    sqlite3_blob_close(blobHandle)
                }
            }
            statement.reset()
        }
    }
    
    public func exists(_ table: ValueBoxTable, key: ValueBoxKey) -> Bool {
        precondition(self.queue.isCurrent())
        var result = false
        if let _ = self.tables[table.id], let statement = self.existsStatement(table, key: key) {
            result = statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap)
            statement.reset()
        }
        withExtendedLifetime(key, {})
        return result
    }
    
    public func range(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey, values: (ValueBoxKey, ReadBuffer) -> Bool, limit: Int) {
        precondition(self.queue.isCurrent())
        if start == end {
            return
        }
        
        if let _ = self.tables[table.id] {
            let preparedStatement: SqlitePreparedStatement?
            
            switch table.keyType {
                case .binary:
                    if start < end {
                        if limit <= 0 {
                            preparedStatement = self.rangeValueAscStatementNoLimit(table, start: start, end: end)
                        } else {
                            preparedStatement = self.rangeValueAscStatementLimit(table, start: start, end: end, limit: limit)
                        }
                    } else {
                        if limit <= 0 {
                            preparedStatement = self.rangeValueDescStatementNoLimit(table, start: end, end: start)
                        } else {
                            preparedStatement = self.rangeValueDescStatementLimit(table, start: end, end: start, limit: limit)
                        }
                    }
                    
                    guard let statement = preparedStatement else {
                        break
                    }
                    while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
                        let key = statement.keyAt(0)
                        let value = statement.valueAt(1)
                        
                        if !values(key, value) {
                            break
                        }
                    }
                    
                    statement.reset()
                case .int64:
                    checkTableKey(table, start)
                    checkTableKey(table, end)
                    if start.getInt64(0) < end.getInt64(0) {
                        if limit <= 0 {
                            preparedStatement = self.rangeValueAscStatementNoLimit(table, start: start, end: end)
                        } else {
                            preparedStatement = self.rangeValueAscStatementLimit(table, start: start, end: end, limit: limit)
                        }
                    } else {
                        if limit <= 0 {
                            preparedStatement = self.rangeValueDescStatementNoLimit(table, start: end, end: start)
                        } else {
                            preparedStatement = self.rangeValueDescStatementLimit(table, start: end, end: start, limit: limit)
                        }
                    }
                    
                    guard let statement = preparedStatement else {
                        break
                    }
                    while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
                        let key = statement.int64KeyAt(0)
                        let value = statement.valueAt(1)
                        
                        if !values(key, value) {
                            break
                        }
                    }
                    
                    statement.reset()
            }
        }
        
        withExtendedLifetime(start, {})
        withExtendedLifetime(end, {})
    }
    
    // One query without LIMIT: rows are read lazily in key order, so returning false from the
    // callback ends the scan. A LIMIT query restarted from the last key seeked once per batch.
    public func filteredRange(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey, values: (ValueBoxKey, ReadBuffer) -> ValueBoxFilterResult, limit: Int) {
        precondition(self.queue.isCurrent())
        var acceptedCount = 0
        self.range(table, start: start, end: end, values: { key, value in
            switch values(key, value) {
            case .accept:
                acceptedCount += 1
                return limit <= 0 || acceptedCount < limit
            case .skip:
                return true
            case .stop:
                return false
            }
        }, limit: 0)
    }
    
    public func filteredRange(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey, keys: (ValueBoxKey) -> ValueBoxFilterResult, limit: Int) {
        precondition(self.queue.isCurrent())
        var acceptedCount = 0
        self.range(table, start: start, end: end, keys: { key in
            switch keys(key) {
            case .accept:
                acceptedCount += 1
                return limit <= 0 || acceptedCount < limit
            case .skip:
                return true
            case .stop:
                return false
            }
        }, limit: 0)
    }
    
    public func range(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey, keys: (ValueBoxKey) -> Bool, limit: Int) {
        precondition(self.queue.isCurrent())
        if let _ = self.tables[table.id] {
            let preparedStatement: SqlitePreparedStatement?
            
            switch table.keyType {
                case .binary:
                    if start < end {
                        if limit <= 0 {
                            preparedStatement = self.rangeKeyAscStatementNoLimit(table, start: start, end: end)
                        } else {
                            preparedStatement = self.rangeKeyAscStatementLimit(table, start: start, end: end, limit: limit)
                        }
                    } else {
                        if limit <= 0 {
                            preparedStatement = self.rangeKeyDescStatementNoLimit(table, start: end, end: start)
                        } else {
                            preparedStatement = self.rangeKeyDescStatementLimit(table, start: end, end: start, limit: limit)
                        }
                    }
                    
                    guard let statement = preparedStatement else {
                        break
                    }
                    while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
                        let key = statement.keyAt(0)
                        
                        if !keys(key) {
                            break
                        }
                    }
                    
                    statement.reset()
                case .int64:
                    checkTableKey(table, start)
                    checkTableKey(table, end)
                    if start.getInt64(0) < end.getInt64(0) {
                        if limit <= 0 {
                            preparedStatement = self.rangeKeyAscStatementNoLimit(table, start: start, end: end)
                        } else {
                            preparedStatement = self.rangeKeyAscStatementLimit(table, start: start, end: end, limit: limit)
                        }
                    } else {
                        if limit <= 0 {
                            preparedStatement = self.rangeKeyDescStatementNoLimit(table, start: end, end: start)
                        } else {
                            preparedStatement = self.rangeKeyDescStatementLimit(table, start: end, end: start, limit: limit)
                        }
                    }
                    
                    guard let statement = preparedStatement else {
                        break
                    }
                    while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
                        let key = statement.int64KeyAt(0)
                        
                        if !keys(key) {
                            break
                        }
                    }
                    
                    statement.reset()
            }
        }
        
        withExtendedLifetime(start, {})
        withExtendedLifetime(end, {})
    }
    
    public func scan(_ table: ValueBoxTable, values: (ValueBoxKey, ReadBuffer) -> Bool) {
        precondition(self.queue.isCurrent())
        
        if let _ = self.tables[table.id] {
            guard let statement = self.scanStatement(table) else {
                return
            }
            
            while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
                let key = statement.keyAt(0)
                let value = statement.valueAt(1)
                
                if !values(key, value) {
                    break
                }
            }
            
            statement.reset()
        }
    }
    
    public func scan(_ table: ValueBoxTable, keys: (ValueBoxKey) -> Bool) {
        precondition(self.queue.isCurrent())
        
        if let _ = self.tables[table.id] {
            guard let statement = self.scanKeysStatement(table) else {
                return
            }
            
            while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
                let key = statement.keyAt(0)
                
                if !keys(key) {
                    break
                }
            }
            
            statement.reset()
        }
    }
    
    public func scanInt64(_ table: ValueBoxTable, values: (Int64, ReadBuffer) -> Bool) {
        precondition(self.queue.isCurrent())
        
        if let _ = self.tables[table.id] {
            guard let statement = self.scanStatement(table) else {
                return
            }
            
            while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
                let key = statement.int64KeyValueAt(0)
                let value = statement.valueAt(1)
                
                if !values(key, value) {
                    break
                }
            }
            
            statement.reset()
        }
    }
    
    public func scanInt64(_ table: ValueBoxTable, keys: (Int64) -> Bool) {
        precondition(self.queue.isCurrent())
        
        if let _ = self.tables[table.id] {
            guard let statement = self.scanKeysStatement(table) else {
                return
            }
            
            while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
                let key = statement.int64KeyValueAt(0)
                
                if !keys(key) {
                    break
                }
            }
            
            statement.reset()
        }
    }
    
    public func set(_ table: ValueBoxTable, key: ValueBoxKey, value: MemoryBuffer) {
        precondition(self.queue.isCurrent())
        guard let sqliteTable = self.checkTable(table) else {
            return
        }
        
        let statement: SqlitePreparedStatement?
        if sqliteTable.hasPrimaryKey {
            statement = self.insertOrReplaceStatement(sqliteTable, key: key, value: value)
        } else if self.exists(table, key: key) {
            statement = self.updateStatement(table, key: key, value: value)
        } else {
            statement = self.insertOrReplaceStatement(sqliteTable, key: key, value: value)
        }
        if let statement {
            while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
            }
            statement.reset()
        }
    }
    
    public func setOrIgnore(_ table: ValueBoxTable, key: ValueBoxKey, value: MemoryBuffer) {
        precondition(self.queue.isCurrent())
        guard let sqliteTable = self.checkTable(table) else {
            return
        }
        
        let statement: SqlitePreparedStatement?
        if sqliteTable.hasPrimaryKey {
            statement = self.insertOrIgnoreStatement(sqliteTable, key: key, value: value)
        } else if self.exists(table, key: key) {
            statement = self.updateStatement(table, key: key, value: value)
        } else {
            statement = self.insertOrReplaceStatement(sqliteTable, key: key, value: value)
        }
        if let statement {
            while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
            }
            statement.reset()
        }
    }
    
    public func remove(_ table: ValueBoxTable, key: ValueBoxKey, secure: Bool) {
        precondition(self.queue.isCurrent())
        if let _ = self.tables[table.id] {
            if secure != self.secureDeleteEnabled {
                self.secureDeleteEnabled = secure
                let result = database.execute("PRAGMA secure_delete=\(secure ? 1 : 0)")
                precondition(result || self.isDisposable)
            }
            
            guard let statement = self.deleteStatement(table, key: key) else {
                return
            }
            while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
            }
            statement.reset()
        }
    }
    
    public func removeRange(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey) {
        precondition(self.queue.isCurrent())
        if let _ = self.tables[table.id] {
            guard let statement = self.rangeDeleteStatement(table, start: min(start, end), end: max(start, end)) else {
                return
            }
            while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
            }
            statement.reset()
        }
    }
    
    public func copy(fromTable: ValueBoxTable, fromKey: ValueBoxKey, toTable: ValueBoxTable, toKey: ValueBoxKey) {
        precondition(self.queue.isCurrent())
        if let _ = self.tables[fromTable.id] {
            guard let statement = self.copyStatement(fromTable: fromTable, fromKey: fromKey, toTable: toTable, toKey: toKey) else {
                return
            }
            while statement.step(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
            }
            statement.reset()
        }
    }
    
    public func renameTable(_ table: ValueBoxTable, to toTable: ValueBoxTable) {
        precondition(self.queue.isCurrent())
        guard let sqliteTable = self.checkTable(table) else {
            return
        }
        let resultCode = database.execute("ALTER TABLE t\(table.id) RENAME TO t\(toTable.id)")
        precondition(resultCode || self.isDisposable)
        if !resultCode {
            return
        }
        self.tables[toTable.id] = SqliteValueBoxTable(table: ValueBoxTable(id: toTable.id, keyType: sqliteTable.table.keyType, compactValuesOnCreation: sqliteTable.table.compactValuesOnCreation), hasPrimaryKey: sqliteTable.hasPrimaryKey)
        self.tables.removeValue(forKey: table.id)
    }
    
    public func fullTextMatch(_ table: ValueBoxFullTextTable, collectionId: String?, query: String, tags: String?, values: (String, String) -> Bool) {
        precondition(self.queue.isCurrent())
        if let _ = self.fullTextTables[table.id] {
            guard let queryData = query.data(using: .utf8) else {
                return
            }
            
            self.runFullTextStatement(table, makeStatement: {
                var statement: SqlitePreparedStatement?
                if let collectionId = collectionId {
                    if let collectionIdData = collectionId.data(using: .utf8) {
                        if let tags = tags {
                            if let tagsData = tags.data(using: .utf8) {
                                statement = self.fullTextMatchCollectionTagsStatement(table, collectionId: collectionIdData, contents: queryData, tags: tagsData)
                            }
                        } else {
                            statement = self.fullTextMatchCollectionStatement(table, collectionId: collectionIdData, contents: queryData)
                        }
                    }
                } else {
                    statement = self.fullTextMatchGlobalStatement(table, contents: queryData)
                }
                return statement
            }, row: { statement in
                let resultCollectionId = statement.stringAt(0)
                let resultItemId = statement.stringAt(1)
                
                if let resultCollectionId = resultCollectionId, let resultItemId = resultItemId {
                    return values(resultCollectionId, resultItemId)
                } else {
                    assertionFailure()
                    return true
                }
            })
        }
    }

    /// Steps a statement on an FTS5 table. After SQLITE_CORRUPT_VTAB the owner rebuilds the
    /// index and runs the statement once more, unless it had already returned rows.
    private func runFullTextStatement(_ table: ValueBoxFullTextTable, makeStatement: () -> SqlitePreparedStatement?, row: (SqlitePreparedStatement) -> Bool) {
        while true {
            guard let statement = makeStatement() else {
                return
            }
            var deliveredRows = false
            var indexIsCorrupt = false
            stepping: while true {
                switch statement.stepFullText(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
                case .row:
                    deliveredRows = true
                    if !row(statement) {
                        break stepping
                    }
                case .done, .failed:
                    break stepping
                case .corruptIndex:
                    indexIsCorrupt = true
                    break stepping
                }
            }
            statement.reset()
            if indexIsCorrupt && self.rebuildFullTextIndex(table) && !deliveredRows {
                continue
            }
            return
        }
    }

    /// Rebuilds an FTS5 index from its content table, at most once per table and connection, so
    /// a damaged search index costs a rebuild instead of the whole account database. Runs
    /// between statements, inside the caller's transaction. Returns whether it rebuilt.
    private func rebuildFullTextIndex(_ table: ValueBoxFullTextTable) -> Bool {
        if self.rebuiltFullTextTables.contains(table.id) {
            postboxLog("SqliteValueBox: ft\(table.id) is corrupt again after a rebuild, leaving it")
            return false
        }
        self.rebuiltFullTextTables.insert(table.id)
        postboxLog("SqliteValueBox: rebuilding the corrupt full-text index ft\(table.id)")
        var statement: OpaquePointer? = nil
        let status = sqlite3_prepare_v2(self.database.handle, "INSERT INTO ft\(table.id)(ft\(table.id)) VALUES('rebuild')", -1, &statement, nil)
        guard status == SQLITE_OK, statement != nil else {
            sqlite3_finalize(statement)
            postboxLog("SqliteValueBox: could not prepare the rebuild of ft\(table.id): \(status)")
            return false
        }
        let preparedStatement = SqlitePreparedStatement(statement: statement)
        // Any other error, plain SQLITE_CORRUPT included, takes the usual path.
        let result = preparedStatement.stepFullText(handle: self.database.handle, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap)
        preparedStatement.destroy()
        if case .done = result {
            postboxLog("SqliteValueBox: rebuilt ft\(table.id)")
            return true
        }
        postboxLog("SqliteValueBox: the rebuild of ft\(table.id) failed")
        return false
    }
    
    public func fullTextSet(_ table: ValueBoxFullTextTable, collectionId: String, itemId: String, contents: String, tags: String) {
        precondition(self.queue.isCurrent())
        self.checkFullTextTable(table)
        
        guard let collectionIdData = collectionId.data(using: .utf8), let itemIdData = itemId.data(using: .utf8), let contentsData = contents.data(using: .utf8), let tagsData = tags.data(using: .utf8) else {
            return
        }
        
        self.runFullTextStatement(table, makeStatement: {
            return self.fullTextInsertStatement(table, collectionId: collectionIdData, itemId: itemIdData, contents: contentsData, tags: tagsData)
        }, row: { _ in true })
    }
    
    public func fullTextRemove(_ table: ValueBoxFullTextTable, itemId: String, secure: Bool) {
        precondition(self.queue.isCurrent())
        if let _ = self.fullTextTables[table.id] {
            if secure != self.secureDeleteEnabled {
                self.secureDeleteEnabled = secure
                let result = database.execute("PRAGMA secure_delete=\(secure ? 1 : 0)")
                precondition(result)
            }
            
            guard let itemIdData = itemId.data(using: .utf8) else {
                return
            }
            
            self.runFullTextStatement(table, makeStatement: {
                return self.fullTextDeleteStatement(table, itemId: itemIdData)
            }, row: { _ in true })
        }
    }
    
    public func count(_ table: ValueBoxTable, start: ValueBoxKey, end: ValueBoxKey) -> Int {
        precondition(self.queue.isCurrent())
        guard let _ = self.checkTable(table), let statement = self.prepareStatement("SELECT COUNT(*) FROM t\(table.id) WHERE key > ? AND key < ?", persistent: false) else {
            return 0
        }
        switch table.keyType {
            case .binary:
                statement.bind(1, data: start.memory, length: start.length)
            case .int64:
                statement.bind(1, number: start.getInt64(0))
        }
        switch table.keyType {
            case .binary:
                statement.bind(2, data: end.memory, length: end.length)
            case .int64:
                statement.bind(2, number: end.getInt64(0))
        }
        
        var result = 0
        while statement.step(handle: database.handle, true, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
            let value = statement.int32At(0)
            result = Int(value)
        }
        statement.reset()
        statement.destroy()
        return result
    }
    
    public func count(_ table: ValueBoxTable) -> Int {
        precondition(self.queue.isCurrent())
        guard let _ = self.checkTable(table), let statement = self.prepareStatement("SELECT COUNT(*) FROM t\(table.id)", persistent: false) else {
            return 0
        }
        
        var result = 0
        while statement.step(handle: database.handle, true, pathToRemoveOnError: self.pathToRemoveOnError, mayTrap: self.mayTrap) {
            let value = statement.int32At(0)
            result = Int(value)
        }
        statement.reset()
        statement.destroy()
        return result
    }
    
    private func clearStatements() {
        precondition(self.queue.isCurrent())
        for (_, statement) in self.getStatements {
            statement.destroy()
        }
        self.getStatements.removeAll()
        
        for (_, statement) in self.getRowIdStatements {
            statement.destroy()
        }
        self.getRowIdStatements.removeAll()
        
        for (_, statement) in self.rangeKeyAscStatementsLimit {
            statement.destroy()
        }
        self.rangeKeyAscStatementsLimit.removeAll()
        
        for (_, statement) in self.rangeKeyAscStatementsNoLimit {
            statement.destroy()
        }
        self.rangeKeyAscStatementsNoLimit.removeAll()
        
        for (_, statement) in self.rangeKeyDescStatementsLimit {
            statement.destroy()
        }
        self.rangeKeyDescStatementsLimit.removeAll()
        
        for (_, statement) in self.rangeKeyDescStatementsNoLimit {
            statement.destroy()
        }
        self.rangeKeyDescStatementsNoLimit.removeAll()
        
        for (_, statement) in self.deleteRangeStatements {
            statement.destroy()
        }
        self.deleteRangeStatements.removeAll()
        
        for (_, statement) in self.rangeValueAscStatementsLimit {
            statement.destroy()
        }
        self.rangeValueAscStatementsLimit.removeAll()
        
        for (_, statement) in self.rangeValueAscStatementsNoLimit {
            statement.destroy()
        }
        self.rangeValueAscStatementsNoLimit.removeAll()
        
        for (_, statement) in self.rangeValueDescStatementsLimit {
            statement.destroy()
        }
        self.rangeValueDescStatementsLimit.removeAll()
        
        for (_, statement) in self.rangeValueDescStatementsNoLimit {
            statement.destroy()
        }
        self.rangeValueDescStatementsNoLimit.removeAll()
        
        for (_, statement) in self.scanStatements {
            statement.destroy()
        }
        self.scanStatements.removeAll()
        
        for (_, statement) in self.scanKeysStatements {
            statement.destroy()
        }
        self.scanKeysStatements.removeAll()
        
        for (_, statement) in self.existsStatements {
            statement.destroy()
        }
        self.existsStatements.removeAll()
        
        for (_, statement) in self.updateStatements {
            statement.destroy()
        }
        self.updateStatements.removeAll()
        
        for (_, statement) in self.insertOrReplaceIndexKeyStatements {
            statement.destroy()
        }
        self.insertOrReplaceIndexKeyStatements.removeAll()
        
        for (_, statement) in self.insertOrReplacePrimaryKeyStatements {
            statement.destroy()
        }
        self.insertOrReplacePrimaryKeyStatements.removeAll()
        
        for (_, statement) in self.insertOrIgnoreIndexKeyStatements {
            statement.destroy()
        }
        self.insertOrIgnoreIndexKeyStatements.removeAll()
        
        for (_, statement) in self.insertOrIgnorePrimaryKeyStatements {
            statement.destroy()
        }
        self.insertOrIgnorePrimaryKeyStatements.removeAll()
        
        for (_, statement) in self.deleteStatements {
            statement.destroy()
        }
        self.deleteStatements.removeAll()
        
        for (_, statement) in self.copyStatements {
            statement.destroy()
        }
        self.copyStatements.removeAll()
        
        for (_, statement) in self.fullTextInsertStatements {
            statement.destroy()
        }
        self.fullTextInsertStatements.removeAll()
        
        for (_, statement) in self.fullTextDeleteStatements {
            statement.destroy()
        }
        self.fullTextDeleteStatements.removeAll()
        
        for (_, statement) in self.fullTextMatchGlobalStatements {
            statement.destroy()
        }
        self.fullTextMatchGlobalStatements.removeAll()
        
        for (_, statement) in self.fullTextMatchCollectionStatements {
            statement.destroy()
        }
        self.fullTextMatchCollectionStatements.removeAll()
        
        for (_, statement) in self.fullTextMatchCollectionTagsStatements {
            statement.destroy()
        }
        self.fullTextMatchCollectionTagsStatements.removeAll()
        
        if let preparedPageCountStatement = self.preparedPageCountStatement {
            self.preparedPageCountStatement = nil
            preparedPageCountStatement.destroy()
        }
        if let beginStatement = self.beginStatement {
            self.beginStatement = nil
            beginStatement.destroy()
        }
        if let commitStatement = self.commitStatement {
            self.commitStatement = nil
            commitStatement.destroy()
        }
    }
    
    public func removeAllFromTable(_ table: ValueBoxTable) {
        precondition(self.queue.isCurrent())
        let _ = self.database.execute("DELETE FROM t\(table.id)")
    }
    
    public func removeTable(_ table: ValueBoxTable) {
        precondition(self.queue.isCurrent())
        let _ = self.database.execute("DROP TABLE t\(table.id)")
        self.tables.removeValue(forKey: table.id)
    }
    
    public func drop() {
        precondition(self.queue.isCurrent())
        self.clearStatements()
        
        if self.isReadOnly {
            postboxLogSync()
            preconditionFailure()
        }

        self.lock.lock()
        self.database = nil
        self.lock.unlock()
        
        postboxLog("dropping DB")

        SqliteValueBox.removeDatabaseFiles(databasePath: self.databasePath)
        
        self.database = self.openDatabase(encryptionParameters: self.encryptionParameters, isTemporary: self.isTemporary, isReadOnly: false, upgradeProgress: { _ in })
        
        tables.removeAll()
    }
    
    private func printError() {
        if let error = sqlite3_errmsg(self.database.handle), let str = NSString(utf8String: error) {
            print("SQL error \(str)")
        }
    }
    
    public func exportEncrypted(to exportBasePath: String, encryptionParameters: ValueBoxEncryptionParameters) {
        precondition(self.queue.isCurrent())
        self.exportEncrypted(database: self.database, to: exportBasePath, encryptionParameters: encryptionParameters)
    }
        
    private func exportEncrypted(database: Database, to exportBasePath: String, encryptionParameters: ValueBoxEncryptionParameters) {
        let _ = try? FileManager.default.createDirectory(atPath: exportBasePath, withIntermediateDirectories: true, attributes: nil)
        let exportFilePath = "\(exportBasePath)/db_sqlite"
        
        let hexKey = hexString(encryptionParameters.key.data + encryptionParameters.salt.data)
        
        precondition(encryptionParameters.salt.data.count == 16)
        precondition(encryptionParameters.key.data.count == 32)
        
        var resultCode = database.execute("ATTACH DATABASE '\(exportFilePath)' AS encrypted KEY \"x'\(hexKey)'\"")
        assert(resultCode)
        resultCode = database.execute("SELECT sqlcipher_export('encrypted')")
        assert(resultCode)
        // Nil only for a disposable database, which is never exported.
        let userVersion = self.getUserVersion(database) ?? 0
        resultCode = database.execute("PRAGMA encrypted.user_version=\(userVersion)")
        resultCode = database.execute("DETACH DATABASE encrypted")
        assert(resultCode)
    }
    
    private func reencryptOwnedDatabase(_ database: Database, path: String, sourceHexKey: String?, encryptionParameters: ValueBoxEncryptionParameters) -> Database? {
        if self.isReadOnly || !self.removeDatabaseOnError {
            postboxLogSync()
            preconditionFailure()
        }
        if self.inMemory {
            return database
        }

        let targetHexKey = SqliteValueBox.cipherHexKey(key: encryptionParameters.key, salt: encryptionParameters.salt)

        if let shortfall = SqliteValueBox.reencryptionSpaceShortfall(databasePath: path) {
            postboxLog("Reencryption skipped: it needs \(shortfall.required) bytes free, \(shortfall.available) available; keeping the database's current encryption")
            return database
        }

        let reopenKeys: [String?]
        if SqliteValueBox.closeConnection(database) {
            switch SqliteValueBox.reencryptDatabaseFile(databasePath: path, sourceHexKey: sourceHexKey, target: encryptionParameters) {
            case .reencrypted:
                reopenKeys = [targetHexKey, sourceHexKey]
            case let .failed(step, reason):
                postboxLog("Reencryption did not complete (\(step?.rawValue ?? "open"): \(reason)), keeping the database's current encryption")
                reopenKeys = [sourceHexKey, targetHexKey]
            }
        } else {
            postboxLog("Reencryption skipped: the connection could not be closed")
            return database
        }

        for hexKey in reopenKeys {
            switch SqliteValueBox.openCipherConnection(path: path, readOnly: false, hexKey: hexKey) {
            case let .success(reopened):
                switch SqliteValueBox.probeSchema(reopened) {
                case .readable:
                    postboxLog("Reopened the database \(hexKey == targetHexKey ? "with the current key" : (hexKey == nil ? "unencrypted" : "with the previous key"))")
                    return reopened
                case let .unavailable(code):
                    let _ = SqliteValueBox.closeConnection(reopened)
                    return self.failForUnavailableDatabase(code: code)
                case .unreadable:
                    let _ = SqliteValueBox.closeConnection(reopened)
                }
            case let .failure(openError):
                postboxLog("Couldn't reopen DB after reencryption: sqlite \(openError.code), errno \(openError.systemErrno)")
                return self.failForUnavailableDatabase(code: openError.code)
            }
        }
        postboxLog("The database opens with neither key after reencryption, files left untouched")
        return self.failForUnavailableDatabase(code: SQLITE_NOTADB)
    }
    
    /// Rebuilds the database file without its free pages. Never crashes: a busy database
    /// (another process, such as the notification extension, holding it), a full disk or an I/O
    /// error is logged and returned as `false`, and the database stays as it was.
    @discardableResult
    public func vacuum(caller: String = #function) -> Bool {
        precondition(self.queue.isCurrent())
        self.interruptGate.setMaintenanceRunning(true)
        defer {
            self.interruptGate.setMaintenanceRunning(false)
        }
        let startTime = CFAbsoluteTimeGetCurrent()
        let beforeStats = self.pageStats()
        // Flushed before the statement: VACUUM rewrites the whole file, and the app may be suspended while it runs.
        postboxLog("SqliteValueBox: VACUUM begin [\(self.databasePath)] from \(caller), \(beforeStats.map { "\($0.pageCount) pages of \($0.pageSize) bytes, \($0.freePageCount) free" } ?? "page counts unknown")")
        postboxLogSync()
        let vacuumCode = self.database.executeReturningCode("VACUUM")
        if vacuumCode != SQLITE_OK {
            postboxLog("SqliteValueBox: VACUUM failed: \(SqliteValueBox.describeVacuumFailure(vacuumCode)) (\(self.database.currentError() ?? "no message")) after \(String(format: "%.1f", CFAbsoluteTimeGetCurrent() - startTime)) s")
            postboxLogSync()
            return false
        }
        postboxLog("SqliteValueBox: VACUUM end [\(self.databasePath)] from \(caller) in \(String(format: "%.1f", CFAbsoluteTimeGetCurrent() - startTime)) s, \(self.pageStats().map { "\($0.pageCount) pages, \($0.freePageCount) free" } ?? "page counts unknown")")
        postboxLogSync()
        let checkpointCode = self.database.executeReturningCode("PRAGMA wal_checkpoint(TRUNCATE)")
        if checkpointCode != SQLITE_OK {
            // The VACUUM itself is committed; the WAL is truncated at a later checkpoint.
            postboxLog("SqliteValueBox: wal_checkpoint after VACUUM failed: \(SqliteValueBox.describeVacuumFailure(checkpointCode))")
        }
        return true
    }
    
    static func describeVacuumFailure(_ code: Int32) -> String {
        switch code & 0xff {
        case SQLITE_BUSY, SQLITE_LOCKED:
            return "database busy (\(code))"
        case SQLITE_FULL:
            return "disk full (\(code))"
        case SQLITE_IOERR:
            return "I/O error (\(code))"
        case SQLITE_READONLY:
            return "read-only database (\(code))"
        case SQLITE_NOMEM:
            return "out of memory (\(code))"
        case SQLITE_INTERRUPT:
            return "interrupted (\(code))"
        default:
            return "error \(code)"
        }
    }
    
    public struct PageStats: Equatable {
        public let pageCount: Int64
        public let freePageCount: Int64
        public let pageSize: Int64
        
        public var freeFraction: Double {
            return self.pageCount > 0 ? Double(self.freePageCount) / Double(self.pageCount) : 0.0
        }
    }
    
    private func pragmaInt64(_ name: String) -> Int64? {
        var statement: OpaquePointer? = nil
        defer {
            sqlite3_finalize(statement)
        }
        guard sqlite3_prepare_v2(self.database.handle, "PRAGMA \(name)", -1, &statement, nil) == SQLITE_OK else {
            return nil
        }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            return nil
        }
        return sqlite3_column_int64(statement, 0)
    }
    
    public func pageStats() -> PageStats? {
        precondition(self.queue.isCurrent())
        guard let pageCount = self.pragmaInt64("page_count"), let freePageCount = self.pragmaInt64("freelist_count"), let pageSize = self.pragmaInt64("page_size") else {
            return nil
        }
        return PageStats(pageCount: pageCount, freePageCount: freePageCount, pageSize: pageSize)
    }
    
    public enum ConditionalVacuumResult: Equatable {
        case vacuumed(before: PageStats, after: PageStats?)
        case notFragmented(PageStats)
        case insufficientDiskSpace(needed: Int64, available: Int64)
        case tooLarge(liveBytes: Int64, limit: Int64)
        case deferred
        case failed
    }
    
    /// VACUUMs only when at least `minFreeFraction` of the file is free pages, and only when the
    /// disk has room for the copy VACUUM writes (about the size of the live data, plus the WAL).
    public func vacuumIfFragmented(minFreeFraction: Double, availableDiskSpace: Int64?, maxLiveBytes: Int64? = nil, shouldProceed: () -> Bool = { true }) -> ConditionalVacuumResult {
        precondition(self.queue.isCurrent())
        guard let before = self.pageStats() else {
            postboxLog("SqliteValueBox: cannot read page counts")
            return .failed
        }
        if before.pageCount == 0 || before.freeFraction < minFreeFraction {
            postboxLog(String(format: "SqliteValueBox: not fragmented, %.1f MB, %.1f%% free pages (VACUUM from %.0f%%)", Double(before.pageCount * before.pageSize) / 1048576.0, before.freeFraction * 100.0, minFreeFraction * 100.0))
            return .notFragmented(before)
        }
        let needed = (before.pageCount - before.freePageCount) * before.pageSize * 2
        if let availableDiskSpace = availableDiskSpace, availableDiskSpace < needed {
            postboxLog("SqliteValueBox: skipping VACUUM, \(availableDiskSpace) bytes free, \(needed) needed")
            return .insufficientDiskSpace(needed: needed, available: availableDiskSpace)
        }
        let liveBytes = (before.pageCount - before.freePageCount) * before.pageSize
        if let maxLiveBytes = maxLiveBytes, liveBytes > maxLiveBytes {
            postboxLog("SqliteValueBox: skipping VACUUM, \(liveBytes) live bytes above the \(maxLiveBytes) cap")
            return .tooLarge(liveBytes: liveBytes, limit: maxLiveBytes)
        }
        if !shouldProceed() {
            return .deferred
        }
        if !self.vacuum(caller: "vacuumIfFragmented (nightly optimisation)") {
            return .failed
        }
        let after = self.pageStats()
        postboxLog("SqliteValueBox: VACUUM \(before.pageCount) -> \(after?.pageCount ?? -1) pages (\(before.freePageCount) free before)")
        return .vacuumed(before: before, after: after)
    }
}

private func hexString(_ data: Data) -> String {
    let hexString = NSMutableString()
    data.withUnsafeBytes { rawBytes -> Void in
        guard let baseAddress = rawBytes.baseAddress else {
            return
        }
        let bytes = baseAddress.assumingMemoryBound(to: UInt8.self)
        for i in 0 ..< data.count {
            hexString.appendFormat("%02x", UInt(bytes.advanced(by: i).pointee))
        }
    }
    
    return hexString as String
}

extension SqliteValueBox {
    /// Sum of one `sqlite3_stmt_status` counter over this connection's live statements (tests).
    func statementStatusTotal(_ counter: Int32) -> Int {
        precondition(self.queue.isCurrent())
        var total = 0
        var statement = sqlite3_next_stmt(self.database.handle, nil)
        while let current = statement {
            total += Int(sqlite3_stmt_status(current, counter, 0))
            statement = sqlite3_next_stmt(self.database.handle, current)
        }
        return total
    }
    
    func liveStatementSQL() -> [String] {
        precondition(self.queue.isCurrent())
        var result: [String] = []
        var statement = sqlite3_next_stmt(self.database.handle, nil)
        while let current = statement {
            if let sql = sqlite3_sql(current) {
                result.append(String(cString: sql))
            }
            statement = sqlite3_next_stmt(self.database.handle, current)
        }
        return result
    }
    
    func connectionIsSerialized() -> Bool {
        precondition(self.queue.isCurrent())
        return sqlite3_db_mutex(self.database.handle) != nil
    }

    func pragmaValue(_ name: String) -> String {
        return self.runPragma(self.database, name) ?? ""
    }
}
