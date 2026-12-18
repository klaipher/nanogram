import AVFoundation
import Foundation
import Synchronization

func editorAdditionalPlayerIndex(_ trackId: Int32, count: Int) -> Int? {
    guard trackId > 0, Int(trackId) <= count else { return nil }
    return Int(trackId) - 1
}

/// Keep explicit mute independent of the fade-in and of pending track metadata.
final class EditorPlaybackMix: Sendable {
    private struct State {
        var muted: Bool
        var volume: CGFloat?
        var trackID: CMPersistentTrackID?
        var pending: Task<Void, Never>?

        var shouldMute: Bool {
            self.muted || self.volume == 0 || (self.trackID == nil && self.volume != nil && self.pending != nil)
        }
    }

    private let player: AVPlayer
    private let state: Mutex<State>

    var isMuted: Bool {
        get { self.state.withLock { $0.muted } }
        set {
            let muted = self.state.withLock { state in
                state.muted = newValue
                return state.shouldMute
            }
            self.player.isMuted = muted
        }
    }

    var volume: CGFloat? {
        get { self.state.withLock { $0.volume } }
        set {
            let muted = self.state.withLock { state in
                state.volume = newValue
                if state.pending == nil, newValue != nil || state.trackID != nil {
                    let trackID = state.trackID
                    state.pending = Task { @MainActor [weak self, weak player = self.player] in
                        let item = player?.currentItem
                        var resolved = trackID
                        if resolved == nil, let item {
                            resolved = try? await item.asset.loadTracks(withMediaType: .audio).first?.trackID
                        }
                        guard !Task.isCancelled else { return }
                        self?.apply(to: item, trackID: resolved)
                    }
                }
                return state.shouldMute
            }
            self.player.isMuted = muted
        }
    }

    init(player: AVPlayer, volume: CGFloat?) {
        self.player = player
        self.state = Mutex(State(muted: player.isMuted))
        self.volume = volume
    }

    deinit {
        let pending = self.state.withLock { $0.pending }
        pending?.cancel()
    }

    @MainActor
    private func apply(to item: AVPlayerItem?, trackID: CMPersistentTrackID?) {
        let sameItem = item === self.player.currentItem
        let volume = self.state.withLock { state in
            state.pending = nil
            state.trackID = sameItem ? trackID : nil
            return state.volume
        }
        guard sameItem, let item else { return }
        if let trackID, let volume, volume.isFinite {
            let parameters = AVMutableAudioMixInputParameters()
            parameters.trackID = trackID
            parameters.setVolume(Float(volume), at: .zero)
            let mix = AVMutableAudioMix()
            mix.inputParameters = [parameters]
            item.audioMix = mix
        } else {
            item.audioMix = nil
        }
        self.player.isMuted = self.state.withLock { $0.shouldMute }
    }
}
