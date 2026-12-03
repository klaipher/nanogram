import XCTest
@testable import Display

final class NavigationPopPreparationTests: XCTestCase {
    private typealias Preparation = NavigationPopPreparation<Int>

    private func canPrepare(isInFocus: Bool = true, hasTransition: Bool = false, hasInteractivePop: Bool = false, hasPendingChild: Bool = false, controllerCount: Int = 2) -> Bool {
        return Preparation.canPrepare(isInFocus: isInFocus, hasTransition: hasTransition, hasInteractivePop: hasInteractivePop, hasPendingChild: hasPendingChild, controllerCount: controllerCount)
    }

    func testPreparesOnlyAnIdleTopScreenWithAScreenBeneath() {
        XCTAssertTrue(self.canPrepare())
        XCTAssertFalse(self.canPrepare(isInFocus: false))
        XCTAssertFalse(self.canPrepare(hasTransition: true))
        XCTAssertFalse(self.canPrepare(hasInteractivePop: true))
        XCTAssertFalse(self.canPrepare(hasPendingChild: true))
        XCTAssertFalse(self.canPrepare(controllerCount: 1))
        XCTAssertFalse(self.canPrepare(controllerCount: 0))
    }

    func testPreparedForTheSameScreenAndLayoutOnly() {
        let a = NSObject()
        let b = NSObject()
        var preparation = Preparation()
        XCTAssertFalse(preparation.isPrepared(controller: ObjectIdentifier(a), layout: 1))
        preparation.markPrepared(controller: ObjectIdentifier(a), layout: 1, at: 0.0)
        XCTAssertTrue(preparation.isPrepared(controller: ObjectIdentifier(a), layout: 1))
        XCTAssertFalse(preparation.isPrepared(controller: ObjectIdentifier(a), layout: 2), "a new layout needs the screen laid out again")
        XCTAssertFalse(preparation.isPrepared(controller: ObjectIdentifier(b), layout: 1), "only one screen is held")
    }

    func testMarkingAnotherScreenReplacesTheFirstAndResetForgetsIt() {
        let a = NSObject()
        let b = NSObject()
        var preparation = Preparation()
        preparation.markPrepared(controller: ObjectIdentifier(a), layout: 1, at: 0.0)
        preparation.markPrepared(controller: ObjectIdentifier(b), layout: 1, at: 0.0)
        XCTAssertFalse(preparation.isPrepared(controller: ObjectIdentifier(a), layout: 1))
        XCTAssertTrue(preparation.isPrepared(controller: ObjectIdentifier(b), layout: 1))
        XCTAssertEqual(preparation.reset(), ObjectIdentifier(b))
        XCTAssertFalse(preparation.isPrepared(controller: ObjectIdentifier(b), layout: 1))
        XCTAssertNil(preparation.reset())
    }

    func testIdleDelayIsShortOfASecond() {
        XCTAssertGreaterThan(Preparation.idleDelay, 0.0)
        XCTAssertLessThan(Preparation.idleDelay, 1.0)
    }

    func testContentChangeMakesThePreparedScreenUnprepared() {
        let a = NSObject()
        let b = NSObject()
        var preparation = Preparation()
        preparation.markPrepared(controller: ObjectIdentifier(a), layout: 1, at: 0.0)
        preparation.noteContentChange(controller: ObjectIdentifier(b))
        XCTAssertTrue(preparation.isPrepared(controller: ObjectIdentifier(a), layout: 1), "another screen's change is not ours")
        preparation.noteContentChange(controller: ObjectIdentifier(a))
        XCTAssertFalse(preparation.isPrepared(controller: ObjectIdentifier(a), layout: 1))
        preparation.markPrepared(controller: ObjectIdentifier(a), layout: 1, at: 0.0)
        XCTAssertTrue(preparation.isPrepared(controller: ObjectIdentifier(a), layout: 1), "preparing again draws the change")
    }

    func testContentChangeWithNothingPreparedIsIgnoredAndResetClearsIt() {
        let a = NSObject()
        var preparation = Preparation()
        preparation.noteContentChange(controller: ObjectIdentifier(a))
        preparation.markPrepared(controller: ObjectIdentifier(a), layout: 1, at: 0.0)
        XCTAssertTrue(preparation.isPrepared(controller: ObjectIdentifier(a), layout: 1))
        preparation.noteContentChange(controller: ObjectIdentifier(a))
        preparation.reset()
        preparation.markPrepared(controller: ObjectIdentifier(a), layout: 1, at: 0.0)
        XCTAssertTrue(preparation.isPrepared(controller: ObjectIdentifier(a), layout: 1))
    }

