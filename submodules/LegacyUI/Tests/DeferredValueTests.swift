import XCTest
@testable import LegacyUI

final class DeferredValueTests: XCTestCase {
    func testNothingIsBuiltUntilTheFirstRead() {
        var builds = 0
        let value = DeferredValue<Int, String>(initial: "initial", build: { input in
            builds += 1
            return "built \(input)"
        })
        value.set(1)
        value.set(2)
        XCTAssertEqual(builds, 0)
        XCTAssertEqual(value.get(), "built 2", "a newer input replaces an unread one without building it")
        XCTAssertEqual(builds, 1)
    }

    func testAReadWithoutAnInputGivesTheInitialValue() {
        let value = DeferredValue<Int, String>(initial: "initial", build: { _ in "built" })
        XCTAssertEqual(value.get(), "initial")
    }

    func testASecondReadDoesNotBuildAgain() {
        var builds = 0
        let value = DeferredValue<Int, Int>(initial: 0, build: { input in
            builds += 1
            return input * 10
        })
        value.set(4)
        XCTAssertEqual(value.get(), 40)
        XCTAssertEqual(value.get(), 40)
        XCTAssertEqual(builds, 1)
    }

    func testAnInputAfterAReadIsBuiltOnTheNextRead() {
        let value = DeferredValue<Int, Int>(initial: 0, build: { $0 * 10 })
        value.set(1)
        XCTAssertEqual(value.get(), 10)
        value.set(2)
        XCTAssertEqual(value.get(), 20, "a language change is seen by the next read")
    }

    func testConcurrentReadsBuildOnce() {
        var builds = 0
        let value = DeferredValue<Int, Int>(initial: 0, build: { input in
            builds += 1
            Thread.sleep(forTimeInterval: 0.05)
            return input
        })
        value.set(7)
        let group = DispatchGroup()
        for _ in 0 ..< 8 {
            DispatchQueue.global().async(group: group) {
                XCTAssertEqual(value.get(), 7)
            }
        }
        group.wait()
        XCTAssertEqual(builds, 1)
    }
}
