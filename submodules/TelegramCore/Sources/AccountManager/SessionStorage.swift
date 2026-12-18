import Foundation
import Postbox

struct AccountStateFiles {
    let protection: SessionDataProtection?

    static func context(_ path: String) -> Data {
        return Data("account-manager.v1/\((path as NSString).lastPathComponent)".utf8)
    }

    func read(_ path: String) throws -> Data {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let protection else {
            return data
        }
        return try protection.open(data, context: Self.context(path))
    }

    func write(_ data: Data, path: String) throws {
        let url = URL(fileURLWithPath: path)
        guard let protection else {
            try data.write(to: url, options: .atomic)
            return
        }
        let sealed = try protection.seal(data, context: Self.context(path))
        #if os(iOS)
        try sealed.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try sealed.write(to: url, options: .atomic)
        #endif
    }
}

import CryptoKit
import Security
import Darwin

public enum SessionStorageError: Error {
    case missingKey
    case missingProfileKey(String)
    case unavailable
    case invalid
    case keychain(OSStatus)
}

@available(macOS 10.15, *)
public final class SessionCipher: SessionDataProtection {
    private static let version = Data("NGS1".utf8)
    private let key: SymmetricKey

    public init(key: Data) throws {
        guard key.count == 32 else {
            throw SessionStorageError.invalid
        }
        self.key = SymmetricKey(data: key)
    }

    #if os(iOS)
    public func sessionMediaKey(scope: String) -> MediaBoxEncryptionKey? {
        let material = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: self.key,
            salt: Data("org.nanogram.media.v1".utf8),
            info: Data(scope.utf8),
            outputByteCount: 36
        ).withUnsafeBytes { Data($0) }
        let identifier = material.suffix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return MediaBoxEncryptionKey(id: max(1, identifier), key: Data(material.prefix(32)), readExistingOnly: true)
    }
    #endif

    public func seal(_ data: Data, context: Data) throws -> Data {
        let box = try AES.GCM.seal(data, using: self.key, authenticating: Self.version + context)
        guard let combined = box.combined else {
            throw SessionStorageError.invalid
        }
        return Self.version + combined
    }

    public func open(_ data: Data, context: Data) throws -> Data {
        guard data.starts(with: Self.version) else {
            throw SessionStorageError.invalid
        }
        let box = try AES.GCM.SealedBox(combined: data.dropFirst(Self.version.count))
        return try AES.GCM.open(box, using: self.key, authenticating: Self.version + context)
    }

    /// The caller holds its container lock and supplies a persistent key.
    /// Invoke only during enrollment or resumption of an interrupted enrollment.
    public func migrateAccountFiles(metadataDirectory metadata: URL) throws {
        let files = AccountStateFiles(protection: self)
        for name in ["atomic-state", "login-tokens"] {
            let url = metadata.appendingPathComponent(name)
            if let data = try readSessionFileIfPresent(url) {
                if (try? self.open(data, context: AccountStateFiles.context(url.path))) != nil {
                    continue
                }
                if name == "atomic-state" {
                    _ = try JSONDecoder().decode(AccountManagerAtomicState<TelegramAccountManagerTypes>.self, from: data)
                } else {
                    _ = try JSONDecoder().decode([Data].self, from: data)
                }
                try files.write(data, path: url.path)
                guard try files.read(url.path) == data else {
                    throw SessionStorageError.invalid
                }
            }
        }
    }
}

private func readSessionFileIfPresent(_ url: URL) throws -> Data? {
    do {
        return try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
        return nil
    }
}

#if os(iOS)
protocol SessionKeyStore {
    func read(_ id: String) throws -> Data
    func insert(_ data: Data, id: String) throws
    func replace(_ data: Data, id: String) throws
}

private struct SessionKeychain: SessionKeyStore {
    let group: String

    private func query(_ id: String) -> [String: Any] {
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: self.group,
            kSecAttrService as String: "org.nanogram.session.v1",
            kSecAttrAccount as String: id,
            kSecAttrSynchronizable as String: false
        ]
    }

    func read(_ id: String) throws -> Data {
        var query = self.query(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            throw SessionStorageError.missingKey
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw SessionStorageError.keychain(status)
        }
        return data
    }

    func insert(_ data: Data, id: String) throws {
        var query = self.query(id)
        // Pushes need the secret on a locked phone, after the first unlock.
        // A backup restored on another device must not restore the session.
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecValueData as String] = data
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SessionStorageError.keychain(status)
        }
    }

    func replace(_ data: Data, id: String) throws {
        let status = SecItemUpdate(self.query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecSuccess else {
            throw SessionStorageError.keychain(status)
        }
    }
}

