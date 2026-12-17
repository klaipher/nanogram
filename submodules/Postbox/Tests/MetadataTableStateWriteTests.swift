import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// Every update batch sets the account state again, and many leave it as it was. SQLite does not compare a replaced
/// row with the old one, so an identical state used to dirty its page and append a WAL frame (r1215 IO-1).
final class MetadataTableStateWriteTests: XCTestCase {
    private final class State: PostboxCoding {
        let pts: Int32

        init(pts: Int32) {
            self.pts = pts
        }

        init(decoder: PostboxDecoder) {
            self.pts = decoder.decodeInt32ForKey("p", orElse: 0)
        }

        func encode(_ encoder: PostboxEncoder) {
            encoder.encodeInt32(self.pts, forKey: "p")
        }
    }

    private func commitFrames(_ valueBox: SqliteValueBox, _ f: () -> Void) -> Int {
        valueBox.begin()
        f()
        valueBox.commit()
        return valueBox.takeLastCommitAppendedFrames()
    }

    func testAnIdenticalStateAddsNoWalFramesAndAChangedOneDoes() {
        let queue = Queue(name: "MetadataTableStateWriteTests")
        let directory = NSTemporaryDirectory() + "MetadataTableStateWrite-" + UUID().uuidString
        defer { let _ = try? FileManager.default.removeItem(atPath: directory) }
        queue.sync {
            guard let valueBox = SqliteValueBox(basePath: directory, queue: queue, isTemporary: true, isReadOnly: false, useCaches: true, removeDatabaseOnError: true, encryptionParameters: nil, upgradeProgress: { _ in }, inMemory: false) else {
                return XCTFail("could not open the database")
            }
            let table = MetadataTable(valueBox: valueBox, table: MetadataTable.tableSpec(1), useCaches: true)
            let first = self.commitFrames(valueBox) { table.setState(State(pts: 5)) }
            XCTAssertGreaterThan(first, 0, "a new state is written")
            let identical = self.commitFrames(valueBox) { table.setState(State(pts: 5)) }
            XCTAssertEqual(identical, 0, "an identical state writes nothing")
            let changed = self.commitFrames(valueBox) { table.setState(State(pts: 6)) }
            XCTAssertGreaterThan(changed, 0, "a changed state is written")
            valueBox.internalClose()
        }
    }
}
