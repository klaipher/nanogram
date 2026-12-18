import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers
import Display
import ImageBlur
import Postbox
import SwiftSignalKit

public enum CachedMediaPreview {
    case scaledVideoFrame(CGSize)
    case blurredWallpaper

    private func image(data: Data) -> CGImage? {
        switch self {
        case let .scaledVideoFrame(size):
            guard size.width >= 1, size.height >= 1,
                  size.width <= CGFloat(untrustedImageMaxSide), size.height <= CGFloat(untrustedImageMaxSide),
                  size.width * size.height <= CGFloat(untrustedImageMaxPixelCount),
                  let frame = decodeUntrustedImage(data, fillingPixelSize: size) else {
                return nil
            }
            return generateImage(size, contextGenerator: { size, context in
                context.setBlendMode(.copy)
                context.draw(frame, in: CGRect(origin: .zero, size: size))
            }, scale: 1.0)?.cgImage
        case .blurredWallpaper:
            guard let image = UIImage(data: data) else { return nil }
            return blurredImage(image, radius: 30.0)?.cgImage
        }
    }

    public func render(path: String) -> Signal<CachedMediaResourceRepresentationResult, NoError> {
        return Signal { subscriber in
            defer { subscriber.putCompletion() }
            guard let data = readMediaFileData(path: path, complete: true), let image = self.image(data: data) else {
                return EmptyDisposable
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                try? FileManager.default.removeItem(at: url)
                return EmptyDisposable
            }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.5] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                try? FileManager.default.removeItem(at: url)
                return EmptyDisposable
            }
            subscriber.putNext(.temporaryPath(url.path))
            return EmptyDisposable
        } |> runOn(Queue.concurrentDefaultQueue())
    }
}
