import AVFoundation
import Foundation
import SwiftSignalKit
import struct Synchronization.Mutex

/// AudioWaveformComponent reads one native UInt16 magnitude per peak.
struct EditorWaveform {
    private var data = Data()
    private var peak: UInt16 = 0

    var samples: MediaAudioTrackSamples {
        return MediaAudioTrackSamples(samples: self.data, peak: Int32(clamping: self.peak))
    }

    mutating func append(_ pcm: [Int16]) {
        guard !pcm.isEmpty else { return }
        let value = pcm.reduce(UInt16.zero) { max($0, $1.magnitude) }
        self.peak = max(self.peak, value)
        self.data.append(UInt8(truncatingIfNeeded: value))
        self.data.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    @concurrent static func read(asset: sending AVAsset) async throws -> EditorWaveform? {
        try Task.checkCancellation()
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        try Task.checkCancellation()
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        let provider = reader.outputProvider(for: output)
        try reader.start()
        let active = Mutex(reader)
        defer {
            active.withLock {
                if $0.status == .reading { $0.cancelReading() }
            }
        }

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            var waveform = EditorWaveform()
            var pcm: [Int16] = []
            while let sample = try await provider.next() {
                try Task.checkCancellation()
                guard case let .dataBuffer(block) = sample.content, !block.isEmpty else { continue }
                guard block.count.isMultiple(of: MemoryLayout<Int16>.size) else { return nil }
                let count = block.count / MemoryLayout<Int16>.size
                if pcm.count != count {
                    pcm = Array(repeating: 0, count: count)
                }
                let copied = pcm.withUnsafeMutableBytes { block.copyBytes(to: $0) }
                guard copied == block.count else { return nil }
                waveform.append(pcm)
            }
            try Task.checkCancellation()
            return waveform.data.isEmpty ? nil : waveform
        } onCancel: {
            active.withLock { $0.cancelReading() }
        }
    }

    /// The editor starts and replaces requests on the main queue, where the result is delivered.
    final class Request {
        private var task: Task<Void, Never>?

        deinit {
            self.cancel()
        }

        func cancel() {
            self.task?.cancel()
            self.task = nil
        }

        // Transfer a snapshot once. AVMutableComposition must not be shared with the decoder.
        func start(asset: AVAsset, completion: @escaping (MediaAudioTrackSamples) -> Void) {
            let source = Atomic<AVAsset?>(value: asset.copy() as? AVAsset)
            self.start(source: { source }, completion: completion)
        }

        func start(item: AVPlayerItem, completion: @escaping (MediaAudioTrackSamples) -> Void) {
            self.start(source: { @MainActor [weak item] in
                Atomic<AVAsset?>(value: item?.asset.copy() as? AVAsset)
            }, completion: completion)
        }

        private func start(source: @escaping @MainActor @Sendable () -> Atomic<AVAsset?>, completion: @escaping (MediaAudioTrackSamples) -> Void) {
            self.cancel()
            // Only the main actor consumes the callback, after checking cancellation again.
            let callback = Atomic<((MediaAudioTrackSamples) -> Void)?>(value: completion)
            self.task = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled, let snapshot = await source().swap(nil),
                      let waveform = try? await EditorWaveform.read(asset: snapshot), !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    callback.swap(nil)?(waveform.samples)
                }
            }
        }
    }
}
