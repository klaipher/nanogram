import Foundation
import UIKit
import Display

/// Whether a round video may hold a decoder. A message can be partly on screen (its text) while its video content
/// is scrolled off: the list then reports `.visible` with an empty rectangle for the content node, and that video is
/// fully off-screen. Same rule as `MediaPlaybackVisibility.mayPlay` (this module does not depend on that one).
public enum InstantVideoPlaybackVisibility {
    public static func mayPlay(_ visibility: ListViewItemNodeVisibility) -> Bool {
        switch visibility {
        case .none:
            return false
        case let .visible(_, subRect):
            return !subRect.isEmpty
        }
    }
}
