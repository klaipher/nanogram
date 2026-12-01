import XCTest
@testable import SettingsUI

/// Settings search offers only what the user can see: the visible "Debug Settings" and "Send Report" rows are
/// searchable, and the `#all` query does not reveal hidden items in a release build (App Review 5.6).
final class SettingsSearchDebugItemsTests: XCTestCase {
    private func ids(_ items: [SettingsSearchableItem]) -> [String] {
        return items.compactMap { $0.id.base as? String }
    }

    func testDebugSettingsRowIsFoundBySearch() {
        let items = supportDiagnosticsSearchableItems()
        XCTAssertTrue(ids(searchSettingsItems(items: items, query: "debug")).contains("debug"))
        XCTAssertTrue(ids(searchSettingsItems(items: items, query: "Debug Settings")).contains("debug"))
    }

    func testSendReportRowIsFoundBySearch() {
        let items = supportDiagnosticsSearchableItems()
        XCTAssertTrue(ids(searchSettingsItems(items: items, query: "send report")).contains("send_report"))
    }

    func testSupportDiagnosticsItemsAreAllVisible() {
        for item in supportDiagnosticsSearchableItems() {
            XCTAssertTrue(item.isVisible, "\(item.id) must match a visible row")
        }
    }

    func testAllQueryDoesNotRevealHiddenItemsWhenShowAllIsOff() {
        let hidden = SettingsSearchableItem(id: "hidden/item", isVisible: false, present: { _, _, _ in })
        let items = supportDiagnosticsSearchableItems() + [hidden]
        let result = ids(searchSettingsItems(items: items, query: "#all", allowShowAll: false))
        XCTAssertFalse(result.contains("hidden/item"))
    }

    func testAllQueryListsHiddenItemsOnlyWhenAllowed() {
        let hidden = SettingsSearchableItem(id: "hidden/item", isVisible: false, present: { _, _, _ in })
        let result = ids(searchSettingsItems(items: [hidden], query: "#all", allowShowAll: true))
        XCTAssertEqual(result, ["hidden/item"])
    }

    func testShowAllIsBakedOffOutsideDebugBuilds() {
        #if DEBUG
        XCTAssertTrue(settingsSearchAllowsShowAll)
        #else
        XCTAssertFalse(settingsSearchAllowsShowAll)
        #endif
    }
}
