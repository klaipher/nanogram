import XCTest
import SwiftSignalKit
@testable import ShareScreen

// The share sheet's subscriptions (most of them Postbox views) end when the sheet goes away, not when its state is
// freed: in the field the state of a closed sheet stayed alive, with about 440 live views per use (APPCRIT-01). A
// counting signal stands in for a Postbox view: it is live from its start until its disposal.
final class ShareScreenSubscriptionsTests: XCTestCase {
    private final class LiveViews {
        private(set) var opened = 0
        private(set) var live = 0

        func view() -> Signal<Never, NoError> {
            return Signal { _ in
                self.opened += 1
                self.live += 1
                return ActionDisposable {
                    self.live -= 1
                }
            }
        }
    }

    func testStopEndsEverySubscriptionTheSheetHolds() {
        let subscriptions = ShareScreenSubscriptions()
        let views = LiveViews()
        // As the state holds them: the recent peers, the requirements, the page's details, a folder page.
        let slots = (0 ..< 4).map { _ in subscriptions.slot() }
        for slot in slots {
            slot.set(views.view().start())
        }
        XCTAssertEqual(views.live, 4)

        subscriptions.stop()

        XCTAssertEqual(views.live, 0)
        XCTAssertTrue(subscriptions.isStopped)
    }

    func testASlotSetAfterTheStopEndsAtOnce() {
        // A page of chats that completes after the sheet closed resubscribes the requirements and the details.
        let subscriptions = ShareScreenSubscriptions()
        let views = LiveViews()
        let requirements = subscriptions.slot()
        subscriptions.stop()

        requirements.set(views.view().start())

        XCTAssertEqual(views.opened, 1)
        XCTAssertEqual(views.live, 0)
    }

    func testASlotHandedOutAfterTheStopEndsWhatItIsGiven() {
        // A folder page's slots are made as the page loads.
        let subscriptions = ShareScreenSubscriptions()
        let views = LiveViews()
        subscriptions.stop()

        let folderPage = subscriptions.slot()
        folderPage.set(views.view().start())

        XCTAssertEqual(views.live, 0)
        XCTAssertEqual(subscriptions.liveSlotCount, 0)
    }

    func testANewSubscriptionInASlotEndsThePreviousOne() {
        // The requirements are subscribed again for every new page of chats: one set of views at a time.
        let subscriptions = ShareScreenSubscriptions()
        let views = LiveViews()
        let requirements = subscriptions.slot()
        for _ in 0 ..< 3 {
            requirements.set(views.view().start())
        }
        XCTAssertEqual(views.opened, 3)
        XCTAssertEqual(views.live, 1)

        subscriptions.stop()

        XCTAssertEqual(views.live, 0)
    }

    func testSlotsTheirOwnerDropsAreNotKept() {
        // A query replaces the folder pages' slots: the old ones must not pile up for the sheet's lifetime.
        let subscriptions = ShareScreenSubscriptions()
        let views = LiveViews()
        let kept = subscriptions.slot()
        kept.set(views.view().start())
        weak var dropped: MetaDisposable?
        do {
            let page = subscriptions.slot()
            page.set(views.view().start())
            page.dispose()
            dropped = page
        }

        XCTAssertNil(dropped)
        XCTAssertEqual(subscriptions.liveSlotCount, 1)
        XCTAssertEqual(views.live, 1)

        subscriptions.stop()

        XCTAssertEqual(views.live, 0)
    }

    func testStopIsIdempotent() {
        let subscriptions = ShareScreenSubscriptions()
        let views = LiveViews()
        let first = subscriptions.slot()
        first.set(views.view().start())
        let second = subscriptions.slot()
        second.set(views.view().start())

        subscriptions.stop()
        subscriptions.stop()

        XCTAssertEqual(views.live, 0)
        XCTAssertEqual(views.opened, 2)
    }
}
