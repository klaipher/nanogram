import Foundation
import SwiftSignalKit
import Postbox

public protocol AccountManagerTypes {
    associatedtype Attribute: AccountRecordAttribute
}

public typealias SharedPreferencesEntry = PreferencesEntry

private enum AccountManagerPasscodeMigrationTestError: LocalizedError {
    case unsupportedAccountManager
    case invalidAccessChallenge

    var errorDescription: String? {
        switch self {
        case .unsupportedAccountManager:
            return "Passcode migration tests require a writable, persistent account manager."
        case .invalidAccessChallenge:
            return "Passcode migration tests require a legacy passcode."
        }
    }
}

public struct AccountManagerAccessChallenge {
    public let prepare: (Bool) throws -> Void
    public let resolve: (PostboxAccessChallengeData?, Bool) throws -> PostboxAccessChallengeData?
    public let finishInitialization: () throws -> Void

    public init(
        prepare: @escaping (Bool) throws -> Void,
        resolve: @escaping (PostboxAccessChallengeData?, Bool) throws -> PostboxAccessChallengeData?,
        finishInitialization: @escaping () throws -> Void
    ) {
        self.prepare = prepare
        self.resolve = resolve
        self.finishInitialization = finishInitialization
    }
}

/// The line logged when the access challenge cannot be prepared at open. The error is typically a `PasscodeError`
/// (a case, or a keychain `OSStatus`); it can also be whatever the app's `resetLocalSecrets` closure or the credential
/// store's encode/load paths throw (Foundation or CryptoKit errors). None of these carry secret material.
func accessChallengePrepareFailedLogLine(error: Error) -> String {
    return "Access challenge installation initialization deferred: \(error)"
}

/// The line logged when the open-time resolve of the access challenge throws; the existing lock stays. The error
/// is typically a `PasscodeError`; the catch also covers `finishInitialization` and the cleanup it resumes, which go
/// through the credential store (Foundation or CryptoKit errors). None of these carry secret material.
///
/// Only an open that allows migration (the app, with its own state) defers one. The open-time resolve of an
/// extension (`isTemporary`) or of a read-only or in-memory open never migrates, and the line says only that it did
/// not resolve: such a process can still migrate later, in a transaction's `getAccessChallengeData` when its state is
/// the app's file, so the line makes no claim about that. The Notification Service fails here on most pushes, while
/// the device is locked (`keychain(-25308)`, errSecInteractionNotAllowed), so the error is logged to tell that apart
/// from a missing credential (`unavailable`) or another keychain status.
func accessChallengeResolveFailedLogLine(error: Error, allowMigration: Bool) -> String {
    if allowMigration {
        return "AccountManager: access challenge credential migration deferred: \(error)"
    } else {
        return "AccountManager: access challenge not resolved at open (open-time resolve without migration): \(error)"
    }
}

public struct AccountManagerModifier<Types: AccountManagerTypes> {
    public let getRecords: () -> [AccountRecord<Types.Attribute>]
    public let updateRecord: (AccountRecordId, (AccountRecord<Types.Attribute>?) -> (AccountRecord<Types.Attribute>?)) -> Void
    public let getCurrent: () -> (AccountRecordId, [Types.Attribute])?
    public let setCurrentId: (AccountRecordId) -> Void
    public let getCurrentAuth: () -> AuthAccountRecord<Types.Attribute>?
    public let createAuth: ([Types.Attribute]) -> AuthAccountRecord<Types.Attribute>?
    public let removeAuth: () -> Void
    public let createRecord: ([Types.Attribute]) -> AccountRecordId
    public let getSharedData: (ValueBoxKey) -> PreferencesEntry?
    public let updateSharedData: (ValueBoxKey, (PreferencesEntry?) -> PreferencesEntry?) -> Void
    public let getAccessChallengeData: () -> PostboxAccessChallengeData
    public let setAccessChallengeData: (PostboxAccessChallengeData) -> Void
    public let getVersion: () -> Int32?
    public let setVersion: (Int32) -> Void
    public let getNotice: (NoticeEntryKey) -> CodableEntry?
    public let setNotice: (NoticeEntryKey, CodableEntry?) -> Void
    public let clearNotices: () -> Void
    public let getStoredLoginTokens: () -> [Data]
    public let setStoredLoginTokens: ([Data]) -> Void
}

/// Whether reading a file failed because it does not exist (as opposed to permissions, data
/// protection or I/O).
private func isFileNotFoundError(_ error: Error) -> Bool {
    let error = error as NSError
    if error.domain == NSCocoaErrorDomain && (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError) {
        return true
    }
    if error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
        return true
    }
    return false
}

final class AccountManagerImpl<Types: AccountManagerTypes> {
    private let queue: Queue
    private let basePath: String
    private let stateFiles: AccountStateFiles
    private let atomicStatePath: String
    private let loginTokensPath: String
    private let temporarySessionId: Int64
    private let guardValueBox: ValueBox?
    private let valueBox: ValueBox
    private let canCleanPasscodeMetadata: Bool
    private let resolveAccessChallenge: (PostboxAccessChallengeData?, Bool) throws -> PostboxAccessChallengeData?
    
    private var tables: [Table] = []
    
    private var currentAtomicState: AccountManagerAtomicState<Types>
    private var currentAtomicStateUpdated = false
    /// An extension that found no usable atomic state holds one built in memory. That session never
    /// writes the atomic state or the legacy tables: the app's first launch decides from both whether
    /// it is a fresh installation, and resets the keychain's local secrets (an old passcode lock,
    /// wallet secrets) only then. Writing either would make it keep those secrets.
    private var isStateInMemoryOnly = false
    
    private let legacyMetadataTable: AccountManagerMetadataTable<Types.Attribute>
    private let legacyRecordTable: AccountManagerRecordTable<Types.Attribute>
    
    let sharedDataTable: AccountManagerSharedDataTable
    let noticeTable: NoticeTable
    
    private var currentRecordOperations: [AccountManagerRecordOperation<Types.Attribute>] = []
    private var currentMetadataOperations: [AccountManagerMetadataOperation<Types.Attribute>] = []
    
    private var currentUpdatedSharedDataKeys = Set<ValueBoxKey>()
    private var currentUpdatedNoticeEntryKeys = Set<NoticeEntryKey>()
    private var currentUpdatedAccessChallengeData: PostboxAccessChallengeData?
    
    private var recordsViews = Bag<(MutableAccountRecordsView<Types>, ValuePipe<AccountRecordsView<Types>>)>()
    
