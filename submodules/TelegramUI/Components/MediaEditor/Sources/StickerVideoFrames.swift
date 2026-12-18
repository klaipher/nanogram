import AVFoundation
import SwiftSignalKit
import Display
import UIKit

/// One consumer owns the reader and the cached frame. Photo composition and export
/// both count completions, including requests queued while metadata is loading.
final class StickerVideoFrames {
    private final class Request: Sendable {
        let time: Double
        private let callback: Atomic<((MediaEditorComposerEntityFrame?) -> Void)?>

        init(time: Double, completion: @escaping (MediaEditorComposerEntityFrame?) -> Void) {
            self.time = time
            self.callback = Atomic(value: completion)
        }

        func finish(_ frame: MediaEditorComposerEntityFrame?) {
            self.callback.swap(nil)?(frame)
        }

        deinit {
            self.finish(nil)
        }
    }

    private let requests: AsyncStream<Request>.Continuation
    private let worker: Task<Void, Never>

    init(url: URL) {
        let (stream, requests) = AsyncStream<Request>.makeStream()
        self.requests = requests
        self.worker = Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: url)
            let decoder: Decoder?
            if !Task.isCancelled, let track = try? await asset.loadTracks(withMediaType: .video).first, !Task.isCancelled {
                let rate = (try? await track.load(.nominalFrameRate)) ?? 0
                decoder = Decoder(asset: asset, track: track, rate: rate)
            } else {
                // Keep draining requests even if the file has no readable video track.
                decoder = nil
            }
            for await request in stream {
                guard !Task.isCancelled else { break }
                autoreleasepool {
                    let frame = decoder?.frame(at: request.time)
                    request.finish(Task.isCancelled ? nil : frame)
                }
            }
        }
    }

    deinit {
        self.requests.finish()
        self.worker.cancel()
    }

    func frame(at time: Double, completion: @escaping (MediaEditorComposerEntityFrame?) -> Void) {
        self.requests.yield(Request(time: time, completion: completion))
    }

    private final class Decoder {
        private let asset: AVAsset
        private let track: AVAssetTrack
        private let rate: Float
        private var reader: AVAssetReader?
        private var output: AVAssetReaderTrackOutput?
        private var index: Double?
        private var cached: MediaEditorComposerEntityFrame?
        private var alphaMask: CGImage?

        init(asset: AVAsset, track: AVAssetTrack, rate: Float) {
            self.asset = asset
            self.track = track
            self.rate = rate
        }

        deinit {
            if self.reader?.status == .reading {
                self.reader?.cancelReading()
            }
        }

        private func start() -> Bool {
            guard let reader = try? AVAssetReader(asset: self.asset) else { return false }
            let output = AVAssetReaderTrackOutput(track: self.track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                kCVPixelBufferMetalCompatibilityKey as String: true
            ])
            output.alwaysCopiesSampleData = true
            guard reader.canAdd(output) else { return false }
            reader.add(output)
            do {
                try reader.start()
            } catch {
                return false
            }
            self.reader = reader
            self.output = output
            return true
        }

        func frame(at time: Double) -> MediaEditorComposerEntityFrame? {
            let index = self.rate > 0 ? floor(time / (1.0 / Double(self.rate))) : 0
            if self.index == index, let cached = self.cached {
                return cached
            }
            if self.output == nil, !self.start() { return self.cached }
            // The compositor retains a CVPixelBuffer past this call. Provider.next()
            // exposes a read-only buffer whose borrowed backing cannot escape.
            var sample = self.output?.copyNextSampleBuffer()
            if sample == nil, self.reader?.status == .completed, !Task.isCancelled, self.start() {
                sample = self.output?.copyNextSampleBuffer()
            }
            guard let sample, let buffer = CMSampleBufferGetImageBuffer(sample) else { return self.cached }
            if self.alphaMask == nil {
                let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
                self.alphaMask = generateImage(size, scale: 1.0, rotatedContext: { size, context in
                    context.clear(CGRect(origin: .zero, size: size))
                    context.setFillColor(UIColor.white.cgColor)
                    let path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: floor(size.width * 0.03))
                    context.addPath(path.cgPath)
                    context.fillPath()
                })?.cgImage
            }
            self.index = index
            let frame = MediaEditorComposerEntityFrame(content: .pixelBuffer(buffer), alphaMask: self.alphaMask)
            self.cached = frame
            return frame
        }
    }
}
