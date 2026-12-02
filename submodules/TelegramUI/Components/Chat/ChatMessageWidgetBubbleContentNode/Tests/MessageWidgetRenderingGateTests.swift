import XCTest
import HardenedMedia
import MessageWidget
import ChatMessageWidgetBubbleContentNode

/// Whether widget messages render as widgets: the server's kill switch and the placement (Nanogram runs widgets only in
/// the runtime extension: the pill where this build or device has none), the user's switch
/// (`MessageWidgetLocalSettings.widgetsRun()`, Settings ▸ Nanogram Features ▸ Bot Widgets, off by default) and the
/// hardened media policy (Lockdown Mode) must all allow it.
final class MessageWidgetRenderingGateTests: XCTestCase {
    func testWidgetsRenderOnlyWhenNothingSwitchesThemOff() {
        XCTAssertTrue(chatMessageWidgetRenderingEnabled(serverKillSwitchEngaged: false, localSwitchOn: true, policy: .inactive))
        XCTAssertFalse(chatMessageWidgetRenderingEnabled(serverKillSwitchEngaged: true, localSwitchOn: true, policy: .inactive))
        XCTAssertFalse(chatMessageWidgetRenderingEnabled(serverKillSwitchEngaged: false, localSwitchOn: false, policy: .inactive))
    }

    func testLockdownModeShowsThePillInsteadOfRunningWidgets() {
        XCTAssertFalse(chatMessageWidgetRenderingEnabled(serverKillSwitchEngaged: false, localSwitchOn: true, policy: .lockdown))
    }

    /// This test process is the app as far as widgets go (it never calls `runWidgetsInThisProcess()`) and has no runtime
    /// extension, so it renders no widget whatever the user's switch says: never in the app's process.
    func testWithoutTheExtensionTheAppRendersNoWidgets() {
        XCTAssertTrue(MessageWidgetIsolation.requiresExtension)
        XCTAssertFalse(MessageWidgetIsolation.extensionAvailable)
        XCTAssertEqual(MessageWidgetIsolation.placement, .disabled)
        XCTAssertFalse(chatMessageWidgetRenderingEnabled())
    }

    /// The pill says why, most useful first: no extension here (the switch would not help), then the user's switch (the
    /// text says where to turn it on), then Lockdown Mode, then anything else (the kill switch, a widget that failed).
    func testThePillSaysWhy() {
        XCTAssertEqual(chatMessageWidgetPillReason(placement: .disabled, localSwitchOn: false, policy: .inactive), .noExtension)
        XCTAssertEqual(chatMessageWidgetPillReason(placement: .disabled, localSwitchOn: true, policy: .lockdown), .noExtension)
        XCTAssertEqual(chatMessageWidgetPillReason(placement: .extension, localSwitchOn: false, policy: .inactive), .switchedOff)
        XCTAssertEqual(chatMessageWidgetPillReason(placement: .extension, localSwitchOn: false, policy: .lockdown), .switchedOff)
        XCTAssertEqual(chatMessageWidgetPillReason(placement: .extension, localSwitchOn: true, policy: .lockdown), .lockdown)
        XCTAssertEqual(chatMessageWidgetPillReason(placement: .extension, localSwitchOn: true, policy: .inactive), .cannotShow)
    }
}
