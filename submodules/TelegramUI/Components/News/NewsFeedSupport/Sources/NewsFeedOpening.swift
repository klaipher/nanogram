import Foundation

/// Added's revalidation when it is shown (News appears, the app comes back with News on screen, the Added tab is
/// selected): the newest post is checked again and newer posts load at the top, two `feed.getFeed`
/// (`AddedFeedContext.revalidate`). Owner decision 2026-12-02: only while Added is the page shown, and at most once per
/// `interval`, so a return from every post opened no longer sends both. News's first open, which sends Added's first page
/// and its newest-post probe, counts as one. The New posts pill may show up to that much later. A pull, Reload Feed and
/// the jump to the newest posts are the user's own requests and never wait.
public enum NewsAddedRevalidation {
    public static let interval: Double = 30.0
}

/// Whether Added revalidates now. `isShown`: News is on screen with the Added page selected. `lastRevalidationTime`:
/// the last revalidation's time, nil before any this launch; wall-clock seconds, and a clock set back past it counts as
/// elapsed.
public func newsAddedRevalidates(isShown: Bool, lastRevalidationTime: Double?, now: Double) -> Bool {
    guard isShown else {
        return false
    }
    if let lastRevalidationTime, now >= lastRevalidationTime, now - lastRevalidationTime < NewsAddedRevalidation.interval {
        return false
    }
    return true
}

/// Whether the user is reading Added: News is on screen, uncovered and in the foreground (`isActive`), with the Added
/// page selected and no search over it. Owner decision 2026-12-02: while it is, Added's read mark goes out at most every
/// 3 s (`AddedFeedContext.markRead`); once it is not, the mark still pending goes out at once (`flushRead`).
public func newsAddedIsBeingRead(isActive: Bool, isSearchActive: Bool, selectedPage: Int) -> Bool {
    return isActive && !isSearchActive && selectedPage == 1
}
