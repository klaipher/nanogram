import Foundation
import XCTest
@testable import HardenedMedia

private final class CallFlag: @unchecked Sendable {
    var called = false
}

final class LockdownModeDetectionTests: XCTestCase {
    private func defaults(_ value: Bool?) -> UserDefaults {
        let suite = UserDefaults(suiteName: "HardenedMediaTests.\(UUID().uuidString)")!
        if let value {
            suite.set(value, forKey: LockdownMode.legacyDefaultsKey)
        }
        return suite
    }

    func testOfficialAnswerWinsWhenTheAppHoldsTheEntitlement() {
        let on = LockdownModeSources.make(hasStateEntitlement: true, officialAPI: { true }, defaults: defaults(false))
        XCTAssertTrue(LockdownMode.isEnabled(sources: on))
        let off = LockdownModeSources.make(hasStateEntitlement: true, officialAPI: { false }, defaults: defaults(true))
        XCTAssertFalse(LockdownMode.isEnabled(sources: off))
    }

    func testOfficialAPIIsNeverCalledWithoutTheEntitlement() {
        let flag = CallFlag()
        let sources = LockdownModeSources.make(hasStateEntitlement: false, officialAPI: { flag.called = true; return true }, defaults: defaults(nil))
        XCTAssertFalse(LockdownMode.isEnabled(sources: sources))
        XCTAssertFalse(flag.called)
    }

    func testLegacyDefaultsFlagIsTheFallback() {
        XCTAssertTrue(LockdownMode.isEnabled(sources: .make(hasStateEntitlement: false, officialAPI: { false }, defaults: defaults(true))))
        XCTAssertFalse(LockdownMode.isEnabled(sources: .make(hasStateEntitlement: false, officialAPI: { true }, defaults: defaults(false))))
        XCTAssertFalse(LockdownMode.isEnabled(sources: .make(hasStateEntitlement: false, officialAPI: { true }, defaults: defaults(nil))))
    }

    func testOnlyATrueEntitlementValueCountsAsHeld() {
        XCTAssertTrue(LockdownMode.entitlementValueGrantsAccess(kCFBooleanTrue))
        XCTAssertTrue(LockdownMode.entitlementValueGrantsAccess(true))
        XCTAssertFalse(LockdownMode.entitlementValueGrantsAccess(kCFBooleanFalse))
        XCTAssertFalse(LockdownMode.entitlementValueGrantsAccess(false))
        XCTAssertFalse(LockdownMode.entitlementValueGrantsAccess(nil))
        XCTAssertFalse(LockdownMode.entitlementValueGrantsAccess("true"))
        XCTAssertFalse(LockdownMode.entitlementValueGrantsAccess(["true"]))
    }

    func testMissingEntitlementFallsBackWithoutAborting() {
        XCTAssertFalse(LockdownMode.current && !LockdownMode.isEnabled(sources: .system))
    }

    #if !os(macOS)
    /// iOS reads only the public `LDMGlobalEnabled` default; the symbol lookup exists on macOS alone.
    func testIOSUsesOnlyTheDefaultsFlag() {
        XCTAssertNil(LockdownModeSources.system.officialState)
    }
    #endif
}

final class HardenedMediaPolicyTests: XCTestCase {
    func testInactivePolicyChangesNothing() {
        let policy = HardenedMediaPolicy.inactive
        XCTAssertTrue(policy.allowsAutomaticDownload(fromContact: false))
        XCTAssertTrue(policy.allowsAutoplay(fromContact: false))
        XCTAssertTrue(policy.generatesLinkPreviewsForReceivedLinks)
        XCTAssertFalse(policy.confirmsOutgoingLinkPreviews)
        XCTAssertTrue(policy.allowsCodeHighlighting)
        XCTAssertTrue(policy.allowsMiniAppAutoOpen)
        XCTAssertTrue(policy.allowsMessageWidgets)
    }

    func testLockdownKeepsContactsAndBlocksEveryoneElse() {
        let policy = HardenedMediaPolicy.lockdown
        XCTAssertTrue(policy.allowsAutomaticDownload(fromContact: true))
        XCTAssertFalse(policy.allowsAutomaticDownload(fromContact: false))
        XCTAssertTrue(policy.allowsAutoplay(fromContact: true))
        XCTAssertFalse(policy.allowsAutoplay(fromContact: false))
    }

    func testLockdownTurnsOffPreviewsHighlightingAndMiniAppAutoOpen() {
        let policy = HardenedMediaPolicy.lockdown
        XCTAssertFalse(policy.generatesLinkPreviewsForReceivedLinks)
        XCTAssertTrue(policy.confirmsOutgoingLinkPreviews)
        XCTAssertFalse(policy.allowsCodeHighlighting)
        XCTAssertFalse(policy.allowsMiniAppAutoOpen)
        XCTAssertFalse(policy.allowsMessageWidgets)
    }

    func testPolicyFollowsTheDetectedState() {
        XCTAssertEqual(HardenedMediaPolicy(lockdownModeEnabled: true), .lockdown)
        XCTAssertEqual(HardenedMediaPolicy(lockdownModeEnabled: false), .inactive)
    }
}

final class NotificationMediaPolicyTests: XCTestCase {
    func testLockdownKeepsMediaOutOfNotificationsFromNonContacts() {
        XCTAssertFalse(HardenedMediaPolicy.lockdown.allowsNotificationMedia(fromContact: false))
        XCTAssertTrue(HardenedMediaPolicy.lockdown.allowsNotificationMedia(fromContact: true))
    }

    func testNormalModeAttachesMediaAsBefore() {
        XCTAssertTrue(HardenedMediaPolicy.inactive.allowsNotificationMedia(fromContact: false))
        XCTAssertTrue(HardenedMediaPolicy.inactive.allowsNotificationMedia(fromContact: true))
    }
}
