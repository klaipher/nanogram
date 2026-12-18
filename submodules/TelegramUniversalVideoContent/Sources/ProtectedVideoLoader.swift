import AVFoundation
import Foundation
import TelegramCore
import UniformTypeIdentifiers

/// The asset retains its loader weakly. The video node owns this object for
/// the lifetime of the player item, including seeks and background playback.
final class ProtectedVideoLoader: NSObject, AVAssetResourceLoaderDelegate {
    private let reader: EngineMediaResource.FileReader
    private let queue = DispatchQueue(label: "Nanogram.ProtectedVideo", qos: .userInitiated)

    init(reader: EngineMediaResource.FileReader) {
        self.reader = reader
        super.init()
    }

    func makeItem() -> AVPlayerItem? {
        guard let url = URL(string: "nanogram-media://local/\(UUID().uuidString).mov") else {
            return nil
        }
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(self, queue: self.queue)
        return AVPlayerItem(asset: asset)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if let info = request.contentInformationRequest {
            info.contentType = UTType.quickTimeMovie.identifier
            info.contentLength = self.reader.contentSize
            info.isByteRangeAccessSupported = true
        }
        guard let data = request.dataRequest else {
            request.finishLoading()
            return true
        }
        guard let end = VideoReadRange.end(start: data.requestedOffset, length: data.requestedLength, all: data.requestsAllDataToEndOfResource, size: self.reader.contentSize) else {
            request.finishLoading(with: CocoaError(.fileReadCorruptFile))
            return true
        }
        self.respond(request, end: end)
        return true
    }

    private func respond(_ request: AVAssetResourceLoadingRequest, end: Int64) {
        guard !request.isCancelled, !request.isFinished, let data = request.dataRequest else {
            return
        }
        let offset = data.currentOffset
        guard let length = VideoReadRange.chunkLength(offset: offset, end: end) else {
            request.finishLoading(with: CocoaError(.fileReadCorruptFile))
            return
        }
        if length == 0 {
            request.finishLoading()
            return
        }
        var chunk = Data(count: length)
        let count = chunk.withUnsafeMutableBytes { buffer -> Int in
            guard let base = buffer.baseAddress else {
                return 0
            }
            return self.reader.read(base, count: length, at: offset)
        }
        guard !request.isCancelled else {
            return
        }
        guard count == length else {
            request.finishLoading(with: CocoaError(.fileReadUnknown))
            return
        }
        data.respond(with: chunk)
        if data.currentOffset == end {
            request.finishLoading()
        } else if data.currentOffset <= offset {
            request.finishLoading(with: CocoaError(.fileReadUnknown))
        } else {
            // Yield after every chunk so AVFoundation can cancel obsolete seeks.
            self.queue.async { [weak self] in
                self?.respond(request, end: end)
            }
        }
    }
}
