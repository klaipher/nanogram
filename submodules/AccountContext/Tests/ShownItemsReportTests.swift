import XCTest
import AccountContext

// Owner decision 2026-12-02: a chat's open polls are refreshed only while they are on screen. The chat reports what it
// shows to the account's tracker; `ShownItemsReport` decides when a report is due.
final class ShownItemsReportTests: XCTestCase {
    func testTheFirstShownSetIsReported() {
        var report = ShownItemsReport<Int>()
        XCTAssertEqual(report.update(visible: [1, 2], isShown: true), [1, 2])
        XCTAssertEqual(report.reported, [1, 2])
    }

    func testAnUnchangedSetIsNotReportedAgain() {
        var report = ShownItemsReport<Int>()
        let _ = report.update(visible: [1, 2], isShown: true)
        XCTAssertNil(report.update(visible: [2, 1], isShown: true))
    }

    func testNothingIsShownWhileTheScreenIsNot() {
        var report = ShownItemsReport<Int>()
        let _ = report.update(visible: [1], isShown: true)
        XCTAssertEqual(report.update(visible: [1], isShown: false), [], "a covered or backgrounded chat kept its polls")
        XCTAssertNil(report.update(visible: [1, 2], isShown: false), "a hidden chat reported again")
        XCTAssertEqual(report.update(visible: [1, 2], isShown: true), [1, 2], "the polls were not reported on return")
    }

    func testNothingVisibleAtFirstReportsNothing() {
        var report = ShownItemsReport<Int>()
        XCTAssertNil(report.update(visible: [], isShown: true))
        XCTAssertNil(report.update(visible: [], isShown: false))
    }

    func testAScrollReportsTheNewSet() {
        var report = ShownItemsReport<Int>()
        let _ = report.update(visible: [1, 2], isShown: true)
        XCTAssertEqual(report.update(visible: [2, 3], isShown: true), [2, 3])
        XCTAssertEqual(report.update(visible: [], isShown: true), [])
    }
}
