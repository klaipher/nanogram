import XCTest
@testable import NewsFeedSupport

/// What opening News and its pages costs (owner decisions 2026-12-02): Added revalidates only while it is shown, at
/// most every 30 s (A1); its read mark goes out at once when it stops being read (A2); News loaded beside the selected
/// tab builds only the page it opens on and loads no posts' media until it is first opened (A3).
final class NewsFeedOpeningTests: XCTestCase {
    // MARK: A2, Added's read mark

    // Added is read only while News is on screen, uncovered, in the foreground, with Added shown and no search over it;
    // otherwise its pending read mark is sent at once.
    func testAddedIsReadOnlyWhileItIsTheListShown() {
        XCTAssertTrue(newsAddedIsBeingRead(isActive: true, isSearchActive: false, selectedPage: 1))
        XCTAssertFalse(newsAddedIsBeingRead(isActive: true, isSearchActive: false, selectedPage: 0))
        XCTAssertFalse(newsAddedIsBeingRead(isActive: true, isSearchActive: true, selectedPage: 1))
        XCTAssertFalse(newsAddedIsBeingRead(isActive: false, isSearchActive: false, selectedPage: 1))
    }
}
