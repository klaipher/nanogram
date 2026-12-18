import Foundation
import AVFoundation
import SwiftSignalKit

func bundledTonePCM(url: URL, sampleRate: Double, mono: Bool) async -> Data? {
    var settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsNonInterleaved: false,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false
    ]
    if mono { settings[AVNumberOfChannelsKey] = 1 }
    let asset = AVURLAsset(url: url)
    do {
        try Task.checkCancellation()
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty, !Task.isCancelled else { return nil }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        guard reader.canAdd(output) else { return nil }
        let provider = reader.outputProvider(for: output)
        try reader.start()
        defer {
            if reader.status == .reading { reader.cancelReading() }
        }
        var data = Data()
        while let sample = try await provider.next() {
            try Task.checkCancellation()
            if case let .dataBuffer(block) = sample.content {
                for region in block.regions {
                    data.append(contentsOf: region)
                }
            }
        }
        return Task.isCancelled || data.isEmpty ? nil : data
    } catch {
        return nil
    }
}

/// Recording uses the bundled stereo source at 44.1 kHz. Call devices consume mono at 48 kHz.
public func bundledToneData(url: URL, sampleRate: Double, mono: Bool) -> Signal<Data?, NoError> {
    return Signal { subscriber in
        let task = Task.detached(priority: .userInitiated) {
            let data = await bundledTonePCM(url: url, sampleRate: sampleRate, mono: mono)
            guard !Task.isCancelled else { return }
            subscriber.putNext(data)
            subscriber.putCompletion()
        }
        return ActionDisposable { task.cancel() }
    }
}

enum PresentationCallTone: Equatable {
    case ringing
    case connecting
    case busy
    case failed
    case ended
    case groupJoined
    case groupLeft
    case groupConnecting
    case custom(name: String, loopCount: Int?)
    
    var loopCount: Int? {
        switch self {
            case .busy:
                return 3
            case .failed:
                return 1
            case .ended:
                return 1
            case .groupJoined, .groupLeft:
                return 1
            case .groupConnecting:
                return nil
            case let .custom(_, loopCount):
                return loopCount
            default:
                return nil
        }
    }

    func playbackData(_ data: Data) -> Data {
        guard self == .groupConnecting else { return data }
        // Two seconds between loops, 48 kHz mono Int16.
        return data + Data(count: 2 * 48000 * 2)
    }

    private var fileName: String {
        switch self {
        case .ringing: return "voip_ringback.mp3"
        case .connecting: return "voip_connecting.mp3"
        case .busy: return "voip_busy.mp3"
        case .failed: return "voip_fail.mp3"
        case .ended: return "voip_end.mp3"
        case .groupJoined: return "voip_group_joined.mp3"
        case .groupLeft: return "voip_group_left.mp3"
        case .groupConnecting: return "voip_group_connecting.mp3"
        case let .custom(name, _): return name
        }
    }

    var data: Signal<Data?, NoError> {
        let file = self.fileName as NSString
        let ext = file.pathExtension
        guard let url = Bundle.main.url(forResource: file.deletingPathExtension, withExtension: ext.isEmpty ? "caf" : ext) else {
            return .single(nil)
        }
        return bundledToneData(url: url, sampleRate: 48000, mono: true)
        |> map { data in data.map(self.playbackData) }
    }
}

/// Tone changes and audio device updates run on main. Replacing a request drops queued deliveries too.
final class CallToneRequest {
    private let current = MetaDisposable()

    deinit {
        self.current.dispose()
    }

    func cancel() {
        self.current.set(nil)
    }

    func replace(with source: Signal<Data?, NoError>?, completion: @escaping (Data?) -> Void) {
        self.cancel()
        guard let source else {
            completion(nil)
            return
        }
        let request = MetaDisposable()
        self.current.set(request)
        request.set((source |> deliverOnMainQueue).start(next: completion))
    }
}
