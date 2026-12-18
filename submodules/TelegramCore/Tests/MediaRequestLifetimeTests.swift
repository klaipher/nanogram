import Foundation
import XCTest
import SwiftSignalKit
@testable import TelegramCore

final class MediaRequestLifetimeTests: XCTestCase {
    func testExpiredReferenceMustMakeProgressBeforeAnotherRefresh() {
        var gate = FileReferenceProgress()
        XCTAssertTrue(gate.beginRefresh())
        XCTAssertFalse(gate.beginRefresh())
        gate.received(bytes: 0)
        XCTAssertFalse(gate.beginRefresh())
        gate.received(bytes: 1024)
        XCTAssertTrue(gate.beginRefresh())
    }

    func testAlignedPrefixDoesNotCountAsProgressUntilRequestedBytesArrive() {
        var gate = FileReferenceProgress()
        XCTAssertTrue(gate.beginRefresh())
        let part: Range<Int64> = 4095 ..< 4096
        let aligned: Range<Int64> = 0 ..< 4096
        let prefix = Data(repeating: 0, count: 4095)
        XCTAssertTrue(gate.received(data: prefix, partRange: part, fetchRange: aligned).isEmpty)
        XCTAssertFalse(gate.beginRefresh())
        let slice = (Data([1]) + prefix + Data([42])).dropFirst()
        let actual = gate.received(data: slice, partRange: part, fetchRange: aligned)
        XCTAssertEqual(actual, Data([42]))
        XCTAssertTrue(gate.beginRefresh())
    }

    func testCancellationBeforeDispatchDoesNotStartNetworkWork() {
        let request = QueuedMediaRequest()
        request.dispose()
        request.start {
            XCTFail("A cancelled queued request started network work")
            return EmptyDisposable
        }
    }

    func testCancelDuringStartDisposesTransportOnce() {
        let request = QueuedMediaRequest()
        var count = 0
        request.start {
            request.dispose()
            return ActionDisposable { count += 1 }
        }
        request.dispose()
        XCTAssertEqual(count, 1)
    }
}
