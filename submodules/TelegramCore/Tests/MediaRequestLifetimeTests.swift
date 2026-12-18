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
