import XCTest
@testable import NewsFeedSupport

/// What opening News and its pages costs (owner decisions 2026-12-02): Added revalidates only while it is shown, at
/// most every 30 s (A1); its read mark goes out at once when it stops being read (A2); News loaded beside the selected
/// tab builds only the page it opens on and loads no posts' media until it is first opened (A3).
final class NewsFeedOpeningTests: XCTestCase {
    private let now: Double = 1_000_000.0

    // MARK: A1, Added's revalidation

    private func revalidation(isShown: Bool = true, lastAgo: Double?) -> NewsAddedRevalidation {
        return newsAddedRevalidation(isShown: isShown, lastRevalidationTime: lastAgo.map { self.now - $0 }, now: self.now)
    }

    func testTheFirstShowOfAddedRevalidates() {
        XCTAssertEqual(self.revalidation(lastAgo: nil), .now)
    }

    // For you on screen, or News not on screen: Added's two `feed.getFeed` wait until Added is shown, and nothing is owed.
    func testAddedNotShownDoesNotRevalidate() {
        XCTAssertEqual(self.revalidation(isShown: false, lastAgo: nil), .notShown)
        XCTAssertEqual(self.revalidation(isShown: false, lastAgo: 10.0), .notShown)
        XCTAssertEqual(self.revalidation(isShown: false, lastAgo: 3600.0), .notShown)
    }

    // At most one revalidation every 30 s.
    func testAddedRevalidatesAtMostEveryThirtySeconds() {
        XCTAssertEqual(NewsAddedRevalidation.interval, 30.0)
        XCTAssertEqual(self.revalidation(lastAgo: 30.0), .now)
        XCTAssertEqual(self.revalidation(lastAgo: 600.0), .now)
    }

    // A return from a post, a foreground or a switch back to Added within 30 s of the last revalidation is postponed to
    // 30 s after it, not dropped: Added gets no posts pushed to it and its top edge loads only what a revalidation found,
    // so a dropped one kept the New posts pill away for as long as Added stayed on screen.
    func testAnAskWithinThirtySecondsIsPostponedToThirtySecondsAfterTheLast() {
        XCTAssertEqual(self.revalidation(lastAgo: 0.0), .at(self.now + 30.0))
        XCTAssertEqual(self.revalidation(lastAgo: 25.0), .at(self.now + 5.0))
        XCTAssertEqual(self.revalidation(lastAgo: 29.5), .at(self.now + 0.5))
    }

    // A clock set back past the last revalidation would otherwise hold Added for as long as it was set back.
    func testAClockSetBackCountsAsElapsed() {
        XCTAssertEqual(self.revalidation(lastAgo: -5.0), .now)
    }

    // MARK: A2, Added's read mark

    // Added is read only while News is on screen, uncovered, in the foreground, with Added shown and no search over it;
    // otherwise its pending read mark is sent at once.
    func testAddedIsReadOnlyWhileItIsTheListShown() {
        XCTAssertTrue(newsAddedIsBeingRead(isActive: true, applicationIsActive: true, isSearchActive: false, selectedPage: 1))
        XCTAssertFalse(newsAddedIsBeingRead(isActive: true, applicationIsActive: true, isSearchActive: false, selectedPage: 0))
        XCTAssertFalse(newsAddedIsBeingRead(isActive: true, applicationIsActive: true, isSearchActive: true, selectedPage: 1))
        XCTAssertFalse(newsAddedIsBeingRead(isActive: false, applicationIsActive: true, isSearchActive: false, selectedPage: 1))
    }

    // The app resigning active (the app switcher, from which it is swiped away; Control Center, a system alert) ends the
    // reading: the mark goes out then, not 3 s later or at a background that a kill from the switcher may not leave time
    // for.
    func testAddedIsNotReadWhileTheAppIsInactive() {
        XCTAssertFalse(newsAddedIsBeingRead(isActive: true, applicationIsActive: false, isSearchActive: false, selectedPage: 1))
    }

    // MARK: A3, News loaded before it is shown

    // Loaded beside the selected tab, News builds the page it opens on, not the other.
    func testOnlyThePageNewsOpensOnIsBuiltBeforeItIsOpened() {
        var preload = NewsPreload()
        XCTAssertTrue(preload.buildsPage(0, selectedPage: 0))
        XCTAssertFalse(preload.buildsPage(1, selectedPage: 0))
        XCTAssertFalse(preload.loadsMedia)
    }

    // The other page is built when it is first shown, and stays built (it keeps up with its feed while hidden).
    func testAPageIsBuiltOnceShownAndStaysBuilt() {
        var preload = NewsPreload()
        XCTAssertTrue(preload.buildsPage(0, selectedPage: 0))
        let _ = preload.open()
        XCTAssertFalse(preload.buildsPage(1, selectedPage: 0))
        XCTAssertTrue(preload.buildsPage(1, selectedPage: 1))
        XCTAssertTrue(preload.buildsPage(1, selectedPage: 0))
        XCTAssertTrue(preload.buildsPage(0, selectedPage: 1))
        XCTAssertEqual(preload.builtPages, [0, 1])
    }

    // Posts' media load once News is opened; the first open is reported once, so the rows built before it load theirs
    // then.
    func testMediaLoadsOnceNewsIsOpened() {
        var preload = NewsPreload()
        XCTAssertFalse(preload.loadsMedia)
        XCTAssertTrue(preload.open())
        XCTAssertTrue(preload.loadsMedia)
        XCTAssertFalse(preload.open())
        XCTAssertTrue(preload.loadsMedia)
    }
}
