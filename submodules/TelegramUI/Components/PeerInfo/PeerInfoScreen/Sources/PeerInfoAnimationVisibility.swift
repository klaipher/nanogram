import Foundation
import UIKit

/// Which animated emoji of a profile or Settings screen may decode frames. A row of the list that is scrolled
/// off the screen, a screen another controller covers and an app in the background have nothing to show; what
/// is on screen is never touched.
enum PeerInfoAnimationVisibility {
    /// `rowFrame` and `visibleBounds` are in the same (scroll view) coordinate space.
    static func rowMayAnimate(rowFrame: CGRect, visibleBounds: CGRect, isScreenActive: Bool) -> Bool {
        guard isScreenActive else {
            return false
        }
        return rowFrame.intersects(visibleBounds)
    }
}
