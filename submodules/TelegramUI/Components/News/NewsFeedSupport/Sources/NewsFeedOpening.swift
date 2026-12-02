import Foundation

/// Added's revalidation when it is shown (News appears, the app comes back with News on screen, the Added tab is
/// selected): the newest post is checked again and newer posts load at the top, two `feed.getFeed`
/// (`AddedFeedContext.revalidate`). Owner decision 2026-12-02: only while Added is the page shown, and at most once per
/// `interval`, so a return from every post opened no longer sends both. News's first open, which sends Added's first page
/// and its newest-post probe, counts as one. A pull, Reload Feed and the jump to the newest posts are the user's own
/// requests and never wait.
///
/// An ask within `interval` of the last revalidation is postponed to `interval` after it (`at`), not dropped: Added gets
/// no posts pushed to it, and its top edge loads only what a revalidation found (`hasNewer`), so a dropped ask kept the
/// New posts pill away, and an empty Added empty, for as long as Added stayed on screen. The pill shows at most
/// `interval` later.
public enum NewsAddedRevalidation: Equatable {
    public static let interval: Double = 30.0

    /// Revalidate now.
    case now
    /// Revalidate at this time (the clock of `now`) if Added is still the page shown then.
    case at(Double)
    /// Added is not the page shown: nothing now, and nothing owed. Its next show asks again.
    case notShown
}

/// When Added revalidates. `isShown`: News is on screen, in the foreground, with the Added page selected.
/// `lastRevalidationTime`: the last revalidation's time, nil before any this launch; wall-clock seconds, and a clock set
/// back past it counts as elapsed.
public func newsAddedRevalidation(isShown: Bool, lastRevalidationTime: Double?, now: Double) -> NewsAddedRevalidation {
    guard isShown else {
        return .notShown
    }
    if let lastRevalidationTime, now >= lastRevalidationTime, now - lastRevalidationTime < NewsAddedRevalidation.interval {
        return .at(lastRevalidationTime + NewsAddedRevalidation.interval)
    }
    return .now
}

/// Whether the user is reading Added: News is on screen, uncovered and in the foreground (`isActive`), the app active
/// (`applicationIsActive`), with the Added page selected and no search over it. Owner decision 2026-12-02: while it is,
/// Added's read mark goes out at most every 3 s (`AddedFeedContext.markRead`); once it is not, the mark still pending goes
/// out at once (`flushRead`). The app resigns active before it goes to the background: in the app switcher, from which
/// it is swiped away (the background, if it comes, comes right before the kill), and over Control Center or a system
/// alert.
public func newsAddedIsBeingRead(isActive: Bool, applicationIsActive: Bool, isSearchActive: Bool, selectedPage: Int) -> Bool {
    return isActive && applicationIsActive && !isSearchActive && selectedPage == 1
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
