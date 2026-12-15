import Foundation
import CoreGraphics
import ImageIO

public enum ImageDecodeSizing {
    public static let minimumSavingFactor: CGFloat = 1.5

    public static func thumbnailMaxPixelSize(sourceWidth: Int, sourceHeight: Int, targetPixelSize: CGSize) -> Int? {
        guard sourceWidth > 0, sourceHeight > 0, targetPixelSize.width > 0.0, targetPixelSize.height > 0.0,
              targetPixelSize.width.isFinite, targetPixelSize.height.isFinite else {
            return nil
        }
        let scaleNeeded = max(targetPixelSize.width / CGFloat(sourceWidth), targetPixelSize.height / CGFloat(sourceHeight))
        if scaleNeeded * ImageDecodeSizing.minimumSavingFactor >= 1.0 {
            return nil
        }
        let longestSide = CGFloat(max(sourceWidth, sourceHeight))
        let value = (scaleNeeded * longestSide).rounded(.up)
        guard value >= 1.0, value < longestSide else {
            return nil
        }
        return Int(value)
    }

    public static func sourcePixelSize(_ source: CGImageSource) -> (width: Int, height: Int)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
            return nil
        }
        return (width, height)
    }

    public static func downscaledImage(source: CGImageSource, targetPixelSize: CGSize) -> CGImage? {
        guard let size = ImageDecodeSizing.sourcePixelSize(source),
              let maxPixelSize = ImageDecodeSizing.thumbnailMaxPixelSize(sourceWidth: size.width, sourceHeight: size.height, targetPixelSize: targetPixelSize) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: false,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The pixel size a picture drawn into `fittedSize` points needs, in the source's own (unrotated) axes.
    public static func displayPixelSize(fittedSize: CGSize, scale: CGFloat, swapsAxes: Bool) -> CGSize {
        let pixelSize = CGSize(width: fittedSize.width * scale, height: fittedSize.height * scale)
        return swapsAxes ? CGSize(width: pixelSize.height, height: pixelSize.width) : pixelSize
    }

    /// Full-size decode for a draw into `fittedSize` points: a downsampled decode when the source is clearly larger than
    /// the screen pixels it fills, the plain decode otherwise. Orientation is not applied (the caller draws it).
    public static func displayImage(source: CGImageSource, fittedSize: CGSize, scale: CGFloat, swapsAxes: Bool) -> CGImage? {
        let target = ImageDecodeSizing.displayPixelSize(fittedSize: fittedSize, scale: scale, swapsAxes: swapsAxes)
        if let image = ImageDecodeSizing.downscaledImage(source: source, targetPixelSize: target) {
            return image
        }
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    /// The size a source of `sourceWidth` x `sourceHeight` takes when aspect-filled into `bounding` (points). The source
    /// axes are the original ones, so the result does not drift with the rounding of a downsampled decode.
    public static func filledSize(sourceWidth: Int, sourceHeight: Int, bounding: CGSize) -> CGSize? {
        guard sourceWidth > 0, sourceHeight > 0, bounding.width > 0.0, bounding.height > 0.0,
              bounding.width.isFinite, bounding.height.isFinite else {
            return nil
        }
        let factor = max(bounding.width / CGFloat(sourceWidth), bounding.height / CGFloat(sourceHeight))
        return CGSize(width: CGFloat(sourceWidth) * factor, height: CGFloat(sourceHeight) * factor)
    }

    /// Wallpaper with the parallax effect is scaled up on screen by (width + 2 * amount) / width after it is drawn, so
    /// the decode keeps that many more pixels. 1.0 for a degenerate width.
    public static func motionHeadroomScale(width: CGFloat, amount: CGFloat) -> CGFloat {
        guard width > 0.0, width.isFinite, amount > 0.0, amount.isFinite else {
            return 1.0
        }
        return (width + amount * 2.0) / width
    }
}
