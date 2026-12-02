import Foundation
import XCTest
import SwiftSignalKit
import sqlcipher
@testable import Postbox

/// Device crash this pins (TestFlight 202611152047, at sign-up, SIGTRAP in `SqliteValueBox.prepareStatement` from
/// `MetadataTable.setUserVersion` in `openPostbox`): the first write to a fresh account database failed, the value box
/// recorded the metadata table anyway, and preparing the INSERT into the missing table trapped. The write must report
/// failure instead, leave the table unrecorded, and succeed once the database can be written again.
final class OpenPostboxFreshWriteTests: XCTestCase {
    private let queue = Queue(name: "OpenPostboxFreshWriteTests")
    private let basePath = NSTemporaryDirectory() + "OpenPostboxFreshWriteTests-" + UUID().uuidString
    private var savedBusyTimeout: Int32 = 0

    override func setUp() {
        super.setUp()
        try? FileManager.default.createDirectory(atPath: self.basePath, withIntermediateDirectories: true)
        self.savedBusyTimeout = SqliteValueBox.busyTimeoutMilliseconds
        SqliteValueBox.busyTimeoutMilliseconds = 100
    }

    override func tearDown() {
        SqliteValueBox.busyTimeoutMilliseconds = self.savedBusyTimeout
        let _ = try? FileManager.default.removeItem(atPath: self.basePath)
        super.tearDown()
    }

    private final class LockingConnection {
        private var handle: OpaquePointer?

        init?(path: String) {
            guard sqlite3_open_v2(path, &self.handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
                sqlite3_close(self.handle)
                return nil
            }
        }

        @discardableResult
        func execute(_ sql: String) -> Bool {
            return sqlite3_exec(self.handle, sql, nil, nil, nil) == SQLITE_OK
        }

        deinit {
            sqlite3_close(self.handle)
        }
    }

    func testFreshUserVersionWriteReportsFailureWhileTheDatabaseCannotBeWritten() {
        // All of it on the value box's queue: a SqliteValueBox must be used and released there (its deinit checks).
        self.queue.sync {
            guard let valueBox = SqliteValueBox(basePath: self.basePath, queue: self.queue, isTemporary: false, isReadOnly: false, useCaches: false, removeDatabaseOnError: true, encryptionParameters: nil, upgradeProgress: { _ in }) else {
                return XCTFail("the owner opens the fresh database")
            }

            // Another connection holds the write lock past the busy timeout, so the first write cannot be made.
            guard let locker = LockingConnection(path: self.basePath + "/db_sqlite") else {
                return XCTFail("could not open a second connection")
            }
            XCTAssertTrue(locker.execute("BEGIN IMMEDIATE"))

            let lockedTable = MetadataTable(valueBox: valueBox, table: MetadataTable.tableSpec(0), useCaches: false)
            XCTAssertNil(lockedTable.userVersion())
            XCTAssertFalse(writeFreshDatabaseUserVersion(25, metadataTable: lockedTable, valueBox: valueBox), "the write reports failure and does not trap")
            XCTAssertNil(lockedTable.userVersion(), "nothing was written")

            XCTAssertTrue(locker.execute("COMMIT"))

            let metadataTable = MetadataTable(valueBox: valueBox, table: MetadataTable.tableSpec(0), useCaches: false)
            XCTAssertTrue(writeFreshDatabaseUserVersion(25, metadataTable: metadataTable, valueBox: valueBox), "the failed table was not recorded, so it is created now")
            XCTAssertEqual(metadataTable.userVersion(), 25)
            valueBox.internalClose()
        }
    }
}
