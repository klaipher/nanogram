import Foundation
import UIKit
import Display

/// Whether a media bubble's video may hold a decoder. A message can be partly on screen (its text or caption) while
/// its media content is scrolled off: `mapVisibility` then reports `.visible` with an empty rectangle for the media
/// content node. Such a video is fully off-screen and must not keep decoding (r1215 device profile: 5 channel
/// videos decoding at once, 8% of a core). A video with any part on screen is untouched.
public enum MediaPlaybackVisibility {
    public static func mayPlay(_ visibility: ListViewItemNodeVisibility) -> Bool {
        switch visibility {
        case .none:
            return false
        case let .visible(_, subRect):
            return !subRect.isEmpty
        }
    }
}