    private var sharedDataViews = Bag<(MutableAccountSharedDataView<Types>, ValuePipe<AccountSharedDataView<Types>>)>()
    private var noticeEntryViews = Bag<(MutableNoticeEntryView<Types>, ValuePipe<NoticeEntryView<Types>>)>()
    private var accessChallengeDataViews = Bag<(MutableAccessChallengeDataView, ValuePipe<AccessChallengeDataView>)>()
    
    /// The records as the app last wrote them, read without opening the database; nil when the
    /// file cannot be read or decoded. That is an ordinary state for the extensions that call
    /// this: no account was ever added, or the device was not unlocked since it started (the
    /// file is protected until then). Its caller, the Intents extension's widget handler, answers
    /// nil as no accounts. This used to `preconditionFailure()`, crashing the extension
    /// (Nanogram 13.1.1 (202611020509), MetricKit SIGTRAP in `WidgetIntentHandler.init`); upstream
    /// 13.5 fixed the same crash with this optional result, which replaced our `([], nil)`.
    static func getCurrentRecords(basePath: String, encryptionParameters: ValueBoxEncryptionParameters? = nil) -> (records: [AccountRecord<Types.Attribute>], currentId: AccountRecordId?)? {
        if encryptionParameters?.sessionProtection == nil && ValueBoxEncryptionParameters.requiresSessionProtection(basePath: basePath) {
            return nil
        }
        let atomicStatePath = "\(basePath)/atomic-state"
        do {
            let data = try AccountStateFiles(protection: encryptionParameters?.sessionProtection).read(atomicStatePath)
            let atomicState = try JSONDecoder().decode(AccountManagerAtomicState<Types>.self, from: data)
            return (atomicState.records.sorted(by: { $0.key.int64 < $1.key.int64 }).map({ $1 }), atomicState.currentRecordId)
        } catch let e {
            postboxLog("getCurrentRecords: no readable atomic state, reporting no accounts: \(e)")
            return nil
        }
    }
    
    static func databaseOpenParameters(isTemporary: Bool, isReadOnly: Bool, removeDatabaseOnError: Bool, encryptionParameters: ValueBoxEncryptionParameters?) -> (database: ValueBoxEncryptionParameters?, guardDatabase: ValueBoxEncryptionParameters?, guardRemoveDatabaseOnError: Bool) {
        guard let encryptionParameters = encryptionParameters else {
            return (nil, nil, removeDatabaseOnError && !isReadOnly)
        }
        let ownsDatabases = !isReadOnly && !isTemporary
        let parameters = encryptionParameters.withForceEncryptionIfNoSet(encryptionParameters.forceEncryptionIfNoSet && ownsDatabases)
        return (parameters, parameters, removeDatabaseOnError && ownsDatabases)
    }
    
    func mediaEncryptionKey(canCreate: Bool) -> MediaBoxEncryptionKey? {
        if let key = self.stateFiles.protection?.sessionMediaKey(scope: "accounts-metadata") {
            return key
        }
        if let key = self.legacyMetadataTable.getMediaEncryptionKey() {
            return key
        }
        if !canCreate || !MediaBox.encryptsNewMediaByDefault {
            return nil
        }
        var keyBytes = Data(count: 32)
        keyBytes.withUnsafeMutableBytes { bytes -> Void in
            arc4random_buf(bytes.baseAddress!, 32)
        }
        guard let key = MediaBoxEncryptionKey(id: max(1, arc4random()), key: keyBytes) else {
            return nil
        }
        self.valueBox.begin()
        self.legacyMetadataTable.setMediaEncryptionKey(key)
        self.valueBox.commit()
        guard let stored = self.legacyMetadataTable.getMediaEncryptionKey(), stored == key else {
            postboxLog("AccountManager: the media encryption key did not persist")
            return nil
        }
        return stored
    }

