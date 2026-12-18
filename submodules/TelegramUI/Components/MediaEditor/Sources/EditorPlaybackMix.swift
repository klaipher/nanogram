import AVFoundation
import Foundation

func editorAdditionalPlayerIndex(_ trackId: Int32, count: Int) -> Int? {
    guard trackId > 0, Int(trackId) <= count else { return nil }
    return Int(trackId) - 1
}

/// The editor owns one mix per player on its main queue. The player owns the fade-in.
final class EditorPlaybackMix {
    private weak var player: AVPlayer?
    private var trackID: CMPersistentTrackID?
    private var loading: Task<Void, Never>?
    private var updating: Task<Void, Never>?

    var isMuted: Bool {
        didSet { self.updateMute() }
    }

    var volume: CGFloat? {
        didSet { self.update() }
    }

    init(player: AVPlayer, volume: CGFloat?) {
        self.player = player
        self.isMuted = player.isMuted
        self.volume = volume
        self.update()
    }

    deinit {
        self.loading?.cancel()
        self.updating?.cancel()
    }

    private func updateMute() {
        self.player?.isMuted = self.isMuted || self.volume == 0 || (self.loading != nil && self.volume != nil)
    }

    private func update() {
        if self.trackID == nil {
            if self.loading == nil, self.volume != nil {
                self.loading = Task { @MainActor [weak self] in
                    guard let item = self?.player?.currentItem else { return }
                    let track = try? await item.asset.loadTracks(withMediaType: .audio).first
                    guard !Task.isCancelled, let self, self.player?.currentItem === item else { return }
                    self.loading = nil
                    self.trackID = track?.trackID
                    self.apply(to: item)
                }
            }
            self.updateMute()
        } else {
            self.updating?.cancel()
            if self.volume == 0 { self.updateMute() }
            self.updating = Task { @MainActor [weak self] in
                guard !Task.isCancelled, let self, let item = self.player?.currentItem else { return }
                self.apply(to: item)
            }
        }
    }

    @MainActor
    private func apply(to item: AVPlayerItem) {
        defer { self.updateMute() }
        guard let trackID, let volume, volume.isFinite else {
            item.audioMix = nil
            return
        }
        let parameters = AVMutableAudioMixInputParameters()
        parameters.trackID = trackID
        parameters.setVolume(Float(volume), at: .zero)
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
    }
}
