import Foundation
import UniversalMediaPlayer

/// Builds a scrub-preview source on first use. A native-file `MediaPlayerFramePreview` opens its own demuxer and
/// decoder as soon as it exists, next to the real player, so a gallery page creates it only when the user starts
/// scrubbing and drops it when the page leaves the centre.
final class LazyFramePreview {
    private let create: () -> FramePreview
    private(set) var current: FramePreview?

    init(create: @escaping () -> FramePreview) {
        self.create = create
    }

    func obtain() -> FramePreview {
        if let current = self.current {
            return current
        }
        let preview = self.create()
        self.current = preview
        return preview
    }

    func drop() {
        self.current = nil
    }
}
