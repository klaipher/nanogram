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

/// What News does before it is first opened (owner decision 2026-12-02). The tab bar loads News beside the selected tab
/// about 0.6 s after launch, so that a swipe finds its rows built (`TabBarControllerImpl.preloadNeighbour`). Until News
/// is first shown it builds only the page it opens on (0 For you, 1 Added), and its rows load no posts' media
/// (thumbnails, gallery pictures, the chat bubble's downloads), which may then show a moment after the first open. A
/// page not shown is built when it is first shown, and from then on stays built.
public struct NewsPreload {
    /// News has been shown (`NewsScreenNode.didAppear`).
    public private(set) var wasOpened = false
    /// The pages whose rows have been built.
    public private(set) var builtPages = Set<Int>()

    public init() {
    }

    /// Rows load their posts' media once News has been opened.
    public var loadsMedia: Bool {
        return self.wasOpened
    }

    /// Whether the rows of `page` are built now, `selectedPage` being the page shown (or the one News opens on).
    public mutating func buildsPage(_ page: Int, selectedPage: Int) -> Bool {
        if self.builtPages.contains(page) {
            return true
        }
        guard page == selectedPage else {
            return false
        }
        self.builtPages.insert(page)
        return true
    }

    /// News appeared. True the first time only: the rows built before it load their media then.
    public mutating func open() -> Bool {
        if self.wasOpened {
            return false
        }
        self.wasOpened = true
        return true
    }
}
