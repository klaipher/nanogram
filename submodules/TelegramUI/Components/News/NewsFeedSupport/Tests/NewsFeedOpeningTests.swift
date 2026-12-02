import XCTest
@testable import NewsFeedSupport

/// What opening News and its pages costs (owner decisions 2026-12-02): Added revalidates only while it is shown, at
/// most every 30 s (A1); its read mark goes out at once when it stops being read (A2); News loaded beside the selected
/// tab builds only the page it opens on and loads no posts' media until it is first opened (A3).
final class NewsFeedOpeningTests: XCTestCase {
    private let now: Double = 1_000_000.0

    // MARK: A1, Added's revalidation

    private func revalidates(isShown: Bool = true, lastAgo: Double?) -> Bool {
        return newsAddedRevalidates(isShown: isShown, lastRevalidationTime: lastAgo.map { self.now - $0 }, now: self.now)
    }

    func testTheFirstShowOfAddedRevalidates() {
        XCTAssertTrue(self.revalidates(lastAgo: nil))
    }

    // For you on screen, or News not on screen: Added's two `feed.getFeed` wait until Added is shown.
    func testAddedNotShownDoesNotRevalidate() {
        XCTAssertFalse(self.revalidates(isShown: false, lastAgo: nil))
        XCTAssertFalse(self.revalidates(isShown: false, lastAgo: 3600.0))
    }

    // A return from a post, a foreground or a switch back to Added within 30 s of the last revalidation sends nothing.
    func testAddedRevalidatesAtMostEveryThirtySeconds() {
        XCTAssertEqual(NewsAddedRevalidation.interval, 30.0)
        XCTAssertFalse(self.revalidates(lastAgo: 0.0))
        XCTAssertFalse(self.revalidates(lastAgo: 29.9))
        XCTAssertTrue(self.revalidates(lastAgo: 30.0))
        XCTAssertTrue(self.revalidates(lastAgo: 600.0))
    }

    // A clock set back past the last revalidation would otherwise hold Added for as long as it was set back.
    func testAClockSetBackCountsAsElapsed() {
        XCTAssertTrue(self.revalidates(lastAgo: -5.0))
    }

    // MARK: A2, Added's read mark

    // Added is read only while News is on screen, uncovered, in the foreground, with Added shown and no search over it;
    // otherwise its pending read mark is sent at once.
    func testAddedIsReadOnlyWhileItIsTheListShown() {
        XCTAssertTrue(newsAddedIsBeingRead(isActive: true, isSearchActive: false, selectedPage: 1))
        XCTAssertFalse(newsAddedIsBeingRead(isActive: true, isSearchActive: false, selectedPage: 0))
        XCTAssertFalse(newsAddedIsBeingRead(isActive: true, isSearchActive: true, selectedPage: 1))
        XCTAssertFalse(newsAddedIsBeingRead(isActive: false, isSearchActive: false, selectedPage: 1))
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
