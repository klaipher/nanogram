import Foundation
import SwiftSignalKit
import XCTest

final class QueueIdentityTests: XCTestCase {
    private func transfer<T: Sendable>(_ value: T) -> T { value }

    func testQueuesWithEqualNamesRemainDistinctDuringNestedDispatch() {
        let first = transfer(Queue(name: "test.serial"))
        let second = transfer(Queue(name: "test.serial"))
        XCTAssertFalse(first.isCurrent())
        first.sync {
            guard first.isCurrent() else { return XCTFail("Missing queue identity") }
            XCTAssertFalse(second.isCurrent())
            var nested = false
            first.sync { nested = true }
            XCTAssertTrue(nested)
            second.sync {
                XCTAssertTrue(second.isCurrent())
                XCTAssertFalse(first.isCurrent())
            }
            XCTAssertTrue(first.isCurrent())
        }
        XCTAssertFalse(first.isCurrent())
    }

    func testTargetQueueIdentityFromChildQueue() {
        let parent = transfer(Queue(name: "test.parent"))
        let child = DispatchQueue(label: "test.child", target: parent.queue)
        child.sync {
            XCTAssertTrue(parent.isCurrent())
        }
    }
}
