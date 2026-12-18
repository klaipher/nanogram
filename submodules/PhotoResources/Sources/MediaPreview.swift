import Foundation
import ImageIO
import CoreGraphics

/// Read the original dimensions from metadata and let ImageIO downsample before drawing.
public func mediaPhotoPreview(path: String) -> (image: CGImage, originalSize: CGSize)? {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = metadata[kCGImagePropertyPixelWidth] as? Int,
          let height = metadata[kCGImagePropertyPixelHeight] as? Int,
          width > 0, height > 0, width <= Int(Int32.max), height <= Int(Int32.max) else {
        return nil
    }
    let swapped = (5 ... 8).contains(metadata[kCGImagePropertyOrientation] as? Int ?? 1)
    let originalSize = swapped ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: min(320, max(width, height))
    ]
    guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        return nil
    }
    return (thumbnail, originalSize)
}
