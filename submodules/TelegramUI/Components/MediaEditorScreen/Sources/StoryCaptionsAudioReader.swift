import Foundation
import AVFoundation
import SwiftSignalKit

/// The first audio track of `asset` as 16 kHz mono Float32 samples (what tinyasr takes), at most `maxDuration` seconds
/// from `start` (asset seconds). Sample 0 is at `start`. Nil when the asset has no audio track or reading fails.
func storyCaptionsReadAudio(asset: AVAsset, duration: Double, start: Double, maxDuration: Double) -> Signal<[Float]?, NoError> {
    return Signal { subscriber in
        let task = Task.detached(priority: .userInitiated) {
            let samples = try? await storyCaptionsSamples(asset: asset, duration: duration, start: start, maxDuration: maxDuration)
            guard !Task.isCancelled else { return }
            subscriber.putNext(samples)
            subscriber.putCompletion()
        }
        return ActionDisposable { task.cancel() }
    }
}

private func storyCaptionsSamples(asset: AVAsset, duration: Double, start: Double, maxDuration: Double) async throws -> [Float]? {
    try Task.checkCancellation()
    guard let maxCount = Int(exactly: (maxDuration * 16000.0).rounded(.down)), maxCount > 0,
          let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
    try Task.checkCancellation()
    let reader = try AVAssetReader(asset: asset)
    let start = max(0.0, start)
    if start > 0.0 || (duration.isFinite && duration > maxDuration) {
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 1000), duration: CMTime(seconds: maxDuration, preferredTimescale: 1000))
    }
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 16000.0,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: true
    ])
    guard reader.canAdd(output) else { return nil }
    let provider = reader.outputProvider(for: output)
    try reader.start()
    // The task owns the reader. Disposal only requests cancellation, so a stop
    // never races an in-flight buffer read, including an early exit at maxCount.
    defer {
        if reader.status == .reading { reader.cancelReading() }
    }

    var samples: [Float] = []
    let expectedDuration = duration.isFinite ? min(maxDuration, max(0, duration - start)) : maxDuration
    samples.reserveCapacity(Int(expectedDuration * 16000.0))
    var isFirstBuffer = true
    var chunk: [Float] = []
    while !Task.isCancelled, let sampleBuffer = try await provider.next() {
        try Task.checkCancellation()
        if isFirstBuffer {
            isFirstBuffer = false
            // An audio track that starts after `start` (later than the video): silence up to its first sample, so
            // sample i stays at `start + i / 16000` and the words' times are not shifted early.
            let firstTime = sampleBuffer.presentationTimeStamp.seconds
            if firstTime.isFinite && firstTime > start {
                let padding = min(maxCount, Int((min(maxDuration, firstTime - start) * 16000.0).rounded()))
                if padding > 0 {
                    samples.append(contentsOf: [Float](repeating: 0.0, count: padding))
                }
            }
        }
        guard case let .dataBuffer(block) = sampleBuffer.content, !block.isEmpty else { continue }
        guard block.count.isMultiple(of: MemoryLayout<Float>.size) else { return nil }
        let count = block.count / MemoryLayout<Float>.size
        if chunk.count != count {
            chunk = Array(repeating: 0, count: count)
        }
        let copied = chunk.withUnsafeMutableBytes { block.copyBytes(to: $0) }
        guard copied == block.count else { return nil }
        samples.append(contentsOf: chunk.prefix(maxCount - samples.count))
        if samples.count == maxCount { break }
    }
    try Task.checkCancellation()
    return samples
}
