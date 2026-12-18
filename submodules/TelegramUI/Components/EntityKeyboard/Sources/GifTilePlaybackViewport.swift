import Foundation

struct GifTilePlaybackViewport {
    private let visibleBounds: CGRect

    init(scrollBounds: CGRect, contentClip: CGRect, panelClip: CGRect, attached: Bool) {
        self.visibleBounds = attached ? scrollBounds.intersection(contentClip).intersection(panelClip) : .null
    }

    func shows(_ frame: CGRect) -> Bool {
        let overlap = self.visibleBounds.intersection(frame)
        return !overlap.isEmpty
    }
}
