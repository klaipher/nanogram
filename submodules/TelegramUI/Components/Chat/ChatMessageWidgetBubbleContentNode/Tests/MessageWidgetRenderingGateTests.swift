import XCTest
import HardenedMedia
import UnsupportedContentPill
import ChatMessageWidgetBubbleContentNode

/// Whether widget messages render as widgets: the server's kill switch, the app's own switch
/// (`MessageWidgetLocalSettings.widgetsRun()`, off in every build since 2026-12-01) and the hardened media policy
/// (Lockdown Mode) must all allow it.
final class MessageWidgetRenderingGateTests: XCTestCase {
    func testWidgetsRenderOnlyWhenNothingSwitchesThemOff() {
        XCTAssertTrue(chatMessageWidgetRenderingEnabled(serverKillSwitchEngaged: false, localSwitchOn: true, policy: .inactive))
        XCTAssertFalse(chatMessageWidgetRenderingEnabled(serverKillSwitchEngaged: true, localSwitchOn: true, policy: .inactive))
        XCTAssertFalse(chatMessageWidgetRenderingEnabled(serverKillSwitchEngaged: false, localSwitchOn: false, policy: .inactive))
    }

    func testLockdownModeShowsThePillInsteadOfRunningWidgets() {
        XCTAssertFalse(chatMessageWidgetRenderingEnabled(serverKillSwitchEngaged: false, localSwitchOn: true, policy: .lockdown))
    }

    /// App Review 5.6: the app does not render widgets, whatever an earlier build stored. (This test process never calls
    /// `MessageWidgetLocalSettings.runWidgetsInThisProcess()`.)
    func testTheAppRendersNoWidgets() {
        XCTAssertFalse(chatMessageWidgetRenderingEnabled())
    }

    /// The pill does not ask the user to update (no version shows widgets) and its button is not an Update button.
    func testThePillDoesNotAskForAnUpdate() {
        let strings = chatMessageWidgetPillStrings(title: "Unsupported message", buttonTitle: "OK")
        XCTAssertEqual(strings.title, "Unsupported message")
        XCTAssertEqual(strings.action, "OK")
        XCTAssertFalse(strings.text.lowercased().contains("update"))
        XCTAssertFalse(strings.text.lowercased().contains("telegram"))
    }
}