    fileprivate init?(queue: Queue, basePath: String, isTemporary: Bool, isReadOnly: Bool, useCaches: Bool, removeDatabaseOnError: Bool, temporarySessionId: Int64, accessChallenge: AccountManagerAccessChallenge, encryptionParameters: ValueBoxEncryptionParameters? = nil, failGracefully: Bool = false) {
        let startTime = CFAbsoluteTimeGetCurrent()
        
        self.queue = queue
        self.basePath = basePath
        if encryptionParameters?.sessionProtection == nil && ValueBoxEncryptionParameters.requiresSessionProtection(basePath: basePath) {
            return nil
        }
        self.stateFiles = AccountStateFiles(protection: encryptionParameters?.sessionProtection)
        self.atomicStatePath = "\(basePath)/atomic-state"
        self.loginTokensPath = "\(basePath)/login-tokens"
        self.temporarySessionId = temporarySessionId
        self.canCleanPasscodeMetadata = !isReadOnly && !isTemporary
        self.resolveAccessChallenge = accessChallenge.resolve
        let _ = try? FileManager.default.createDirectory(atPath: basePath, withIntermediateDirectories: true, attributes: nil)
        let openParameters = AccountManagerImpl<Types>.databaseOpenParameters(isTemporary: isTemporary, isReadOnly: isReadOnly, removeDatabaseOnError: removeDatabaseOnError, encryptionParameters: encryptionParameters)
        guard let guardValueBox = SqliteValueBox(basePath: basePath + "/guard_db", queue: queue, isTemporary: isTemporary, isReadOnly: false, useCaches: useCaches, removeDatabaseOnError: openParameters.guardRemoveDatabaseOnError, encryptionParameters: openParameters.guardDatabase, upgradeProgress: { _ in }) else {
            postboxLog("Could not open guard value box at \(basePath + "/guard_db")")
            postboxLogSync()
            // The app crashes and relaunches; an extension (`AccountManager.openForExtension`) and a read-only open
            // (`AccountManager.openReadOnly`, `failGracefully`) answer without accounts.
            if removeDatabaseOnError && !failGracefully {
                preconditionFailure()
            }
            return nil
        }
        self.guardValueBox = guardValueBox
        
        var valueBox: SqliteValueBox?
        for i in 0 ..< 3 {
            if let valueBoxValue = SqliteValueBox(basePath: basePath + "/db", queue: queue, isTemporary: isTemporary, isReadOnly: isReadOnly, useCaches: useCaches, removeDatabaseOnError: removeDatabaseOnError, encryptionParameters: openParameters.database, upgradeProgress: { _ in }) {
                valueBox = valueBoxValue
                break
            } else {
                postboxLog("Could not open value box at \(basePath + "/db") (try \(i))")
                postboxLogSync()
                
                Thread.sleep(forTimeInterval: 0.1 + 0.5 * Double(i))
            }
        }
        guard let valueBox = valueBox else {
            postboxLog("Giving up on opening value box at \(basePath + "/db")")
            postboxLogSync()
            if removeDatabaseOnError && !failGracefully {
                preconditionFailure()
            }
            return nil
        }
        self.valueBox = valueBox
        
        self.legacyMetadataTable = AccountManagerMetadataTable<Types.Attribute>(valueBox: self.valueBox, table: AccountManagerMetadataTable<Types.Attribute>.tableSpec(0), useCaches: useCaches)
        self.legacyRecordTable = AccountManagerRecordTable<Types.Attribute>(valueBox: self.valueBox, table: AccountManagerRecordTable<Types.Attribute>.tableSpec(1), useCaches: useCaches)
        self.sharedDataTable = AccountManagerSharedDataTable(valueBox: self.valueBox, table: AccountManagerSharedDataTable.tableSpec(2), useCaches: useCaches)
        self.noticeTable = NoticeTable(valueBox: self.valueBox, table: NoticeTable.tableSpec(3), useCaches: useCaches)

        let isFreshInstallation = !FileManager.default.fileExists(atPath: self.atomicStatePath)
            && self.legacyRecordTable.getRecords().isEmpty
            && self.legacyMetadataTable.getAccessChallengeData() == .none
        // A protected owner may clear credentials only on a genuinely empty
        // install. fileExists alone also returns false on access or I/O errors.
        if isFreshInstallation && removeDatabaseOnError && self.stateFiles.protection != nil {
            do {
                _ = try FileManager.default.attributesOfItem(atPath: self.atomicStatePath)
                return nil
            } catch {
                guard isFileNotFoundError(error) else {
                    return nil
                }
            }
            let root = (basePath as NSString).deletingLastPathComponent
            guard let contents = try? FileManager.default.contentsOfDirectory(atPath: root),
                  !contents.contains(where: { $0.hasPrefix("account-") }) else {
                return nil
            }
        }
        do {
            try accessChallenge.prepare(isFreshInstallation)
        } catch let error {
            postboxLog(accessChallengePrepareFailedLogLine(error: error))
        }
        
        // The app (`removeDatabaseOnError`) owns the atomic state: it builds it from the legacy tables
        // when the file cannot be read, and crashes after removing a file it cannot decode, so that the
        // next launch rebuilds it. The extensions (Notification Service, Siri, Share, Notification
        // Content) open with `removeDatabaseOnError: false` and used to `preconditionFailure()` in
        // both cases, which in the Notification Service drops the push: an app installed but never
        // opened, or a file unreadable at that moment. They now open read-only (`isStateInMemoryOnly`),
        // never writing or removing the app's file. Only a missing file means the app has not built
        // the state yet, so only then do they read what the app would build from the legacy tables
        // (no accounts on a fresh install). A file that exists but cannot be read or decoded is the
        // app's, and the legacy tables may hold accounts long since removed from it: no accounts.
        let legacyRecordTable = self.legacyRecordTable
        let legacyMetadataTable = self.legacyMetadataTable
        let noAccountsState: () -> AccountManagerAtomicState<Types> = {
            // The legacy passcode still locks the extension.
            return AccountManagerAtomicState(accessChallengeData: legacyMetadataTable.getAccessChallengeData())
        }
        let legacyAtomicState: () -> AccountManagerAtomicState<Types> = {
            var legacyRecordDict: [AccountRecordId: AccountRecord<Types.Attribute>] = [:]
            for record in legacyRecordTable.getRecords() {
                legacyRecordDict[record.id] = record
            }
            return AccountManagerAtomicState(records: legacyRecordDict, currentRecordId: legacyMetadataTable.getCurrentAccountId(), currentAuthRecord: legacyMetadataTable.getCurrentAuthAccount(), accessChallengeData: legacyMetadataTable.getAccessChallengeData())
        }
        do {
            let data = try self.stateFiles.read(self.atomicStatePath)
            do {
                let atomicState = try JSONDecoder().decode(AccountManagerAtomicState<Types>.self, from: data)
                self.currentAtomicState = atomicState
            } catch let e {
                postboxLog("decode atomic state error: \(e)")
                postboxLogSync()

                if failGracefully || encryptionParameters?.sessionProtection != nil {
                    return nil
                }
                if removeDatabaseOnError {
                    if !isReadOnly {
                        try? FileManager.default.removeItem(at: URL(fileURLWithPath: self.atomicStatePath))
                    }
                    preconditionFailure()
                } else {
                    postboxLog("AccountManager: undecodable atomic state in an extension, opening with no accounts, read-only")
                    postboxLogSync()
                    self.currentAtomicState = noAccountsState()
                    self.isStateInMemoryOnly = true
                }
            }
        } catch let e {
            postboxLog("load atomic state error: \(e)")
            postboxLogSync()

            // A wrong key or a damaged tag must never rebuild from stale accounts.
            if encryptionParameters?.sessionProtection != nil {
                guard isFileNotFoundError(e), removeDatabaseOnError else {
                    return nil
                }
            } else if failGracefully {
                return nil
            }
            if removeDatabaseOnError {
                self.currentAtomicState = legacyAtomicState()
                self.syncAtomicStateToFile()
            } else if isFileNotFoundError(e) {
                postboxLog("AccountManager: no atomic state in an extension, using the legacy records in memory, read-only")
                self.currentAtomicState = legacyAtomicState()
                self.isStateInMemoryOnly = true
            } else {
                postboxLog("AccountManager: atomic state exists but cannot be read in an extension (\(e)), opening with no accounts, read-only")
                postboxLogSync()
                self.currentAtomicState = noAccountsState()
                self.isStateInMemoryOnly = true
            }
        }
        
        let tableAccessChallengeData = self.legacyMetadataTable.getAccessChallengeData()
        if self.currentAtomicState.accessChallengeData != .none {
            if tableAccessChallengeData == .none && !self.isStateInMemoryOnly {
                self.legacyMetadataTable.setAccessChallengeData(self.currentAtomicState.accessChallengeData)
            }
        } else if tableAccessChallengeData != .none {
            self.currentAtomicState.accessChallengeData = tableAccessChallengeData
            if !isReadOnly {
                self.syncAtomicStateToFile()
            }
        }
        
        let allowMigration = !isReadOnly && !isTemporary && !self.isStateInMemoryOnly
        do {
            let migrated = try self.resolveAccessChallenge(self.currentAtomicState.accessChallengeData, allowMigration)
            if allowMigration {
                if let migrated, migrated != self.currentAtomicState.accessChallengeData || migrated != self.legacyMetadataTable.getAccessChallengeData() {
                    self.valueBox.begin()
                    self.legacyMetadataTable.setAccessChallengeData(migrated)
                    self.valueBox.commit()
                    self.currentAtomicState.accessChallengeData = migrated
                    self.syncAtomicStateToFile()
                }
                self.cleanPasscodeMetadataIfNeeded()
                try accessChallenge.finishInitialization()
            }
        } catch let error {
            // An unavailable credential must not remove the existing lock.
            postboxLog(accessChallengeResolveFailedLogLine(error: error, allowMigration: allowMigration))
        }

        postboxLog("AccountManager: currentAccountId = \(String(describing: currentAtomicState.currentRecordId))")
        
        self.tables.append(self.legacyMetadataTable)
        self.tables.append(self.legacyRecordTable)
        self.tables.append(self.sharedDataTable)
        self.tables.append(self.noticeTable)
        
        postboxLog("AccountManager initialization took \((CFAbsoluteTimeGetCurrent() - startTime) * 1000.0) ms")
    }
    
