import AVFoundation
import Foundation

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

    @concurrent static func read(asset: AVAsset) async throws -> EditorWaveform? {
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
        defer {
            if !Task.isCancelled && reader.status == .reading { reader.cancelReading() }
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
            reader.cancelReading()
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

        func start(asset: AVAsset, completion: @escaping @MainActor (MediaAudioTrackSamples) -> Void) {
            self.cancel()
            self.task = Task(priority: .userInitiated) { @MainActor in
                guard let waveform = try? await EditorWaveform.read(asset: asset), !Task.isCancelled else { return }
                completion(waveform.samples)
            }
        }
    }
}
