import Foundation
import AVFoundation
import SwiftSignalKit

private final class StoryCaptionsAudioReaderState: @unchecked Sendable {
    private let lock = NSLock()
    private var reader: AVAssetReader?
    private var cancelled = false

    func set(_ reader: AVAssetReader) -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        if self.cancelled {
            return false
        }
        self.reader = reader
        return true
    }

    var isCancelled: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.cancelled
    }

    func cancel() {
        self.lock.lock()
        self.cancelled = true
        let reader = self.reader
        self.reader = nil
        self.lock.unlock()
        reader?.cancelReading()
    }
}

/// The first audio track of `asset` as 16 kHz mono Float32 samples (what tinyasr takes), at most `maxDuration` seconds
/// from `start` (asset seconds): sample 0 is at `start`. Nil when the asset has no audio track or reading fails. Read on
/// a background queue; disposal cancels the reader.
func storyCaptionsReadAudio(asset: AVAsset, duration: Double, start: Double, maxDuration: Double) -> Signal<[Float]?, NoError> {
    return Signal { subscriber in
        let state = StoryCaptionsAudioReaderState()
        let task = Task.detached(priority: .userInitiated) {
            let track = try? await asset.loadTracks(withMediaType: .audio).first
            guard !Task.isCancelled, !state.isCancelled else { return }
            guard let track else {
                subscriber.putNext(nil)
                subscriber.putCompletion()
                return
            }
            // Keep synchronous PCM pulls off the cooperative executor.
            Queue.concurrentDefaultQueue().justDispatch {
                guard !state.isCancelled else { return }
                let samples = storyCaptionsReadAudioSync(asset: asset, track: track, duration: duration, start: start, maxDuration: maxDuration, state: state)
                guard !state.isCancelled else { return }
                subscriber.putNext(samples)
                subscriber.putCompletion()
            }
        }
        return ActionDisposable {
            task.cancel()
            state.cancel()
        }
    }
}

private func storyCaptionsReadAudioSync(asset: AVAsset, track: AVAssetTrack, duration: Double, start: Double, maxDuration: Double, state: StoryCaptionsAudioReaderState) -> [Float]? {
    guard let reader = try? AVAssetReader(asset: asset) else {
        return nil
    }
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
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else {
        return nil
    }
    reader.add(output)
    guard state.set(reader) else {
        return nil
    }
    guard reader.startReading() else {
        return nil
    }

    guard let maxCount = Int(exactly: (maxDuration * 16000.0).rounded(.down)), maxCount > 0 else { return nil }
    var samples: [Float] = []
    let expectedDuration = duration.isFinite ? min(maxDuration, max(0, duration - start)) : maxDuration
    samples.reserveCapacity(Int(expectedDuration * 16000.0))
    var isFirstBuffer = true
    while !state.isCancelled, let sampleBuffer = output.copyNextSampleBuffer() {
        if isFirstBuffer {
            isFirstBuffer = false
            // An audio track that starts after `start` (later than the video): silence up to its first sample, so
            // sample i stays at `start + i / 16000` and the words' times are not shifted early.
            let firstTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            if firstTime.isFinite && firstTime > start {
                let padding = min(maxCount, Int((min(maxDuration, firstTime - start) * 16000.0).rounded()))
                if padding > 0 {
                    samples.append(contentsOf: [Float](repeating: 0.0, count: padding))
                }
            }
        }
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            continue
        }
        let length = CMBlockBufferGetDataLength(blockBuffer)
        let count = length / MemoryLayout<Float>.size
        if count == 0 {
            continue
        }
        var chunk = [Float](repeating: 0.0, count: count)
        let status = chunk.withUnsafeMutableBytes { bytes -> OSStatus in
            return CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: bytes.baseAddress!)
        }
        if status != kCMBlockBufferNoErr {
            continue
        }
        samples.append(contentsOf: chunk)
        if samples.count >= maxCount {
            samples.removeLast(samples.count - maxCount)
            break
        }
    }
    if state.isCancelled {
        return nil
    }
    if reader.status == .failed {
        return nil
    }
    if reader.status == .reading {
        reader.cancelReading()
    }
    return samples
}
