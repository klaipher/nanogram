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

    /// The key is new (2026-12-02): an "on" stored by any earlier build (`.enabled` before 2026-11-11, `.enabled.2` from
    /// Debug Settings until 2026-12-01) does not turn widgets on.
    func testAnOldOnChoiceDoesNotTurnWidgetsOn() {
        let defaults = self.freshDefaults()
        defaults.set(true, forKey: "nanogram.messageWidgets.enabled")
        defaults.set(true, forKey: "nanogram.messageWidgets.enabled.2")
        XCTAssertEqual(MessageWidgetLocalSettings.widgetsEnabledKey, "nanogram.messageWidgets.enabled.3")
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsEnabled(defaults: defaults))
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsRun(defaults: defaults, allowedByBuild: true))
    }

    /// Debug ▸ Reset Debug Settings turns the Bot Widgets switch (and the stored wallet flag) back off (r1215 SET-12).
    func testResetToDefaultsTurnsWidgetsAndWalletOff() {
        let defaults = self.freshDefaults()
        MessageWidgetLocalSettings.setWidgetsEnabled(true, defaults: defaults)
        MessageWidgetLocalSettings.setWalletEnabled(true, defaults: defaults)
        MessageWidgetLocalSettings.resetToDefaults(defaults: defaults)
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsEnabled(defaults: defaults))
        XCTAssertFalse(MessageWidgetLocalSettings.walletEnabled(defaults: defaults))
        MessageWidgetLocalSettings.resetToDefaults(defaults: defaults)
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsEnabled(defaults: defaults), "a reset of a default state changes nothing")
    }

    func testTheStoredSwitchTurnsWidgetsOnAndOff() {
        let defaults = self.freshDefaults()
        MessageWidgetLocalSettings.setWidgetsEnabled(true, defaults: defaults)
        XCTAssertTrue(MessageWidgetLocalSettings.widgetsEnabled(defaults: defaults))
        MessageWidgetLocalSettings.setWidgetsEnabled(false, defaults: defaults)
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsEnabled(defaults: defaults))
    }

    /// Owner, 2026-12-02: the app follows the user's switch (Settings ▸ Nanogram Features ▸ Bot Widgets); where the widget
    /// runs is `MessageWidgetIsolation`'s (only the extension in the app).
    func testTheAppFollowsTheUsersSwitch() {
        let defaults = self.freshDefaults()
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsRun(defaults: defaults, allowedByBuild: true), "off by default")
        MessageWidgetLocalSettings.setWidgetsEnabled(true, defaults: defaults)
        XCTAssertTrue(MessageWidgetLocalSettings.widgetsRun(defaults: defaults, allowedByBuild: true))
        MessageWidgetLocalSettings.setWidgetsEnabled(false, defaults: defaults)
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsRun(defaults: defaults, allowedByBuild: true))
    }

    /// A store build never runs widgets, whatever the user's stored switch says; a non-store build follows it.
    func testAStoreBuildNeverRunsWidgetsWhateverIsStored() {
        let defaults = self.freshDefaults()
        MessageWidgetLocalSettings.setWidgetsEnabled(true, defaults: defaults)
        XCTAssertTrue(MessageWidgetLocalSettings.widgetsEnabled(defaults: defaults))
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsRun(defaults: defaults, allowedByBuild: false))
        XCTAssertTrue(MessageWidgetLocalSettings.widgetsRun(defaults: defaults, allowedByBuild: true))
        MessageWidgetLocalSettings.setWidgetsEnabled(false, defaults: defaults)
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsRun(defaults: defaults, allowedByBuild: false))
        XCTAssertFalse(MessageWidgetLocalSettings.widgetsRun(defaults: defaults, allowedByBuild: true))
    }

    /// The store gate holds in the app: only a process that runs widgets itself (the widget harness, which calls
    /// `runWidgetsInThisProcess()`; this test process never does) lifts it.
    func testOnlyAProcessThatRunsWidgetsItselfLiftsTheStoreGate() {
        XCTAssertFalse(MessageWidgetLocalSettings.processRunsWidgetsItself())
        XCTAssertFalse(MessageWidgetLocalSettings.buildAllowsWidgets(false))
        XCTAssertTrue(MessageWidgetLocalSettings.buildAllowsWidgets(true))
    }

    /// The wallet stays off in the app whatever is stored: no screen offers it. This test process never calls
    /// `runWidgetsInThisProcess()`.
    func testTheAppNeverGivesWidgetsTheWallet() {
        let defaults = self.freshDefaults()
        MessageWidgetLocalSettings.setWidgetsEnabled(true, defaults: defaults)
        MessageWidgetLocalSettings.setWalletEnabled(true, defaults: defaults)
        XCTAssertFalse(MessageWidgetLocalSettings.walletRuns(defaults: defaults))
    }

    /// The widget harness's process follows the stored wallet switch.
    func testAProcessThatRunsWidgetsFollowsTheWalletSwitch() {
        let defaults = self.freshDefaults()
        XCTAssertFalse(MessageWidgetLocalSettings.walletRuns(defaults: defaults, allowedInThisProcess: true))
        MessageWidgetLocalSettings.setWalletEnabled(true, defaults: defaults)
        XCTAssertTrue(MessageWidgetLocalSettings.walletRuns(defaults: defaults, allowedInThisProcess: true))
    }
}
