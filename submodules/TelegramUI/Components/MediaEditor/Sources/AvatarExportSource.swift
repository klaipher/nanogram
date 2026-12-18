import AVFoundation
import Photos
import UIKit
import SwiftSignalKit
import TelegramCore

public extension MediaEditorVideoExport {
    static func avatarVideo(asset: AVAsset, isStory: Bool) -> Signal<(Subject, Double), UploadPeerPhotoError> {
        return Signal { subscriber in
            let task = Task.detached(priority: .userInitiated) {
                guard let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 else {
                    if !Task.isCancelled { subscriber.putError(.generic) }
                    return
                }
                guard !Task.isCancelled else { return }
                subscriber.putNext((.video(asset: asset, isStory: isStory), seconds))
                subscriber.putCompletion()
            }
            return ActionDisposable { task.cancel() }
        }
    }

    static func avatarAsset(localIdentifier: String) -> Signal<(Subject, Double), UploadPeerPhotoError> {
        let source = Signal<Subject, UploadPeerPhotoError> { subscriber in
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
                subscriber.putError(.generic)
                return EmptyDisposable
            }
            let manager = PHImageManager.default()
            let request: PHImageRequestID
            if asset.mediaType == .video {
                request = manager.requestAVAsset(forVideo: asset, options: nil) { video, _, _ in
                    guard let video else {
                        subscriber.putError(.generic)
                        return
                    }
                    subscriber.putNext(.video(asset: video, isStory: true))
                    subscriber.putCompletion()
                }
            } else {
                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat
                request = manager.requestImage(for: asset, targetSize: PHImageManagerMaximumSize, contentMode: .default, options: options) { image, info in
                    if info?[PHImageResultIsDegradedKey] as? Bool == true { return }
                    guard let image else {
                        subscriber.putError(.generic)
                        return
                    }
                    subscriber.putNext(.image(image: image))
                    subscriber.putCompletion()
                }
            }
            return ActionDisposable { manager.cancelImageRequest(request) }
        }
        return source
        |> runOn(Queue.concurrentDefaultQueue())
        |> mapToSignal { subject -> Signal<(Subject, Double), UploadPeerPhotoError> in
            if case let .video(asset, isStory) = subject {
                return avatarVideo(asset: asset, isStory: isStory)
            }
            return .single((subject, 3.0))
        }
    }

    /// Hold the exporter until its terminal result, including the asynchronous metadata phase.
    static func avatarResource(account: Account, subject: Subject, configuration: Configuration, progress: @escaping (Float) -> Void = { _ in }) -> Signal<TelegramMediaResource?, UploadPeerPhotoError> {
        return Signal<TelegramMediaResource?, UploadPeerPhotoError> { subscriber in
            let temp = EngineTempBox.shared.tempFile(fileName: "video.mp4")
            let export = MediaEditorVideoExport(account: account, subject: subject, configuration: configuration, outputPath: temp.path, textScale: 2.0)
            let terminal = Atomic<Bool>(value: false)
            let status = (export.status |> deliverOn(Queue())).start(next: { value in
                switch value {
                case .completed:
                    guard !terminal.swap(true) else { return }
                    guard let data = try? Data(contentsOf: URL(fileURLWithPath: temp.path), options: .mappedIfSafe), !data.isEmpty else {
                        subscriber.putError(.generic)
                        return
                    }
                    let resource = LocalFileMediaResource(fileId: Int64.random(in: Int64.min ... Int64.max))
                    TelegramEngine(account: account).resources.storeResourceData(id: EngineMediaResource.Id(resource.id), data: data, synchronous: true)
                    subscriber.putNext(resource)
                    subscriber.putCompletion()
                case .failed:
                    if !terminal.swap(true) { subscriber.putError(.generic) }
                case let .progress(value):
                    Queue.mainQueue().async {
                        if !terminal.with({ $0 }) { progress(value) }
                    }
                case .unknown:
                    break
                }
            })
            return ActionDisposable {
                status.dispose()
                if !terminal.swap(true) { export.cancel() }
                EngineTempBox.shared.dispose(temp)
            }
        }
        |> deliverOnMainQueue
    }
}
