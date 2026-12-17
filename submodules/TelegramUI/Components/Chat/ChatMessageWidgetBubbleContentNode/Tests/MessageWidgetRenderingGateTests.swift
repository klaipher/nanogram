import XCTest
import HardenedMedia
import MessageWidget
import InAppPurchaseManager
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
        XCTAssertEqual(chatMessageWidgetPillReason(placement: .disabled, localSwitchOn: false, policy: .inactive, buildAllowsWidgets: true), .noExtension)
        XCTAssertEqual(chatMessageWidgetPillReason(placement: .disabled, localSwitchOn: true, policy: .lockdown, buildAllowsWidgets: true), .noExtension)
        XCTAssertEqual(chatMessageWidgetPillReason(placement: .extension, localSwitchOn: false, policy: .inactive, buildAllowsWidgets: true), .switchedOff)
        XCTAssertEqual(chatMessageWidgetPillReason(placement: .extension, localSwitchOn: false, policy: .lockdown, buildAllowsWidgets: true), .switchedOff)
        XCTAssertEqual(chatMessageWidgetPillReason(placement: .extension, localSwitchOn: true, policy: .lockdown, buildAllowsWidgets: true), .lockdown)
        XCTAssertEqual(chatMessageWidgetPillReason(placement: .extension, localSwitchOn: true, policy: .inactive, buildAllowsWidgets: true), .cannotShow)
    }

    /// A store build has no switch and no widgets: the pill says so, never "turn them on in Settings", whatever else
    /// would apply.
    func testAStoreBuildPillNeverPointsToASwitch() {
        for placement in [MessageWidgetIsolation.Placement.disabled, .extension] {
            for localSwitchOn in [false, true] {
                for policy in [HardenedMediaPolicy.inactive, .lockdown] {
                    XCTAssertEqual(chatMessageWidgetPillReason(placement: placement, localSwitchOn: localSwitchOn, policy: policy, buildAllowsWidgets: false), .notSupported)
                }
            }
        }
    }

    /// A store build never renders a widget: the user's switch reaches the gate through `widgetsRun(allowedByBuild:)`.
    func testAStoreBuildRendersNoWidgetEvenWithTheSwitchStoredOn() {
        let name = "MessageWidgetRenderingGateTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else {
            XCTFail("no defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: MessageWidgetLocalSettings.widgetsEnabledKey)
        let storeSwitch = MessageWidgetLocalSettings.widgetsRun(defaults: defaults, allowedByBuild: StorePurchasePolicy(isStoreBuild: true).runsBotWidgets)
        let otherSwitch = MessageWidgetLocalSettings.widgetsRun(defaults: defaults, allowedByBuild: StorePurchasePolicy(isStoreBuild: false).runsBotWidgets)
        XCTAssertFalse(chatMessageWidgetRenderingEnabled(serverKillSwitchEngaged: false, localSwitchOn: storeSwitch, policy: .inactive))
        XCTAssertTrue(chatMessageWidgetRenderingEnabled(serverKillSwitchEngaged: false, localSwitchOn: otherSwitch, policy: .inactive))
    }
}
