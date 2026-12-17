import Foundation
import Display
import AlertComponent

/// Removes the invisible host a store build puts on the navigation stack in place of a Premium pitch screen, exactly
/// once, however the neutral note is left: its OK button, a tap outside, the Escape key or VoiceOver's escape gesture.
/// A path that skipped this would leave the invisible host on the stack and the app looking frozen.
public final class StorePremiumNoteClose {
    private let removeHost: () -> Void
    public private(set) var isClosed = false

    public init(removeHost: @escaping () -> Void) {
        self.removeHost = removeHost
    }

    public func close() {
        if self.isClosed {
            return
        }
        self.isClosed = true
        self.removeHost()
    }

    /// The alert's `dismissed` handler with the close added, keeping `previous`.
    public func dismissedHandler(keeping previous: ((Bool) -> Void)?) -> (Bool) -> Void {
        // Strong: the alert keeps this alive until it has gone; the host is held weakly by `removeHost`.
        return { byOutsideTap in
            previous?(byOutsideTap)
            self.close()
        }
    }

    /// Makes every way the alert goes away close the host: `AlertScreen.dismissed` runs for the OK action's
    /// automatic dismissal and for the dismissals without an action alike.
    public func attach(to alert: ViewController) {
        guard let alert = alert as? AlertScreen else {
            return
        }
        alert.dismissed = self.dismissedHandler(keeping: alert.dismissed)
    }
}
