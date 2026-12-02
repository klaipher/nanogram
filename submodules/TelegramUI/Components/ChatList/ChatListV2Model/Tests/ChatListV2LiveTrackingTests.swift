import XCTest
import ChatListV2Model

/// The header's pinned tint follows the rows every frame while they move: during a drag, a flight or a deceleration,
/// and for an animated pass's duration (`ChatListV2ScreenComponent`'s tint link).
final class ChatListV2LiveTrackingTests: XCTestCase {
    func test_runsUntilThePassesEnd() {
        var tracking = ChatListV2LiveTracking()
        tracking.extend(until: 10.5)
        XCTAssertTrue(tracking.continues(at: 10.4, isMoving: false))
        XCTAssertFalse(tracking.continues(at: 10.6, isMoving: false))
    }

    func test_runsWhileTheListMoves_pastTheDeadline() {
        var tracking = ChatListV2LiveTracking()
        tracking.extend(until: 10.5)
        XCTAssertTrue(tracking.continues(at: 12.0, isMoving: true))
    }

    /// A shorter pass reported during a longer one does not cut the longer one short.
    func test_aShorterExtension_keepsTheLaterDeadline() {
        var tracking = ChatListV2LiveTracking()
        tracking.extend(until: 11.0)
        tracking.extend(until: 10.5)
        XCTAssertTrue(tracking.continues(at: 10.8, isMoving: false))
    }

    func test_nothingToTrack_stops() {
        let tracking = ChatListV2LiveTracking()
        XCTAssertFalse(tracking.continues(at: 1.0, isMoving: false))
    }
}

/// A list's offset report decides who sets the header's pinned tint this frame: one writer per frame.
final class ChatListV2PinnedTintActionTests: XCTestCase {
    /// An animated pass's report: the rows reach their place only as its animation runs, so the per-frame link follows it.
    func test_anAnimatedPass_isTrackedForItsDuration() {
        XCTAssertEqual(chatListV2PinnedTintAction(passDuration: 0.4, isTracking: false, linkRunning: false), .trackPass(duration: 0.4))
        XCTAssertEqual(chatListV2PinnedTintAction(passDuration: 0.4, isTracking: false, linkRunning: true), .trackPass(duration: 0.4))
    }

    /// A drag's frame is the truth: it sets the tint, and a running link stops (it would read the frame before).
    func test_aDragFrame_setsItAndStopsTheLink() {
        XCTAssertEqual(chatListV2PinnedTintAction(passDuration: nil, isTracking: true, linkRunning: true), .stopLinkAndSetNow)
        XCTAssertEqual(chatListV2PinnedTintAction(passDuration: nil, isTracking: true, linkRunning: false), .setNow)
    }

    /// An immediate report while a pass's animation runs (a data pass): the link's next frame sets it, from where the rows
    /// are drawn; setting it now from CoreList's frames (no row slides) would flicker.
    func test_anImmediateReport_duringATrackedPass_isLeftToTheLink() {
        XCTAssertEqual(chatListV2PinnedTintAction(passDuration: nil, isTracking: false, linkRunning: true), .leaveToLink)
    }

    func test_anImmediateReport_atRest_setsIt() {
        XCTAssertEqual(chatListV2PinnedTintAction(passDuration: nil, isTracking: false, linkRunning: false), .setNow)
    }
}

/// A report that moved no row (a layout not passed on) is no pass for the tint to follow, outside an inline forum's slide.
final class ChatListV2PinnedTintPassDurationTests: XCTestCase {
    func test_anAnimatedPass_keepsItsDuration() {
        XCTAssertEqual(chatListV2PinnedTintPassDuration(transitionDuration: 0.4, rowsMoved: true, inlineForumShown: false), 0.4)
    }

    func test_anImmediateReport_hasNone() {
        XCTAssertNil(chatListV2PinnedTintPassDuration(transitionDuration: nil, rowsMoved: true, inlineForumShown: false))
        XCTAssertNil(chatListV2PinnedTintPassDuration(transitionDuration: nil, rowsMoved: false, inlineForumShown: true))
    }

    func test_aReportWithoutAPass_isNotTracked() {
        XCTAssertNil(chatListV2PinnedTintPassDuration(transitionDuration: 0.2, rowsMoved: false, inlineForumShown: false))
        // So no link follows it for 0.2 s: the tint is set once, with the report's animation.
        XCTAssertEqual(chatListV2PinnedTintAction(passDuration: chatListV2PinnedTintPassDuration(transitionDuration: 0.2, rowsMoved: false, inlineForumShown: false), reportAnimated: true, isTracking: false, linkRunning: false), .setAnimated)
    }

    /// A folder switch (a tab's tap, a swipe's release or cancel) lays the new current page out unchanged: its report moved
    /// no row but carries the switch's spring, which the pages and the tabs take. The tint goes with them; set at once it
    /// jumped to the new folder's colour in the first frame (2026-12-02 review of e16615bb9).
    func test_anAnimatedReportWithoutAPass_setsItWithTheReportsAnimation() {
        let passDuration = chatListV2PinnedTintPassDuration(transitionDuration: 0.35, rowsMoved: false, inlineForumShown: false)
        XCTAssertEqual(chatListV2PinnedTintAction(passDuration: passDuration, reportAnimated: true, isTracking: false, linkRunning: false), .setAnimated)
    }

    /// A link already following a pass stays the one writer; a finger's frame is still the truth.
    func test_anAnimatedReportWithoutAPass_leavesARunningLinkAndAFingerAlone() {
        XCTAssertEqual(chatListV2PinnedTintAction(passDuration: nil, reportAnimated: true, isTracking: false, linkRunning: true), .leaveToLink)
        XCTAssertEqual(chatListV2PinnedTintAction(passDuration: nil, reportAnimated: true, isTracking: true, linkRunning: false), .setNow)
        XCTAssertEqual(chatListV2PinnedTintAction(passDuration: nil, reportAnimated: true, isTracking: true, linkRunning: true), .stopLinkAndSetNow)
    }

    func test_anImmediateReportWithoutAPass_setsItNow() {
        XCTAssertEqual(chatListV2PinnedTintAction(passDuration: nil, reportAnimated: false, isTracking: false, linkRunning: false), .setNow)
    }

    func test_aReportWithoutAPass_isTrackedWhileAnInlineForumSlides() {
        XCTAssertEqual(chatListV2PinnedTintPassDuration(transitionDuration: 0.5, rowsMoved: false, inlineForumShown: true), 0.5)
    }
}
