import Foundation
import UIKit

/// Which animated emoji of a profile or Settings list row may decode frames. A row scrolled off the screen has
/// nothing to show; what is on screen is never touched.
enum PeerInfoAnimationVisibility {
    /// `rowFrame` and `visibleBounds` are in the same (scroll view) coordinate space.
    static func rowMayAnimate(rowFrame: CGRect, visibleBounds: CGRect) -> Bool {
        // An empty frame is a row that is not laid out; CGRect.zero would intersect bounds that include the origin.
        return !rowFrame.isEmpty && rowFrame.intersects(visibleBounds)
    }
}
