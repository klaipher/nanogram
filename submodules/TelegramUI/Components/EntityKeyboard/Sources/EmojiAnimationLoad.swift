// The first frame is always requested. When it is enough to draw a tile, avoid opening or
// converting the full item until the panel asks for playback. All calls are on the main thread.
final class EmojiAnimationLoad {
    private var start: (() -> Void)?
    private var required = false
    private var prepared = false

    var playbackAllowed = false {
        didSet {
            self.startIfNeeded()
        }
    }

    func prepare(_ start: @escaping () -> Void) {
        guard !self.prepared else {
            return
        }
        self.prepared = true
        self.start = start
        self.startIfNeeded()
    }

    // A failed preview, a badge or a reaction hand-off needs the renderer even for a still tile.
    func requireAnimation() {
        self.required = true
        self.startIfNeeded()
    }

    private func startIfNeeded() {
        guard self.required || self.playbackAllowed, let start = self.start else {
            return
        }
        self.start = nil
        start()
    }
}
