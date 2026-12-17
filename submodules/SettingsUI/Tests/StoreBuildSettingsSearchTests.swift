import XCTest
import InAppPurchaseManager
@testable import SettingsUI

/// Settings search offers only rows that exist in the build: a store build has no Premium sales rows (they would only
/// open the neutral note) and no Bot Widgets row (owner, 2026-12-17).
final class StoreBuildSettingsSearchTests: XCTestCase {
    func testStoreBuildOffersPremiumRowsToPremiumUsersOnly() {
        let store = StorePurchasePolicy(isStoreBuild: true)
        XCTAssertFalse(settingsSearchOffersPremiumItems(policy: store, isPremium: false))
        XCTAssertTrue(settingsSearchOffersPremiumItems(policy: store, isPremium: true))
        XCTAssertTrue(settingsSearchOffersPremiumItems(policy: StorePurchasePolicy(isStoreBuild: false), isPremium: false))
    }

    func testBotWidgetsSearchRowFollowsTheScreensRowAvailability() {
        let without = nanogramFeaturesSearchOptionIds(botWidgetsAvailable: false)
        XCTAssertFalse(without.contains("bot-widgets"))
        XCTAssertTrue(without.contains("widgets"))

        let with = nanogramFeaturesSearchOptionIds(botWidgetsAvailable: true)
        // Same place as on the screen: right after Widgets.
        XCTAssertEqual(with.firstIndex(of: "bot-widgets"), (with.firstIndex(of: "widgets") ?? -2) + 1)
        XCTAssertEqual(with.filter { $0 != "bot-widgets" }, without)
    }

    func testStoreBuildBotWidgetsStateIsNeverAvailable() {
        XCTAssertFalse(NanogramBotWidgetsScreenState.make(on: true, extensionAvailable: true, policy: StorePurchasePolicy(isStoreBuild: true)).available)
    }
}
