import Foundation

/// Whether the user is reading Added: News is on screen, uncovered and in the foreground (`isActive`), with the Added
/// page selected and no search over it. Owner decision 2026-12-02: while it is, Added's read mark goes out at most every
/// 3 s (`AddedFeedContext.markRead`); once it is not, the mark still pending goes out at once (`flushRead`).
public func newsAddedIsBeingRead(isActive: Bool, isSearchActive: Bool, selectedPage: Int) -> Bool {
    return isActive && !isSearchActive && selectedPage == 1
}