    deinit {
        assert(self.queue.isCurrent())
    }

    fileprivate func releaseMemory() {
        (self.valueBox as? SqliteValueBox)?.releaseMemory()
        (self.guardValueBox as? SqliteValueBox)?.releaseMemory()
    }

    /// Whether new transactions may begin (queue-confined). Disabled while the app is about to be suspended, so the
    /// accounts-metadata database in the shared container is never locked by a commit when iOS suspends the app
    /// (0xdead10cc). Transactions that arrive meanwhile wait in `queuedTransactions`.
    private var canBeginTransactions = true
    private var queuedTransactions: [() -> Void] = []
    
    fileprivate func setCanBeginTransactions(_ value: Bool, afterTransactionIfRunning: @escaping () -> Void) {
        assert(self.queue.isCurrent())
        let previous = self.canBeginTransactions
        self.canBeginTransactions = value
        if previous != value && value {
            let queued = self.queuedTransactions
            self.queuedTransactions = []
            for f in queued {
                f()
            }
        }
        // Runs on the queue, so any transaction that was running has committed by now.
        afterTransactionIfRunning()
    }
    
    private func beginTransaction(ignoreDisabled: Bool, _ f: @escaping () -> Void) {
        assert(self.queue.isCurrent())
        if ignoreDisabled || self.canBeginTransactions {
            f()
        } else {
            self.queuedTransactions.append(f)
        }
    }

    /// Runs the transaction right away, whatever the gate says: only for callers that already are on the queue and
    /// cannot wait (it is not used outside this file). Everything else goes through `transaction`.
    fileprivate func transactionSync<T>(ignoreDisabled: Bool, _ f: (AccountManagerModifier<Types>) -> T) -> T {
        self.valueBox.begin()

        let transaction = AccountManagerModifier<Types>(getRecords: {
            return self.currentAtomicState.records.map { $0.1 }
        }, updateRecord: { id, update in
            let current = self.currentAtomicState.records[id]
            let updated = update(current)
            if updated != current {
                if let updated = updated {
                    self.currentAtomicState.records[id] = updated
                } else {
                    self.currentAtomicState.records.removeValue(forKey: id)
                }
                self.currentAtomicStateUpdated = true
                self.currentRecordOperations.append(.set(id: id, record: updated))
            }
        }, getCurrent: {
            if let id = self.currentAtomicState.currentRecordId, let record = self.currentAtomicState.records[id] {
                return (record.id, record.attributes)
            } else {
                return nil
            }
        }, setCurrentId: { id in
            self.currentAtomicState.currentRecordId = id
            self.currentMetadataOperations.append(.updateCurrentAccountId(id))
            self.currentAtomicStateUpdated = true
        }, getCurrentAuth: {
            if let record = self.currentAtomicState.currentAuthRecord {
                return record
            } else {
                return nil
            }
        }, createAuth: { attributes in
            let record = AuthAccountRecord<Types.Attribute>(id: generateAccountRecordId(), attributes: attributes)
            self.currentAtomicState.currentAuthRecord = record
            self.currentAtomicStateUpdated = true
            self.currentMetadataOperations.append(.updateCurrentAuthAccountRecord(record))
            return record
        }, removeAuth: {
            self.currentAtomicState.currentAuthRecord = nil
            self.currentMetadataOperations.append(.updateCurrentAuthAccountRecord(nil))
            self.currentAtomicStateUpdated = true
        }, createRecord: { attributes in
            let id = generateAccountRecordId()
            let record = AccountRecord<Types.Attribute>(id: id, attributes: attributes, temporarySessionId: nil)
            self.currentAtomicState.records[id] = record
            self.currentRecordOperations.append(.set(id: id, record: record))
            self.currentAtomicStateUpdated = true
            return id
        }, getSharedData: { key in
            return self.sharedDataTable.get(key: key)
        }, updateSharedData: { key, f in
            let updated = f(self.sharedDataTable.get(key: key))
            self.sharedDataTable.set(key: key, value: updated, updatedKeys: &self.currentUpdatedSharedDataKeys)
        }, getAccessChallengeData: {
            if self.isStateInMemoryOnly {
                // Resolved without migration and kept in memory: the extension still locks with the
                // keychain's passcode, and the app's state stays as the app left it.
                let current = self.currentAtomicState.accessChallengeData
                if let resolved = try? self.resolveAccessChallenge(current, false), resolved != current {
                    self.currentAtomicState.accessChallengeData = resolved
                    self.currentUpdatedAccessChallengeData = resolved
                    return resolved
                }
                return current
            }
            let current = self.legacyMetadataTable.getAccessChallengeData()
            if let migrated = try? self.resolveAccessChallenge(current, true), migrated != current {
                self.legacyMetadataTable.setAccessChallengeData(migrated)
                self.currentAtomicState.accessChallengeData = migrated
                self.currentAtomicStateUpdated = true
                self.currentUpdatedAccessChallengeData = migrated
                return migrated
            }
            return current
        }, setAccessChallengeData: { proposed in
            guard let data = try? self.resolveAccessChallenge(nil, false) else {
                return
            }
            guard data == proposed else {
                return
            }
            self.currentUpdatedAccessChallengeData = data
            self.currentAtomicStateUpdated = true
            if !self.isStateInMemoryOnly {
                self.legacyMetadataTable.setAccessChallengeData(data)
            }
            self.currentAtomicState.accessChallengeData = data
        }, getVersion: {
            return self.legacyMetadataTable.getVersion()
        }, setVersion: { version in
            if self.isStateInMemoryOnly {
                postboxLog("AccountManager: setVersion ignored, the state is in memory only")
                return
            }
            self.legacyMetadataTable.setVersion(version)
        }, getNotice: { key in
            self.noticeTable.get(key: key)
        }, setNotice: { key, value in
            self.noticeTable.set(key: key, value: value)
            self.currentUpdatedNoticeEntryKeys.insert(key)
        }, clearNotices: {
            self.noticeTable.clear()
        }, getStoredLoginTokens: {
            return self.getLoginTokens()
        }, setStoredLoginTokens: { list in
            self.setLoginTokens(list: list)
        })

        let result = f(transaction)

        self.beforeCommit()

        self.valueBox.commit()

        return result
    }
    
