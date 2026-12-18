import Foundation
import AVFoundation
import SwiftSignalKit

public func mediaVideoPreview(path: String, maximumSize: CGSize) -> Signal<CGImage?, NoError> {
    return Signal { subscriber in
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
        do {
            try FileManager.default.linkItem(at: URL(fileURLWithPath: path), to: url)
        } catch {
            subscriber.putNext(nil)
            subscriber.putCompletion()
            return EmptyDisposable
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = maximumSize
        generator.appliesPreferredTrackTransform = true
        generator.generateCGImageAsynchronously(for: .zero) { image, _, _ in
            try? FileManager.default.removeItem(at: url)
            subscriber.putNext(image)
            subscriber.putCompletion()
        }
        return ActionDisposable {
            generator.cancelAllCGImageGeneration()
        }
    } |> runOn(Queue.concurrentDefaultQueue())
}
