import XCTest
@testable import MessageWidget

/// widget-sandbox v0.5.0 (the final review's #6): an account's wallet availability belongs to the host object that set it
/// last, so an older account context released after a newer one took over does not take the wallet away from widgets.
final class WalletAvailabilityTests: XCTestCase {
    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: MessageWidgetLocalSettings.walletEnabledKey)
        super.tearDown()
    }

    /// Nanogram: the wallet stays off for widgets until the local switch is on, whatever the host says.
    func testTheWalletIsOffWhileTheLocalSwitchIsOff() {
        let accountId: Int64 = 9_000_003
        let owner = NSObject()
        MessageWidgetWalletAvailability.set(true, accountId: accountId, owner: ObjectIdentifier(owner))
        XCTAssertTrue(MessageWidgetWalletAvailability.isReady(accountId: accountId, walletRuns: true))
        XCTAssertFalse(MessageWidgetWalletAvailability.isReady(accountId: accountId, walletRuns: false))
        MessageWidgetWalletAvailability.release(accountId: accountId, owner: ObjectIdentifier(owner))
    }

    /// App Review 5.6 (2026-12-01): the app never gives widgets the wallet, even with the old stored switch on and the host
    /// saying the account has one. (This test process never calls `runWidgetsInThisProcess()`.)
    func testTheAppNeverGivesWidgetsTheWalletWhateverIsStored() {
        let accountId: Int64 = 9_000_004
        let owner = NSObject()
        MessageWidgetLocalSettings.setWalletEnabled(true)
        MessageWidgetWalletAvailability.set(true, accountId: accountId, owner: ObjectIdentifier(owner))
        XCTAssertFalse(MessageWidgetLocalSettings.shipsEnabled)
        XCTAssertFalse(MessageWidgetLocalSettings.walletRuns())
        XCTAssertFalse(MessageWidgetWalletAvailability.isReady(accountId: accountId))
        MessageWidgetWalletAvailability.release(accountId: accountId, owner: ObjectIdentifier(owner))
    }

    func testTheWalletSwitchIsOffByDefault() {
        UserDefaults.standard.removeObject(forKey: MessageWidgetLocalSettings.walletEnabledKey)
        XCTAssertFalse(MessageWidgetLocalSettings.walletEnabled())
    }

    func testAnOlderOwnerReleasingLeavesTheNewerOnesAnswer() {
        let accountId: Int64 = 9_000_001
        let old = NSObject()
        let new = NSObject()
        MessageWidgetWalletAvailability.set(true, accountId: accountId, owner: ObjectIdentifier(old))
        MessageWidgetWalletAvailability.set(true, accountId: accountId, owner: ObjectIdentifier(new))
        MessageWidgetWalletAvailability.release(accountId: accountId, owner: ObjectIdentifier(old))
        XCTAssertTrue(MessageWidgetWalletAvailability.isReady(accountId: accountId, walletRuns: true))
        MessageWidgetWalletAvailability.release(accountId: accountId, owner: ObjectIdentifier(new))
        XCTAssertFalse(MessageWidgetWalletAvailability.isReady(accountId: accountId, walletRuns: true))
    }

    /// Only a change posts: the bubbles lay out again once.
    func testOnlyAChangePosts() {
        let accountId: Int64 = 9_000_002
        let owner = NSObject()
        // Notices earlier tests' changes queued are delivered first, outside the count.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        var posts = 0
        let observer = NotificationCenter.default.addObserver(forName: MessageWidgetAvailability.didChangeNotification, object: nil, queue: nil, using: { _ in
            posts += 1
        })
        defer {
            NotificationCenter.default.removeObserver(observer)
        }
        // The notice is posted on a later main-queue turn (MessageWidgetAvailability.noteChange).
        MessageWidgetWalletAvailability.set(true, accountId: accountId, owner: ObjectIdentifier(owner))
        MessageWidgetWalletAvailability.set(true, accountId: accountId, owner: ObjectIdentifier(owner))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(posts, 1)
        MessageWidgetWalletAvailability.release(accountId: accountId, owner: ObjectIdentifier(owner))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(posts, 2)
    }
}