    fileprivate func transaction<T>(ignoreDisabled: Bool, _ f: @escaping (AccountManagerModifier<Types>) -> T) -> Signal<T, NoError> {
        return Signal { subscriber in
            self.queue.justDispatch {
                self.beginTransaction(ignoreDisabled: ignoreDisabled, {
                    let result = self.transactionSync(ignoreDisabled: ignoreDisabled, f)
                    
                    subscriber.putNext(result)
                    subscriber.putCompletion()
                })
            }
            return EmptyDisposable
        }
    }

    fileprivate func testPasscodeMigration(
        _ legacy: PostboxAccessChallengeData,
        prepare: (_ commitAndCrash: () throws -> Never) throws -> Never,
        crash: @escaping () throws -> Never
    ) throws -> Never {
        assert(self.queue.isCurrent())
        guard self.canCleanPasscodeMetadata, !self.isStateInMemoryOnly else {
            throw AccountManagerPasscodeMigrationTestError.unsupportedAccountManager
        }
        switch legacy {
        case .numericalPassword, .plaintextPassword:
            break
        case .none, .secured:
            throw AccountManagerPasscodeMigrationTestError.invalidAccessChallenge
        }

        let atomicState = AccountManagerAtomicState<Types>(
            records: self.currentAtomicState.records,
            currentRecordId: self.currentAtomicState.currentRecordId,
            currentAuthRecord: self.currentAtomicState.currentAuthRecord,
            accessChallengeData: legacy
        )
        let atomicStateData = try JSONEncoder().encode(atomicState)

        self.valueBox.begin()
        var transactionOpen = true
        defer {
            if transactionOpen {
                self.valueBox.commit()
            }
        }

        return try prepare {
            precondition(transactionOpen)
            do {
                try FileManager.default.removeItem(atPath: self.basePath + "/passcode-v1-metadata-clean")
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
            }

            try self.stateFiles.write(atomicStateData, path: self.atomicStatePath)
            self.legacyMetadataTable.setAccessChallengeData(legacy)
            self.currentAtomicState = atomicState
            self.valueBox.commit()
            transactionOpen = false

            return try crash()
        }
    }
    
    private func cleanPasscodeMetadataIfNeeded() {
        guard self.canCleanPasscodeMetadata else { return }
        let marker = self.basePath + "/passcode-v1-metadata-clean"
        guard !FileManager.default.fileExists(atPath: marker) else {
            return
        }
        switch self.currentAtomicState.accessChallengeData {
        case .numericalPassword, .plaintextPassword:
            return
        case .none, .secured:
            break
        }
        guard let _ = try? self.resolveAccessChallenge(nil, false) else {
            return
        }

        (self.valueBox as? SqliteValueBox)?.vacuum()
        try? Data([1]).write(to: URL(fileURLWithPath: marker), options: .atomic)
    }

    private func syncAtomicStateToFile() {
        if self.isStateInMemoryOnly {
            return
        }
        if let data = try? JSONEncoder().encode(self.currentAtomicState) {
            do {
                try self.stateFiles.write(data, path: self.atomicStatePath)
            } catch {
                if self.stateFiles.protection != nil {
                    postboxLog("AccountManager: failed to persist protected state, retaining last snapshot")
                    self.currentAtomicStateUpdated = true
                    return
                }
                postboxLogSync()
                preconditionFailure()
            }
        } else {
            postboxLogSync()
            preconditionFailure()
        }
    }
    
    private func getLoginTokens() -> [Data] {
        guard let data = try? self.stateFiles.read(self.loginTokensPath) else {
            return []
        }
        guard let list = try? JSONDecoder().decode([Data].self, from: data) else {
            return []
        }
        return list
    }
    
    private func setLoginTokens(list: [Data]) {
        do {
            try self.stateFiles.write(JSONEncoder().encode(list), path: self.loginTokensPath)
        } catch {
            postboxLog("AccountManager: could not persist login tokens")
        }
    }
    
    private func beforeCommit() {
        if self.currentAtomicStateUpdated {
            self.currentAtomicStateUpdated = false
            self.syncAtomicStateToFile()
        }
        
        if !self.currentRecordOperations.isEmpty || !self.currentMetadataOperations.isEmpty {
            for (view, pipe) in self.recordsViews.copyItems() {
                if view.replay(operations: self.currentRecordOperations, metadataOperations: self.currentMetadataOperations) {
                    pipe.putNext(AccountRecordsView<Types>(view))
                }
            }
        }
        
        if !self.currentUpdatedSharedDataKeys.isEmpty {
            for (view, pipe) in self.sharedDataViews.copyItems() {
                if view.replay(accountManagerImpl: self, updatedKeys: self.currentUpdatedSharedDataKeys) {
                    pipe.putNext(AccountSharedDataView<Types>(view))
                }
            }
        }
        
        if !self.currentUpdatedNoticeEntryKeys.isEmpty {
            for (view, pipe) in self.noticeEntryViews.copyItems() {
                if view.replay(accountManagerImpl: self, updatedKeys: self.currentUpdatedNoticeEntryKeys) {
                    pipe.putNext(NoticeEntryView(view))
                }
            }
        }
        
        if let data = self.currentUpdatedAccessChallengeData {
            for (view, pipe) in self.accessChallengeDataViews.copyItems() {
                if view.replay(updatedData: data) {
                    pipe.putNext(AccessChallengeDataView(view))
                }
            }
        }
        
        self.currentRecordOperations.removeAll()
        self.currentMetadataOperations.removeAll()
        self.currentUpdatedSharedDataKeys.removeAll()
        self.currentUpdatedNoticeEntryKeys.removeAll()
        self.currentUpdatedAccessChallengeData = nil
        
        for table in self.tables {
            table.beforeCommit()
        }
    }
    
