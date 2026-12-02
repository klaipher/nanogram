import Foundation

/// What a screen last reported as shown to a tracker that keeps state per screen (the open polls refreshed while on
/// screen, `AccountViewTracker.updateVisiblePolls`). A report is due only when the set changes, and a screen that is not
/// shown (covered by another, out of the window, the app in the background) shows nothing. Pure.
public struct ShownItemsReport<Key: Hashable> {
    public private(set) var reported = Set<Key>()

    public init() {
    }

    /// The set to report now, or nil when the tracker already has it.
    public mutating func update(visible: Set<Key>, isShown: Bool) -> Set<Key>? {
        let shown = isShown ? visible : Set()
        if shown == self.reported {
            return nil
        }
        self.reported = shown
        return shown
    }
}
