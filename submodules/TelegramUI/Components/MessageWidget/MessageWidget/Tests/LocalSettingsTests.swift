import XCTest
@testable import MessageWidget

final class LocalSettingsTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "LocalSettingsTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else {
            XCTFail("no defaults suite")
            return .standard
        }
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testWidgetsAreOffOnAFreshInstall() {
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsEnabled(defaults: self.freshDefaults()))
    }

    func testAnOldOnChoiceDoesNotTurnWidgetsOn() {
        let defaults = self.freshDefaults()
        defaults.set(true, forKey: "nanogram.messageWidgets.enabled")
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsEnabled(defaults: defaults))
    }

    func testTheStoredSwitchTurnsWidgetsOnAndOff() {
        let defaults = self.freshDefaults()
        MessageWidgetLocalSettings.setWidgetsEnabled(true, defaults: defaults)
        XCTAssertTrue(MessageWidgetLocalSettings.widgetsEnabled(defaults: defaults))
        MessageWidgetLocalSettings.setWidgetsEnabled(false, defaults: defaults)
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsEnabled(defaults: defaults))
    }

    /// App Review 5.6 (2026-12-01): the app does not ship message widgets, so they stay off even where an earlier build
    /// stored "on" (Debug Settings had the switch). This test process never calls `runWidgetsInThisProcess()`.
    func testTheAppRunsNoWidgetsWhateverIsStored() {
        XCTAssertFalse(MessageWidgetLocalSettings.shipsEnabled)
        let defaults = self.freshDefaults()
        MessageWidgetLocalSettings.setWidgetsEnabled(true, defaults: defaults)
        MessageWidgetLocalSettings.setWalletEnabled(true, defaults: defaults)
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsRun(defaults: defaults))
        XCTAssertFalse(MessageWidgetLocalSettings.walletRuns(defaults: defaults))
    }

    /// The widget harness's process follows the stored switches.
    func testAProcessThatRunsWidgetsFollowsTheStoredSwitches() {
        let defaults = self.freshDefaults()
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsRun(defaults: defaults, allowedInThisProcess: true))
        MessageWidgetLocalSettings.setWidgetsEnabled(true, defaults: defaults)
        XCTAssertTrue(MessageWidgetLocalSettings.widgetsRun(defaults: defaults, allowedInThisProcess: true))
        XCTAssertFalse(MessageWidgetLocalSettings.walletRuns(defaults: defaults, allowedInThisProcess: true))
        MessageWidgetLocalSettings.setWalletEnabled(true, defaults: defaults)
        XCTAssertTrue(MessageWidgetLocalSettings.walletRuns(defaults: defaults, allowedInThisProcess: true))
    }
}
