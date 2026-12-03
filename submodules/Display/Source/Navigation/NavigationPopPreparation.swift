import Foundation

/// What the navigation container has already done for the swipe back that may begin: the screen beneath the top one,
/// laid out for a layout, and its display started, while the top screen is idle. `interactivePopBegan` then only
/// inserts a prepared node (a node that left the hierarchy has its contents cleared, so without this the swipe's start
/// lays it out and draws it, and waits for the drawing, on the main thread).
///
/// Generic over the layout so the rules are testable without a container; the container uses `ContainerViewLayout`.
struct NavigationPopPreparation<Layout: Equatable> {
    /// How long the top screen stays idle (no transition, no swipe) before the screen beneath is prepared: past a
    /// push's landing and the first things a new screen does.
    static var idleDelay: TimeInterval { return 0.6 }
    /// A prepared screen whose content changed is drawn again at most once per this long, counted from its last
    /// preparation (owner decision 2026-12-02). The chat list under an open chat changes with every message in any chat,
    /// and each change drew the whole covered list again off screen. A pop that starts in between draws the changed rows
    /// at its start: a swipe always does (`interactivePopBegan`), the back button when `popNeedsSynchronousDisplay`.
    static var contentRefreshInterval: TimeInterval { return 10.0 }

    private(set) var prepared: (controller: ObjectIdentifier, layout: Layout)?
    /// When `prepared` was drawn (media time, seconds).
    private var preparedAt: TimeInterval?
    /// Rows changed in the prepared screen after it was drawn (it is out of every hierarchy, so they were laid out but
    /// not drawn): the preparation no longer holds and runs again, or the pop's start draws them on the main thread.
    private(set) var contentChanged: Bool = false

    /// Posted by a list (`CoreVirtualListView`, `ListView`) whose content changed while it is out of every window; the
    /// object is the list's view. Plain string so a UIKit-only library can post it.
    static var contentDidChangeNotification: Notification.Name { return Notification.Name("NanogramCoveredContentDidChange") }

    /// Whether a preparation is worth scheduling now.
    static func canPrepare(isInFocus: Bool, hasTransition: Bool, hasInteractivePop: Bool, hasPendingChild: Bool, controllerCount: Int) -> Bool {
        return isInFocus && !hasTransition && !hasInteractivePop && !hasPendingChild && controllerCount > 1
    }

    /// The prepared screen is this one, laid out for this layout: nothing is left to do for it.
    func isPrepared(controller: ObjectIdentifier, layout: Layout) -> Bool {
        guard let prepared = self.prepared else {
            return false
        }
        return prepared.controller == controller && prepared.layout == layout && !self.contentChanged
    }

    /// The prepared screen's content changed: it must be drawn again. Ignored when no screen is prepared.
    mutating func noteContentChange(controller: ObjectIdentifier) {
        if let prepared = self.prepared, prepared.controller == controller {
            self.contentChanged = true
        }
    }

    /// A pop that shows `controller` (the back button: a swipe's start draws the screen beneath in any case) draws it as it
    /// inserts it, on the main thread: only when it is the prepared screen and rows changed since it was drawn. Inserted
    /// as it is, those rows would show as they were drawn, or empty, until their display lands (review W3); without a
    /// change the preparation's drawing holds, and a screen never prepared pops as upstream's does.
    func popNeedsSynchronousDisplay(controller: ObjectIdentifier) -> Bool {
        guard let prepared = self.prepared else {
            return false
        }
        return prepared.controller == controller && self.contentChanged
    }

    /// How long the container waits before preparing `controller` for `layout`: the idle delay, except for a content
    /// change of the screen already prepared for that layout, which waits until `contentRefreshInterval` after that
    /// preparation (and never less than the idle delay).
    func preparationDelay(controller: ObjectIdentifier, layout: Layout, now: TimeInterval) -> TimeInterval {
        guard let prepared = self.prepared, let preparedAt = self.preparedAt, self.contentChanged, prepared.controller == controller, prepared.layout == layout else {
            return Self.idleDelay
        }
        return max(Self.idleDelay, preparedAt + Self.contentRefreshInterval - now)
    }

    /// Whether a preparation due at `deadline` replaces the one armed for `armedDeadline`: only a sooner one does, so a
    /// content refresh waiting out its interval gives way to a layout change, never the reverse.
    static func shouldRearm(armedDeadline: TimeInterval?, deadline: TimeInterval) -> Bool {
        guard let armedDeadline else {
            return true
        }
        return deadline < armedDeadline - 0.001
    }

    mutating func markPrepared(controller: ObjectIdentifier, layout: Layout, at time: TimeInterval) {
        self.prepared = (controller, layout)
        self.preparedAt = time
        self.contentChanged = false
    }

    /// The swipe takes the prepared screen (or something invalidated it). Returns the screen that was prepared.
    @discardableResult
    mutating func reset() -> ObjectIdentifier? {
        let controller = self.prepared?.controller
        self.prepared = nil
        self.preparedAt = nil
        self.contentChanged = false
        return controller
    }
}
