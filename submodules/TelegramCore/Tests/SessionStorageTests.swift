#if os(iOS)
import Foundation
import XCTest
import Postbox
@testable import TelegramCore

final class SessionStorageTests: XCTestCase {
    private final class Store: SessionKeyStore {
        var items: [String: Data] = [:]
        var locked = false
        var interrupt = false

        func read(_ id: String) throws -> Data {
            guard !self.locked, let value = self.items[id] else {
                throw SessionStorageError.unavailable
            }
            return value
        }

        func insert(_ data: Data, id: String) throws {
            guard !self.locked, self.items[id] == nil else {
                throw SessionStorageError.unavailable
            }
            self.items[id] = data
        }

        func replace(_ data: Data, id: String) throws {
            guard !self.interrupt, !self.locked, self.items[id] != nil else {
                throw SessionStorageError.unavailable
            }
            self.items[id] = data
        }
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let store = Store()

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: self.root.path) {
            try FileManager.default.removeItem(at: self.root)
        }
        try super.tearDownWithError()
    }

    func testInterruptedMigrationAndExtensionRead() throws {
        let metadata = self.root.appendingPathComponent("accounts-metadata")
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        let legacy = self.root.appendingPathComponent(".tempkey")
        let old = Data(repeating: 17, count: 48)
        try old.write(to: legacy)
        let state = metadata.appendingPathComponent("atomic-state")
        let tokens = metadata.appendingPathComponent("login-tokens")
        let id = AccountRecordId(rawValue: 42)
        let record = AccountRecord<TelegramAccountManagerTypes.Attribute>(id: id, attributes: [], temporarySessionId: nil)
        let plaintext = try JSONEncoder().encode(AccountManagerAtomicState<TelegramAccountManagerTypes>(records: [id: record], currentRecordId: id))
        try plaintext.write(to: state)
        let tokenList = try JSONEncoder().encode([Data(repeating: 18, count: 32)])
        try tokenList.write(to: tokens)
        self.store.interrupt = true
        XCTAssertThrowsError(try SessionStorage.open(root: self.root, store: self.store, owner: true))
        self.store.interrupt = false
        let parameters = try SessionStorage.open(root: self.root, store: self.store, owner: true)
        XCTAssertEqual(parameters.key.data + parameters.salt.data, old)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertNotEqual(try Data(contentsOf: state), plaintext)
        XCTAssertNotEqual(try Data(contentsOf: tokens), tokenList)
        XCTAssertNil(AccountManager<TelegramAccountManagerTypes>.getCurrentRecords(basePath: metadata.path))
        let ext = try SessionStorage.open(root: self.root, store: self.store, owner: false)
        XCTAssertFalse(ext.forceEncryptionIfNoSet)
        XCTAssertEqual(self.store.items.count, 1)
        XCTAssertEqual(try AccountStateFiles(protection: ext.sessionProtection).read(tokens.path), tokenList)
        let current = AccountManager<TelegramAccountManagerTypes>.getCurrentRecords(basePath: metadata.path, encryptionParameters: ext)
        XCTAssertEqual(current?.currentId, id)
        try plaintext.write(to: state)
        XCTAssertNil(AccountManager<TelegramAccountManagerTypes>.getCurrentRecords(basePath: metadata.path, encryptionParameters: ext))
    }

    func testUnavailableKeyDoesNotRegenerate() throws {
        let first = try SessionStorage.open(root: self.root, store: self.store, owner: true)
        self.store.locked = true
        XCTAssertThrowsError(try SessionStorage.open(root: self.root, store: self.store, owner: true))
        XCTAssertThrowsError(try SessionStorage.open(root: self.root, store: Store(), owner: false))
        self.store.locked = false
        let reopened = try SessionStorage.open(root: self.root, store: self.store, owner: true)
        XCTAssertEqual(first.key.data, reopened.key.data)
        XCTAssertEqual(self.store.items.count, 1)
    }

    func testRejectTruncatedLegacyKeyWithoutWriting() throws {
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        let url = self.root.appendingPathComponent(".tempkey")
        let invalid = Data(repeating: 0, count: 31)
        try invalid.write(to: url)
        XCTAssertThrowsError(try SessionStorage.open(root: self.root, store: self.store, owner: true))
        XCTAssertEqual(try Data(contentsOf: url), invalid)
        XCTAssertTrue(self.store.items.isEmpty)
    }

    func testExtensionCannotEnrollAndMissingKeyFileCannotCreateOverAnAccount() throws {
        let account = self.root.appendingPathComponent("account-42")
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
        XCTAssertThrowsError(try SessionStorage.open(root: self.root, store: self.store, owner: false))
        XCTAssertThrowsError(try SessionStorage.open(root: self.root, store: self.store, owner: true))
        XCTAssertTrue(self.store.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: account.path))
    }

    func testOldKeyWithoutSaltIsPreserved() throws {
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        let old = Data(repeating: 19, count: 32)
        try old.write(to: self.root.appendingPathComponent(".tempkey"))
        let first = try SessionStorage.open(root: self.root, store: self.store, owner: true)
        XCTAssertEqual(first.key.data, old)
        let second = try SessionStorage.open(root: self.root, store: self.store, owner: false)
        XCTAssertEqual(first.salt.data, second.salt.data)
    }

    func testMediaKeySeparatedByAccountAndStableAcrossProcesses() throws {
        let first = try SessionStorage.open(root: self.root, store: self.store, owner: true)
        let second = try SessionStorage.open(root: self.root, store: self.store, owner: false)
        let account = try XCTUnwrap(first.sessionProtection?.sessionMediaKey(scope: "account-1"))
        XCTAssertTrue(account.protectWrites)
        XCTAssertEqual(account, second.sessionProtection?.sessionMediaKey(scope: "account-1"))
        XCTAssertNotEqual(account.key, first.key.data)
        XCTAssertNotEqual(account.key, first.sessionProtection?.sessionMediaKey(scope: "account-2")?.key)
        XCTAssertNotEqual(account.key, first.sessionProtection?.sessionMediaKey(scope: "accounts-metadata")?.key)
    }

    func testMigrationRetriesWithoutReplacingKeysOrAdmittingExtensions() throws {
        let database = self.root.appendingPathComponent("account-42/postbox/db")
        try FileManager.default.createDirectory(at: database, withIntermediateDirectories: true)
        let invalid = database.appendingPathComponent("db_sqlite")
        let bytes = Data(repeating: 5, count: 4096)
        try bytes.write(to: invalid)
        let old = Data(repeating: 19, count: 48)
        try old.write(to: self.root.appendingPathComponent(".tempkey"))
        XCTAssertThrowsError(try SessionStorage.open(root: self.root, store: self.store, owner: true))
        XCTAssertEqual(try Data(contentsOf: invalid), bytes)
        XCTAssertThrowsError(try SessionStorage.open(root: self.root, store: self.store, owner: false))
        XCTAssertEqual(self.store.items.count, 1)
    }

    func testContextAndAuthentication() throws {
        let cipher = try SessionCipher(key: Data(repeating: 1, count: 32))
        let message = Data(repeating: 5, count: 256)
        let context = Data("account-a".utf8)
        var data = try cipher.seal(message, context: context)
        XCTAssertNotEqual(data, try cipher.seal(message, context: context))
        XCTAssertEqual(try cipher.open(data, context: context), message)
        XCTAssertThrowsError(try cipher.open(data, context: Data("account-b".utf8)))
        data[data.count - 1] ^= 1
        XCTAssertThrowsError(try cipher.open(data, context: context))
        XCTAssertThrowsError(try cipher.open(message, context: context))
    }
}
#endif
