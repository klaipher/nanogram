import Foundation

/// When something that follows the rows frame by frame (the header's pinned tint) keeps running: while the list moves,
/// and until the end of the latest animated pass reported.
public struct ChatListV2LiveTracking: Equatable {
    public private(set) var deadline: Double = -Double.infinity

    public init() {
    }

    /// An animated pass that ends at `time` (a shorter one reported meanwhile keeps the later end).
    public mutating func extend(until time: Double) {
        self.deadline = max(self.deadline, time)
    }

    public func continues(at time: Double, isMoving: Bool) -> Bool {
        return isMoving || time <= self.deadline
    }
}

/// What a list's offset report does with the header's pinned tint, so that one writer sets it per frame.
public enum ChatListV2PinnedTintAction: Equatable {
    /// Set it from where CoreList presents the rows (a drag's frame, a rest).
    case setNow
    /// An animated pass: the per-frame link follows the rows for its duration, from where they are drawn.
    case trackPass(duration: Double)
    /// A drag took over from a tracked pass: stop the link, which would read the frame before, and set it now.
    case stopLinkAndSetNow
    /// An immediate report while a pass is tracked (a data pass): the link's next frame sets it; CoreList's frames lack the
    /// rows' own slides and would flicker it.
    case leaveToLink
    /// An animated report that moved no row (a folder switch lays the new current page out unchanged): set it now with the
    /// report's own animation, which the pages and the tabs take too. No link: the rows are where they will stay.
    case setAnimated
}

/// `passDuration`: the animation of a pass that moves rows, nil for an immediate report or one that moved none
/// (`chatListV2PinnedTintPassDuration`). `reportAnimated`: the report's transition is animated. Flights are not reports
/// (the flight owns the header and sets the tint from its own sampling ticks).
public func chatListV2PinnedTintAction(passDuration: Double?, reportAnimated: Bool = false, isTracking: Bool, linkRunning: Bool) -> ChatListV2PinnedTintAction {
    if let passDuration {
        return .trackPass(duration: passDuration)
    }
    if isTracking {
        return linkRunning ? .stopLinkAndSetNow : .setNow
    }
    if linkRunning {
        return .leaveToLink
    }
    return reportAnimated ? .setAnimated : .setNow
}

/// The animated duration an offset report gives the pinned tint (`chatListV2PinnedTintAction`'s `passDuration`). A report
/// of a layout that was not passed on (`ChatListV2ListView.reportLayout`: the list's size, insets and rows unchanged) moved
/// no row, so it is no pass to follow, whatever its transition: every screen update the chat list's data makes (a folder
/// count, typing, stories) reports the current page that way with the update's 0.2-0.45 s transition, and each one ran
/// the tint's link at the display's full rate for that long while nothing moved. Such a report still sets the tint with
/// its transition (`.setAnimated`): a folder switch's is the pages' spring. While an inline forum is open or leaving, the
/// root page's report keeps its transition: it carries the header through the forum's slide.
public func chatListV2PinnedTintPassDuration(transitionDuration: Double?, rowsMoved: Bool, inlineForumShown: Bool) -> Double? {
    guard let transitionDuration else {
        return nil
    }
    if !rowsMoved && !inlineForumShown {
        return nil
    }
    return transitionDuration
}
