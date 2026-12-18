import HLSPlayback

// ChunkMediaPlayerV2 can keep its public .playing status while the muted source is suspended.
// Source updates are dispatched asynchronously. Either stream can report the stop first, and
// a status differing only in generationTimestamp can be suppressed altogether.
final class HLSNativePlaybackMetrics {
    let stats = HLSPlaybackStats()
    private var sourcePlaying = false
    private var clockEnabled = false
    private var isBuffering = false

    func noteStatus(level: Int?, isBuffering: Bool, playRequested: Bool, clockEnabled: Bool, now: Double) {
        self.clockEnabled = playRequested && clockEnabled
        self.isBuffering = isBuffering
        self.update(level: level, statusChanged: true, now: now)
    }

    func noteSource(level: Int?, isPlaying: Bool, now: Double) {
        let bufferingChanged = self.isBuffering && self.sourcePlaying != isPlaying
        self.sourcePlaying = isPlaying
        self.update(level: level, statusChanged: bufferingChanged, now: now)
    }

    private func update(level: Int?, statusChanged: Bool, now: Double) {
        let active = self.sourcePlaying && self.clockEnabled
        // Replaying an old .playing status on a position update would clear a pending seek.
        if statusChanged {
            self.stats.noteStatus(isBuffering: self.isBuffering, isPlayRequested: active, now: now)
        }
        self.stats.notePlayhead(level: level, isPlaying: active && !self.isBuffering, now: now)
    }
}