    fileprivate func accountRecords() -> Signal<AccountRecordsView<Types>, NoError> {
        return self.transaction(ignoreDisabled: true, { transaction -> Signal<AccountRecordsView<Types>, NoError> in
            return self.accountRecordsInternal(transaction: transaction)
        })
        |> switchToLatest
    }

    fileprivate func _internalAccountRecordsSync() -> AccountRecordsView<Types> {
        let mutableView = MutableAccountRecordsView<Types>(getRecords: {
            return self.currentAtomicState.records.map { $0.1 }
        }, currentId: self.currentAtomicState.currentRecordId, currentAuth: self.currentAtomicState.currentAuthRecord)
        return AccountRecordsView<Types>(mutableView)
    }
    
    fileprivate func sharedData(keys: Set<ValueBoxKey>) -> Signal<AccountSharedDataView<Types>, NoError> {
        return self.transaction(ignoreDisabled: true, { transaction -> Signal<AccountSharedDataView<Types>, NoError> in
            return self.sharedDataInternal(transaction: transaction, keys: keys)
        })
        |> switchToLatest
    }
    
    fileprivate func noticeEntry(key: NoticeEntryKey) -> Signal<NoticeEntryView<Types>, NoError> {
        return self.transaction(ignoreDisabled: true, { transaction -> Signal<NoticeEntryView<Types>, NoError> in
            return self.noticeEntryInternal(transaction: transaction, key: key)
        })
        |> switchToLatest
    }
    
    fileprivate func accessChallengeData() -> Signal<AccessChallengeDataView, NoError> {
        return self.transaction(ignoreDisabled: true, { transaction -> Signal<AccessChallengeDataView, NoError> in
            return self.accessChallengeDataInternal(transaction: transaction)
        })
        |> switchToLatest
    }
    
    private func accountRecordsInternal(transaction: AccountManagerModifier<Types>) -> Signal<AccountRecordsView<Types>, NoError> {
        assert(self.queue.isCurrent())
        let mutableView = MutableAccountRecordsView<Types>(getRecords: {
            return self.currentAtomicState.records.map { $0.1 }
        }, currentId: self.currentAtomicState.currentRecordId, currentAuth: self.currentAtomicState.currentAuthRecord)
        
        let queue = self.queue
        return Signal { [weak self] subscriber in
            guard let strongSelf = self else {
                subscriber.putCompletion()
                return EmptyDisposable
            }
            let pipe = ValuePipe<AccountRecordsView<Types>>()
            let index = strongSelf.recordsViews.add((mutableView, pipe))
            
            subscriber.putNext(AccountRecordsView<Types>(mutableView))
            let pipeDisposable = pipe.signal().start(next: { next in
                subscriber.putNext(next)
            })
            
            return ActionDisposable {
                pipeDisposable.dispose()
                queue.async {
                    if let strongSelf = self {
                        strongSelf.recordsViews.remove(index)
                    }
                }
            }
        }
    }
    
    private func sharedDataInternal(transaction: AccountManagerModifier<Types>, keys: Set<ValueBoxKey>) -> Signal<AccountSharedDataView<Types>, NoError> {
        let mutableView = MutableAccountSharedDataView<Types>(accountManagerImpl: self, keys: keys)

        let queue = self.queue
        return Signal { [weak self] subscriber in
            guard let strongSelf = self else {
                subscriber.putCompletion()
                return EmptyDisposable
            }
            let pipe = ValuePipe<AccountSharedDataView<Types>>()
            let index = strongSelf.sharedDataViews.add((mutableView, pipe))

            subscriber.putNext(AccountSharedDataView<Types>(mutableView))
            let pipeDisposable = pipe.signal().start(next: { next in
                subscriber.putNext(next)
            })

            return ActionDisposable {
                pipeDisposable.dispose()
                queue.async {
                    if let strongSelf = self {
                        strongSelf.sharedDataViews.remove(index)
                    }
                }
            }
        }
    }
    
    private func noticeEntryInternal(transaction: AccountManagerModifier<Types>, key: NoticeEntryKey) -> Signal<NoticeEntryView<Types>, NoError> {
        let mutableView = MutableNoticeEntryView<Types>(accountManagerImpl: self, key: key)
        
        let queue = self.queue
        return Signal { [weak self] subscriber in
            guard let strongSelf = self else {
                subscriber.putCompletion()
                return EmptyDisposable
            }
            let pipe = ValuePipe<NoticeEntryView<Types>>()
            let index = strongSelf.noticeEntryViews.add((mutableView, pipe))
            
            subscriber.putNext(NoticeEntryView(mutableView))
            let pipeDisposable = pipe.signal().start(next: { next in
                subscriber.putNext(next)
            })
            
            return ActionDisposable {
                pipeDisposable.dispose()
                queue.async {
                    if let strongSelf = self {
                        strongSelf.noticeEntryViews.remove(index)
                    }
                }
            }
        }
    }
    
    private func accessChallengeDataInternal(transaction: AccountManagerModifier<Types>) -> Signal<AccessChallengeDataView, NoError> {
        let mutableView = MutableAccessChallengeDataView(data: transaction.getAccessChallengeData())
        
        let queue = self.queue
        return Signal { [weak self] subscriber in
            guard let strongSelf = self else {
                subscriber.putCompletion()
                return EmptyDisposable
            }
            let pipe = ValuePipe<AccessChallengeDataView>()
            let index = strongSelf.accessChallengeDataViews.add((mutableView, pipe))
            
            subscriber.putNext(AccessChallengeDataView(mutableView))
            let pipeDisposable = pipe.signal().start(next: { next in
                subscriber.putNext(next)
            })
            
            return ActionDisposable {
                pipeDisposable.dispose()
                queue.async {
                    if let strongSelf = self {
                        strongSelf.accessChallengeDataViews.remove(index)
                    }
                }
            }
        }
    }
    