// Only enrollment runs this pass. SQLCipher performs its own journal recovery,
// free-space check, verification and atomic replacement. If it cannot finish,
// leave the Keychain phase pending so the next launch can resume.
private func migrateSessionDatabases(root: URL, parameters: ValueBoxEncryptionParameters) throws {
    let manager = root.appendingPathComponent("accounts-metadata")
    var dirs = [manager.appendingPathComponent("db"), manager.appendingPathComponent("guard_db")]
    let fm = FileManager.default
    let accounts = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
    for account in accounts where account.lastPathComponent.hasPrefix("account-") {
        guard UInt64(account.lastPathComponent.dropFirst("account-".count)) != nil else {
            continue
        }
        let info = try account.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink == false else {
            throw SessionStorageError.invalid
        }
        dirs.append(account.appendingPathComponent("postbox/db"))
    }
    for dir in dirs {
        let db = dir.appendingPathComponent("db_sqlite")
        guard fm.fileExists(atPath: db.path) else {
            continue
        }
        guard db.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().appendingPathComponent(String(db.path.dropFirst(root.path.count + 1))).path else {
            throw SessionStorageError.invalid
        }
        switch SqliteValueBox.migrateDatabaseEncryption(basePath: dir.path, encryptionParameters: parameters) {
        case .alreadyCurrent, .migrated:
            break
        case .missing, .unavailable, .failed, .unreadable, .plaintextKept:
            throw SessionStorageError.unavailable
        }
    }
}

public enum SessionStorage {
    public static func open(rootPath: String, accessGroup: String, owner: Bool) throws -> EngineValueBoxEncryptionParameters {
        return try self.open(root: URL(fileURLWithPath: rootPath), store: SessionKeychain(group: accessGroup), owner: owner)
    }