    // Owner decision 2026-12-02: a covered screen whose content keeps changing (the chat list under an open chat) is
    // drawn again at most once per 10 s, counted from its last preparation.
    func testContentChangeIsDrawnAgainAtMostOncePerTenSeconds() {
        let a = NSObject()
        var preparation = Preparation()
        XCTAssertEqual(Preparation.contentRefreshInterval, 10.0)
        preparation.markPrepared(controller: ObjectIdentifier(a), layout: 1, at: 100.0)
        preparation.noteContentChange(controller: ObjectIdentifier(a))
        XCTAssertEqual(preparation.preparationDelay(controller: ObjectIdentifier(a), layout: 1, now: 101.0), 9.0, accuracy: 1e-9, "a change 1 s after the preparation waits until 10 s after it")
        XCTAssertEqual(preparation.preparationDelay(controller: ObjectIdentifier(a), layout: 1, now: 109.9), Preparation.idleDelay, accuracy: 1e-9, "never sooner than the idle delay")
        XCTAssertEqual(preparation.preparationDelay(controller: ObjectIdentifier(a), layout: 1, now: 150.0), Preparation.idleDelay, accuracy: 1e-9, "a change long after the preparation waits only for idle")
        preparation.markPrepared(controller: ObjectIdentifier(a), layout: 1, at: 110.0)
        preparation.noteContentChange(controller: ObjectIdentifier(a))
        XCTAssertEqual(preparation.preparationDelay(controller: ObjectIdentifier(a), layout: 1, now: 110.5), 9.5, accuracy: 1e-9, "the interval counts from the latest preparation")
    }

    func testOnlyAContentChangeOfThePreparedScreenWaits() {
        let a = NSObject()
        let b = NSObject()
        var preparation = Preparation()
        XCTAssertEqual(preparation.preparationDelay(controller: ObjectIdentifier(a), layout: 1, now: 0.0), Preparation.idleDelay, "nothing prepared yet")
        preparation.markPrepared(controller: ObjectIdentifier(a), layout: 1, at: 100.0)
        preparation.noteContentChange(controller: ObjectIdentifier(a))
        XCTAssertEqual(preparation.preparationDelay(controller: ObjectIdentifier(a), layout: 2, now: 101.0), Preparation.idleDelay, "a new layout (rotation, split) is laid out at idle as before")
        XCTAssertEqual(preparation.preparationDelay(controller: ObjectIdentifier(b), layout: 1, now: 101.0), Preparation.idleDelay, "another screen beneath is prepared at idle")
        preparation.reset()
        XCTAssertEqual(preparation.preparationDelay(controller: ObjectIdentifier(a), layout: 1, now: 101.0), Preparation.idleDelay, "a swipe took the screen: the next preparation is at idle")
    }

    // Review W3: a pop by the back button within the 10 s wait shows the prepared screen as it was drawn, without the rows
    // that changed since. Such a pop draws it as it inserts it (the swipe's start always does); without a change the
    // preparation's drawing holds and nothing is drawn on the main thread.
    func testAPopDrawsThePreparedScreenAtOnceOnlyWhenItsRowsChanged() {
        let a = NSObject()
        let b = NSObject()
        var preparation = Preparation()
        XCTAssertFalse(preparation.popNeedsSynchronousDisplay(controller: ObjectIdentifier(a)), "nothing prepared: upstream's pop")
        preparation.markPrepared(controller: ObjectIdentifier(a), layout: 1, at: 100.0)
        XCTAssertFalse(preparation.popNeedsSynchronousDisplay(controller: ObjectIdentifier(a)), "drawn and unchanged")
        preparation.noteContentChange(controller: ObjectIdentifier(a))
        XCTAssertTrue(preparation.popNeedsSynchronousDisplay(controller: ObjectIdentifier(a)), "changed while the refresh waits")
        XCTAssertFalse(preparation.popNeedsSynchronousDisplay(controller: ObjectIdentifier(b)), "another screen was not prepared")
        preparation.markPrepared(controller: ObjectIdentifier(a), layout: 1, at: 110.0)
        XCTAssertFalse(preparation.popNeedsSynchronousDisplay(controller: ObjectIdentifier(a)), "the refresh drew the change")
        preparation.noteContentChange(controller: ObjectIdentifier(a))
        preparation.reset()
        XCTAssertFalse(preparation.popNeedsSynchronousDisplay(controller: ObjectIdentifier(a)), "forgotten: nothing is known about it")
    }

    func testAnArmedPreparationIsMovedOnlyToASoonerDeadline() {
        XCTAssertTrue(Preparation.shouldRearm(armedDeadline: nil, deadline: 5.0), "nothing armed")
        XCTAssertTrue(Preparation.shouldRearm(armedDeadline: 110.0, deadline: 100.6), "a throttled content refresh gives way to a layout change at idle")
        XCTAssertFalse(Preparation.shouldRearm(armedDeadline: 100.6, deadline: 110.0), "an armed idle preparation is not pushed back")
        XCTAssertFalse(Preparation.shouldRearm(armedDeadline: 100.6, deadline: 100.6), "the same deadline keeps the armed work")
    }
}