    fileprivate func currentAccountRecord(allocateIfNotExists: Bool) -> Signal<(AccountRecordId, [Types.Attribute])?, NoError> {
        return self.transaction(ignoreDisabled: false, { transaction -> Signal<(AccountRecordId, [Types.Attribute])?, NoError> in
            let current = transaction.getCurrent()
            if let _ = current {
            } else if allocateIfNotExists {
                let id = generateAccountRecordId()
                transaction.setCurrentId(id)
                transaction.updateRecord(id, { _ in
                    return AccountRecord(id: id, attributes: [], temporarySessionId: nil)
                })
            } else {
                return .single(nil)
            }
            
            let signal = self.accountRecordsInternal(transaction: transaction)
            |> map { view -> (AccountRecordId, [Types.Attribute])? in
                if let currentRecord = view.currentRecord {
                    return (currentRecord.id, currentRecord.attributes)
                } else {
                    return nil
                }
            }
            
            return signal
        })
        |> switchToLatest
        |> distinctUntilChanged(isEqual: { lhs, rhs in
            if let lhs = lhs, let rhs = rhs {
                if lhs.0 != rhs.0 {
                    return false
                }
                if lhs.1.count != rhs.1.count {
                    return false
                }
                for i in 0 ..< lhs.1.count {
                    if !lhs.1[i].isEqual(to: rhs.1[i]) {
                        return false
                    }
                }
                return true
            } else if (lhs != nil) != (rhs != nil) {
                return false
            } else {
                return true
            }
        })
    }
    
    func allocatedTemporaryAccountId() -> Signal<AccountRecordId, NoError> {
        let temporarySessionId = self.temporarySessionId
        return self.transaction(ignoreDisabled: false, { transaction -> Signal<AccountRecordId, NoError> in
            
            let id = generateAccountRecordId()
            transaction.updateRecord(id, { _ in
                return AccountRecord(id: id, attributes: [], temporarySessionId: temporarySessionId)
            })
            
            return .single(id)
        })
        |> switchToLatest
        |> distinctUntilChanged(isEqual: { lhs, rhs in
            return lhs == rhs
        })
    }
}

private let accountManagerQueue = Queue()

public final class AccountManager<Types: AccountManagerTypes> {
    public let basePath: String
    public let mediaBox: MediaBox
    private let queue: Queue
    private let impl: QueueLocalObject<AccountManagerImpl<Types>>
    public let temporarySessionId: Int64

    public static var sharedQueue: Queue {
        return accountManagerQueue
    }
    
    /// The app's account records, or nil when they cannot be read (see the implementation).
    public static func getCurrentRecords(basePath: String, encryptionParameters: ValueBoxEncryptionParameters? = nil) -> (records: [AccountRecord<Types.Attribute>], currentId: AccountRecordId?)? {
        return AccountManagerImpl<Types>.getCurrentRecords(basePath: basePath, encryptionParameters: encryptionParameters)
    }
    
    public init(basePath: String, isTemporary: Bool, isReadOnly: Bool, useCaches: Bool, removeDatabaseOnError: Bool, accessChallenge: AccountManagerAccessChallenge, encryptionParameters: ValueBoxEncryptionParameters? = nil) {
        self.queue = accountManagerQueue
        self.basePath = basePath
        var temporarySessionId: Int64 = 0
        arc4random_buf(&temporarySessionId, 8)
        self.temporarySessionId = temporarySessionId
        let queue = self.queue
        let mediaBox = MediaBox(basePath: basePath + "/media", isMainProcess: removeDatabaseOnError)
        self.mediaBox = mediaBox
        let canCreateMediaKey = !isReadOnly && !isTemporary && encryptionParameters != nil
        self.impl = QueueLocalObject(queue: queue, generate: {
            if let value = AccountManagerImpl<Types>(queue: queue, basePath: basePath, isTemporary: isTemporary, isReadOnly: isReadOnly, useCaches: useCaches, removeDatabaseOnError: removeDatabaseOnError, temporarySessionId: temporarySessionId, accessChallenge: accessChallenge, encryptionParameters: encryptionParameters) {
                if let key = value.mediaEncryptionKey(canCreate: canCreateMediaKey) {
                    mediaBox.configureEncryption(key: key)
                }
                return value
            } else {
                postboxLogSync()
                preconditionFailure()
            }
        })
        if MediaBox.encryptsNewMediaByDefault {
            queue.sync {
            }
        }
    }

    /// The app extensions' open (`removeDatabaseOnError: false`): nil instead of a crash when the databases cannot be
    /// opened (the app holds a lock, protected data is unavailable, an I/O error), so the extension can answer as
    /// with no account ("open the app"). Opens synchronously on the account manager's queue. With upstream 13.5's
    /// `encryptionParameters` it reads an existing media encryption key and never creates one.
    public static func openForExtension(basePath: String, isTemporary: Bool, isReadOnly: Bool, useCaches: Bool, accessChallenge: AccountManagerAccessChallenge, encryptionParameters: ValueBoxEncryptionParameters? = nil) -> AccountManager<Types>? {
        return self.openIfAvailable(basePath: basePath, isTemporary: isTemporary, isReadOnly: isReadOnly, useCaches: useCaches, accessChallenge: accessChallenge, encryptionParameters: encryptionParameters, owner: false)
    }

    public static func openProtected(basePath: String, accessChallenge: AccountManagerAccessChallenge, encryptionParameters: ValueBoxEncryptionParameters) -> AccountManager<Types>? {
        guard encryptionParameters.sessionProtection != nil else {
            return nil
        }
        return self.openIfAvailable(basePath: basePath, isTemporary: false, isReadOnly: false, useCaches: true, accessChallenge: accessChallenge, encryptionParameters: encryptionParameters, owner: true)
    }

    private static func openIfAvailable(basePath: String, isTemporary: Bool, isReadOnly: Bool, useCaches: Bool, accessChallenge: AccountManagerAccessChallenge, encryptionParameters: ValueBoxEncryptionParameters?, owner: Bool) -> AccountManager<Types>? {
        let queue = sharedQueue
        var temporarySessionId: Int64 = 0
        arc4random_buf(&temporarySessionId, 8)
        var impl: AccountManagerImpl<Types>?
        var mediaEncryptionKey: MediaBoxEncryptionKey?
        let open: () -> Void = {
            impl = AccountManagerImpl<Types>(queue: queue, basePath: basePath, isTemporary: isTemporary, isReadOnly: isReadOnly, useCaches: useCaches, removeDatabaseOnError: owner, temporarySessionId: temporarySessionId, accessChallenge: accessChallenge, encryptionParameters: encryptionParameters, failGracefully: owner)
            mediaEncryptionKey = impl?.mediaEncryptionKey(canCreate: owner)
        }
        if queue.isCurrent() {
            open()
        } else {
            queue.sync(open)
        }
        guard let impl else {
            postboxLog("AccountManager: could not open \(basePath)")
            return nil
        }
        return AccountManager<Types>(basePath: basePath, queue: queue, temporarySessionId: temporarySessionId, removeDatabaseOnError: owner, impl: impl, mediaEncryptionKey: mediaEncryptionKey)
    }
    