    private static func randomKey() -> Data {
        return SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    // The file holds only a random lookup ID. Each install uses a different
    // Keychain item, including UI tests sharing the production app group.
    static func open(root: URL, store: SessionKeyStore, owner: Bool) throws -> ValueBoxEncryptionParameters {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return try withProfileLock(root: root, owner: owner) {
            try openLocked(root: root, store: store, owner: owner)
        }
    }

    private static func withProfileLock<T>(root: URL, owner: Bool, _ body: () throws -> T) throws -> T {
        let lockPath = root.appendingPathComponent(".tempkey.lock").path
        let descriptor = Darwin.open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw SessionStorageError.unavailable
        }
        defer { close(descriptor) }
        // Never proceed unlocked, even when another process has been suspended.
        let deadline = DispatchTime.now() + .milliseconds(owner ? 300 : 50)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, DispatchTime.now() < deadline else {
                throw SessionStorageError.unavailable
            }
            usleep(5_000)
        }
        defer { flock(descriptor, LOCK_UN) }
        // An extension may have opened its descriptor before a profile exchange.
        var locked = stat()
        var current = stat()
        guard fstat(descriptor, &locked) == 0, lstat(lockPath, &current) == 0,
              locked.st_dev == current.st_dev, locked.st_ino == current.st_ino else {
            throw SessionStorageError.unavailable
        }
        return try body()
    }

    /// Called by the main app only after the user confirms a separate sign-in.
    public static func startNewProfile(rootPath: String, accessGroup: String, expectedID: String) throws {
        _ = try startNewProfile(root: URL(fileURLWithPath: rootPath), store: SessionKeychain(group: accessGroup), expectedID: expectedID)
    }

    static func startNewProfile(root: URL, store: SessionKeyStore, expectedID: String) throws -> URL {
        let fm = FileManager.default
        let original = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard original.isDirectory == true, original.isSymbolicLink == false, UUID(uuidString: expectedID) != nil else {
            throw SessionStorageError.invalid
        }
        return try withProfileLock(root: root, owner: true) {
            func verifyMissingKey() throws {
                let handle = try readSessionFileIfPresent(root.appendingPathComponent(".session-key-id"))
                guard handle == Data(expectedID.utf8), try readSessionFileIfPresent(root.appendingPathComponent(".tempkey")) == nil else {
                    throw SessionStorageError.invalid
                }
                do {
                    _ = try store.read(expectedID)
                } catch SessionStorageError.missingKey {
                    return
                }
                throw SessionStorageError.unavailable
            }

            try verifyMissingKey()
            // App-group cleanup skips hidden directories. Both directories stay
            // on the same volume, so a crash exposes either complete profile.
            var archive = root.deletingLastPathComponent().appendingPathComponent(".nanogram-profile-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: archive, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try archive.setResourceValues(flags)
            let fresh = try open(root: archive, store: store, owner: true)
            let files = AccountStateFiles(protection: fresh.sessionProtection)
            let directory = archive.appendingPathComponent("accounts-metadata")
            try fm.createDirectory(at: directory, withIntermediateDirectories: false)
            try fm.createDirectory(at: archive.appendingPathComponent("logs/app-logs"), withIntermediateDirectories: true)
            // This is a new Telegram profile on an existing installation.
            // Keep independent passcode and wallet credentials intact.
            let state = AccountManagerAtomicState<TelegramAccountManagerTypes>()
            let bytes = try JSONEncoder().encode(state)
            let path = directory.appendingPathComponent("atomic-state").path
            try files.write(bytes, path: path)
            guard try files.read(path) == bytes else {
                throw SessionStorageError.invalid
            }
            try verifyMissingKey()
            guard renamex_np(root.path, archive.path, UInt32(RENAME_SWAP)) == 0 else {
                throw SessionStorageError.unavailable
            }
            return archive
        }
    }

    private static func openLocked(root: URL, store: SessionKeyStore, owner: Bool) throws -> ValueBoxEncryptionParameters {
        let fm = FileManager.default
        let reference = root.appendingPathComponent(".session-key-id")
        let legacy = root.appendingPathComponent(".tempkey")
        let metadata = root.appendingPathComponent("accounts-metadata")
        let id: String
        var item: Data
        if let bytes = try readSessionFileIfPresent(reference) {
            guard let string = String(data: bytes, encoding: .utf8), UUID(uuidString: string) != nil else {
                throw SessionStorageError.invalid
            }
            id = string
            do {
                item = try store.read(id)
            } catch SessionStorageError.missingKey {
                throw SessionStorageError.missingProfileKey(id)
            }
        } else {
            // Only the owning application may enrol a container. An extension that
            // runs before the first upgraded launch returns the system fallback.
            guard owner else {
                throw SessionStorageError.unavailable
            }
            var database: Data
            if let existing = try readSessionFileIfPresent(legacy) {
                guard existing.count == 32 || existing.count == 48 else {
                    throw SessionStorageError.invalid
                }
                database = existing
                if database.count == 32 {
                    database.append(self.randomKey().prefix(16))
                }
            } else {
                // Never invent a key for a populated container or an unreadable file.
                let entries = try fm.contentsOfDirectory(atPath: root.path)
                guard !entries.contains(where: { $0.hasPrefix("account-") || $0 == "accounts-metadata" }) else {
                    throw SessionStorageError.unavailable
                }
                database = self.randomKey() + self.randomKey().prefix(16)
            }
            id = UUID().uuidString
            item = Data([0]) + database + self.randomKey()
            try store.insert(item, id: id)
            guard try store.read(id) == item else {
                throw SessionStorageError.invalid
            }
            let handle = Data(id.utf8)
            try handle.write(to: reference, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            guard try readSessionFileIfPresent(reference) == handle else {
                throw SessionStorageError.invalid
            }
        }

        // The pending bit lives in Keychain. Only an interrupted adoption may accept
        // legacy JSON. Each file replacement is atomic and can be resumed independently.
        // One phase byte, the 32-byte database key and 16-byte salt, then
        // a separate random 32-byte key for the AEAD envelopes.
        guard item.count == 81, item[0] <= 1,
              let key = ValueBoxEncryptionParameters.Key(data: item.subdata(in: 1 ..< 33)),
              let salt = ValueBoxEncryptionParameters.Salt(data: item.subdata(in: 33 ..< 49)) else {
            throw SessionStorageError.invalid
        }
        let cipher = try SessionCipher(key: item.subdata(in: 49 ..< 81))
        let parameters = ValueBoxEncryptionParameters(forceEncryptionIfNoSet: owner, key: key, salt: salt, sessionProtection: cipher)
        if item[0] == 0 {
            guard owner else {
                throw SessionStorageError.unavailable
            }
            try cipher.migrateAccountFiles(metadataDirectory: metadata)
            if let previous = try readSessionFileIfPresent(legacy) {
                guard previous.count == 32 || previous.count == 48, item.dropFirst().starts(with: previous) else {
                    throw SessionStorageError.invalid
                }
                try fm.removeItem(at: legacy)
            }
            try migrateSessionDatabases(root: root, parameters: parameters)
            item[0] = 1
            try store.replace(item, id: id)
        } else if try readSessionFileIfPresent(legacy) != nil {
            // A downgrade may have written an unrelated key. Preserve both copies.
            throw SessionStorageError.invalid
        }
        return parameters
    }
}
#endif
