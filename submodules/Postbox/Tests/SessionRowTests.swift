#if os(iOS)
import Foundation
import XCTest
import SwiftSignalKit
import CryptoKit
@testable import Postbox

final class SessionRowTests: XCTestCase {
    private final class Protection: SessionDataProtection {
        let key = SymmetricKey(size: .bits256)
        var refuseWrites = false

        func seal(_ data: Data, context: Data) throws -> Data {
            guard !self.refuseWrites, let box = try AES.GCM.seal(data, using: self.key, authenticating: context).combined else {
                throw CocoaError(.fileWriteUnknown)
            }
            return box
        }

        func open(_ data: Data, context: Data) throws -> Data {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: self.key, authenticating: context)
        }
    }

    func testMigrationIsTransactionalAndScoped() {
        let queue = Queue(name: "SessionRows")
        queue.sync {
            let path = NSTemporaryDirectory() + "/session-rows-" + UUID().uuidString
            defer { try? FileManager.default.removeItem(atPath: path) }
            let cipher = Protection()
            let key = "test-session"
            let original = Data(repeating: 5, count: 256)
            let spec = KeychainTable.tableSpec(1)
            func open() -> SqliteValueBox? {
                return SqliteValueBox(basePath: path, queue: queue, isTemporary: false, isReadOnly: false, useCaches: false, removeDatabaseOnError: false, encryptionParameters: nil, upgradeProgress: { _ in })
            }
            do {
                guard let db = open() else {
                    return XCTFail("open")
                }
                defer { db.internalClose() }
                let table = KeychainTable(valueBox: db, table: spec, useCaches: false)
                db.begin()
                table.set(key, value: original)
                db.commit()
                cipher.refuseWrites = true
                XCTAssertFalse(KeychainTable.prepareProtection(valueBox: db, account: "A", protection: cipher, readOnly: false))
                XCTAssertEqual(table.get(key), original)
                cipher.refuseWrites = false
                XCTAssertTrue(KeychainTable.prepareProtection(valueBox: db, account: "A", protection: cipher, readOnly: false))
                XCTAssertEqual(table.get(key), original)
                XCTAssertNotEqual(db.get(spec, key: ValueBoxKey(key))?.makeData(), original)
            }
            guard let db = open() else {
                return XCTFail("reopen")
            }
            defer { db.internalClose() }
            XCTAssertFalse(KeychainTable.prepareProtection(valueBox: db, account: "B", protection: cipher, readOnly: true))
            XCTAssertFalse(KeychainTable.prepareProtection(valueBox: db, account: "A", protection: Protection(), readOnly: true))
            XCTAssertTrue(KeychainTable.prepareProtection(valueBox: db, account: "A", protection: cipher, readOnly: true))
            let table = KeychainTable(valueBox: db, table: spec, useCaches: false)
            XCTAssertEqual(table.get(key), original)
            db.begin()
            table.set(key, value: Data([1, 2, 3]))
            db.commit()
            XCTAssertEqual(table.get(key), Data([1, 2, 3]))
            db.begin()
            table.remove(key)
            db.commit()
            XCTAssertNil(table.get(key))
        }
    }
}
#endif