    /// Stops new transactions from beginning (they wait) or lets them begin again, and calls
    /// `afterTransactionIfRunning` on the account manager's queue once a transaction that was running has committed.
    /// Mirrors `Postbox.setCanBeginTransactions`: the accounts-metadata database is in the shared app group
    /// container too, and a commit in flight at suspension gets the app killed with 0xdead10cc.
    public func setCanBeginTransactions(_ value: Bool, afterTransactionIfRunning: @escaping () -> Void = {}) {
        self.impl.with { impl in
            impl.setCanBeginTransactions(value, afterTransactionIfRunning: afterTransactionIfRunning)
        }
    }
    
    private init(basePath: String, queue: Queue, temporarySessionId: Int64, removeDatabaseOnError: Bool, impl: AccountManagerImpl<Types>, mediaEncryptionKey: MediaBoxEncryptionKey?) {
        self.queue = queue
        self.basePath = basePath
        self.temporarySessionId = temporarySessionId
        self.impl = QueueLocalObject(queue: queue, generate: {
            return impl
        })
        self.mediaBox = MediaBox(basePath: basePath + "/media", isMainProcess: removeDatabaseOnError)
        if let mediaEncryptionKey = mediaEncryptionKey {
            self.mediaBox.configureEncryption(key: mediaEncryptionKey)
        }
    }
    
    public static func openReadOnly(basePath: String, useCaches: Bool, removeDatabaseOnError: Bool, accessChallenge: AccountManagerAccessChallenge, encryptionParameters: ValueBoxEncryptionParameters? = nil) -> AccountManager<Types>? {
        let queue = accountManagerQueue
        var temporarySessionId: Int64 = 0
        arc4random_buf(&temporarySessionId, 8)
        var impl: AccountManagerImpl<Types>?
        var mediaEncryptionKey: MediaBoxEncryptionKey?
        queue.sync {
            impl = AccountManagerImpl<Types>(queue: queue, basePath: basePath, isTemporary: false, isReadOnly: true, useCaches: useCaches, removeDatabaseOnError: removeDatabaseOnError, temporarySessionId: temporarySessionId, accessChallenge: accessChallenge, encryptionParameters: encryptionParameters, failGracefully: true)
            mediaEncryptionKey = impl?.mediaEncryptionKey(canCreate: false)
        }
        guard let impl = impl else {
            postboxLog("AccountManager: the read-only account manager at \(basePath) is unavailable")
            return nil
        }
        return AccountManager<Types>(basePath: basePath, queue: queue, temporarySessionId: temporarySessionId, removeDatabaseOnError: removeDatabaseOnError, impl: impl, mediaEncryptionKey: mediaEncryptionKey)
    }
    
    public func releaseMemory() {
        self.impl.with { impl in
            impl.releaseMemory()
        }
    }

    public func transaction<T>(ignoreDisabled: Bool = false, _ f: @escaping (AccountManagerModifier<Types>) -> T) -> Signal<T, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.impl.with { impl in
                disposable.set(impl.transaction(ignoreDisabled: ignoreDisabled, f).start(next: { next in
                    subscriber.putNext(next)
                }, completed: {
                    subscriber.putCompletion()
                }))
            }
            return disposable
        }
    }

    public func _internalTestPasscodeMigration(
        _ legacy: PostboxAccessChallengeData,
        prepare: @escaping (_ commitAndCrash: () throws -> Never) throws -> Never,
        crash: @escaping () throws -> Never
    ) -> Signal<Never, Error> {
        return Signal { subscriber in
            self.impl.with { impl in
                do {
                    try impl.testPasscodeMigration(legacy, prepare: prepare, crash: crash)
                } catch {
                    subscriber.putError(error)
                }
            }
            return EmptyDisposable
        }
    }
    
    public func accountRecords() -> Signal<AccountRecordsView<Types>, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.impl.with { impl in
                disposable.set(impl.accountRecords().start(next: { next in
                    subscriber.putNext(next)
                }, completed: {
                    subscriber.putCompletion()
                }))
            }
            return disposable
        }
    }

    public func _internalAccountRecordsSync() -> AccountRecordsView<Types> {
        var result: AccountRecordsView<Types>?
        self.impl.syncWith { impl in
            result = impl._internalAccountRecordsSync()
        }
        return result!
    }
    
    public func sharedData(keys: Set<ValueBoxKey>) -> Signal<AccountSharedDataView<Types>, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.impl.with { impl in
                disposable.set(impl.sharedData(keys: keys).start(next: { next in
                    subscriber.putNext(next)
                }, completed: {
                    subscriber.putCompletion()
                }))
            }
            return disposable
        }
    }
    
    public func noticeEntry(key: NoticeEntryKey) -> Signal<NoticeEntryView<Types>, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.impl.with { impl in
                disposable.set(impl.noticeEntry(key: key).start(next: { next in
                    subscriber.putNext(next)
                }, completed: {
                    subscriber.putCompletion()
                }))
            }
            return disposable
        }
    }
    
    public func accessChallengeData() -> Signal<AccessChallengeDataView, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.impl.with { impl in
                disposable.set(impl.accessChallengeData().start(next: { next in
                    subscriber.putNext(next)
                }, completed: {
                    subscriber.putCompletion()
                }))
            }
            return disposable
        }
    }
    
    public func currentAccountRecord(allocateIfNotExists: Bool) -> Signal<(AccountRecordId, [Types.Attribute])?, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.impl.with { impl in
                disposable.set(impl.currentAccountRecord(allocateIfNotExists: allocateIfNotExists).start(next: { next in
                    subscriber.putNext(next)
                }, completed: {
                    subscriber.putCompletion()
                }))
            }
            return disposable
        }
    }
    
    public func allocatedTemporaryAccountId() -> Signal<AccountRecordId, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.impl.with { impl in
                disposable.set(impl.allocatedTemporaryAccountId().start(next: { next in
                    subscriber.putNext(next)
                }, completed: {
                    subscriber.putCompletion()
                }))
            }
            return disposable
        }
    }
}
