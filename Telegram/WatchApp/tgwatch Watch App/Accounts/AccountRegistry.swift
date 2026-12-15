import Foundation
import OSLog

/// On-disk shape of `accounts.json`. The single source of truth for which
/// accounts exist and which is active. TDLib state lives inside each
/// account's own subdirectory and is never duplicated here.
struct AccountRegistryState: Codable, Equatable {
    var version: Int
    var activeAccountId: UUID?
    var accounts: [Account]

    static let empty = AccountRegistryState(version: 1, activeAccountId: nil, accounts: [])
}

/// Pure persistence layer for the account registry. I/O is closure-injected
/// so unit tests stay off-disk; the production wiring writes to
/// `applicationSupport/tdlib/accounts.json` atomically.
struct AccountRegistry {
    /// `accounts.json` exists but is not valid JSON of the registry shape.
    struct UndecodableError: Error {}

    let readData: () throws -> Data
    let writeData: (Data, Data.WritingOptions) throws -> Void
    /// Keeps the bytes of an undecodable registry (accounts.json.bak) before anything replaces them.
    let backupData: (Data) -> Void
    /// Copies the registry file as it is to accounts.json.bak, for the moment a rebuild is about to replace it. Failure is ignored.
    let keepCopyOfCurrent: () -> Void
    /// Accounts whose TDLib database (a non-empty td.binlog) is on disk, for rebuilding a lost registry.
    let orphanedAccounts: () -> [Account]

    init(
        readData: @escaping () throws -> Data,
        writeData: @escaping (Data, Data.WritingOptions) throws -> Void,
        backupData: @escaping (Data) -> Void = { _ in },
        keepCopyOfCurrent: @escaping () -> Void = {},
        orphanedAccounts: @escaping () -> [Account] = { [] }
    ) {
        self.readData = readData
        self.writeData = writeData
        self.backupData = backupData
        self.keepCopyOfCurrent = keepCopyOfCurrent
        self.orphanedAccounts = orphanedAccounts
    }

    private static let logger = Logger(watchCategory: "accounts")

    /// Returns `.empty` only when the file is absent (fresh install). A file that cannot be read
    /// (permission, I/O) throws that error, and one that cannot be decoded is copied aside and
    /// throws `UndecodableError`: callers must never treat either as "no accounts", because the
    /// TDLib databases (and their sessions) are still on disk.
    func load() throws -> AccountRegistryState {
        let data: Data
        do {
            data = try readData()
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return .empty
        }
        do {
            return try JSONDecoder().decode(AccountRegistryState.self, from: data)
        } catch {
            Self.logger.warning("accounts.json decode failed: \(error.localizedDescription, privacy: .public) — kept as accounts.json.bak")
            backupData(data)
            throw UndecodableError()
        }
    }

    /// The data-protection lock (the file is unreadable until the first unlock after a restart) and plain permission
    /// errors clear on their own; anything else (I/O, corruption of the volume) does not.
    static func isProtectionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoPermissionError {
            return true
        }
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        return [nsError, underlying].contains { candidate in
            candidate?.domain == NSPOSIXErrorDomain && (candidate?.code == Int(EPERM) || candidate?.code == Int(EACCES))
        }
    }

    func save(_ state: AccountRegistryState) throws {
        let data = try JSONEncoder().encode(state)
        try writeData(data, [.atomic])
    }

    /// Production wiring: reads/writes `<applicationSupport>/tdlib/accounts.json`.
    static func defaultProduction() -> AccountRegistry {
        let baseDir = URL.applicationSupportDirectory.appendingPathComponent("tdlib", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let fileURL = baseDir.appendingPathComponent("accounts.json")
        let backupURL = baseDir.appendingPathComponent("accounts.json.bak")
        return AccountRegistry(
            readData: { try Data(contentsOf: fileURL) },
            writeData: { data, options in try data.write(to: fileURL, options: options) },
            backupData: { try? $0.write(to: backupURL, options: .atomic) },
            keepCopyOfCurrent: { Self.keepCopy(of: fileURL, as: backupURL) },
            orphanedAccounts: { orphanedAccountsOnDisk(in: baseDir) }
        )
    }

    /// Copies `source` next to `backup` first and only then replaces `backup` with it, so a copy that fails (the file is
    /// unreadable, which is why this runs) leaves an older backup in place. True when the backup now holds the copy.
    @discardableResult
    static func keepCopy(of source: URL, as backup: URL, fileManager: FileManager = .default) -> Bool {
        let temporary = backup.deletingLastPathComponent().appendingPathComponent(".\(backup.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try fileManager.copyItem(at: source, to: temporary)
        } catch {
            try? fileManager.removeItem(at: temporary)
            return false
        }
        defer { try? fileManager.removeItem(at: temporary) }
        do {
            if fileManager.fileExists(atPath: backup.path) {
                _ = try fileManager.replaceItemAt(backup, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: backup)
            }
            return true
        } catch {
            return false
        }
    }

    /// One account per `<uuid>` directory that holds a non-empty td.binlog. TDLib deletes the binlog
    /// of a logged-out database and an account the user removed loses its whole directory, so
    /// neither comes back. `useTestDc` is not stored in the directory: only production databases (td.binlog) are rebuilt; a test-DC database (td_test.binlog) is skipped.
    static func orphanedAccountsOnDisk(in baseDir: URL, fileManager: FileManager = .default) -> [Account] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: baseDir.path) else { return [] }
        return names.compactMap { name -> Account? in
            guard let id = UUID(uuidString: name) else { return nil }
            let binlog = baseDir.appendingPathComponent(name).appendingPathComponent("td.binlog").path
            guard let attributes = try? fileManager.attributesOfItem(atPath: binlog),
                  let size = attributes[.size] as? NSNumber, size.intValue > 0 else { return nil }
            let modified = attributes[.modificationDate] as? Date ?? Date(timeIntervalSince1970: 0)
            return Account(
                id: id, useTestDc: false, displayName: nil, phoneNumber: nil, userId: nil,
                createdAt: modified, lastActiveAt: modified
            )
        }
    }
}
