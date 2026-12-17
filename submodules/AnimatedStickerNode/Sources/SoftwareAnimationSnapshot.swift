import Foundation
import UIKit
import CoreVideo
import IOSurface
import Display

// `CALayer.render(in:)` (the snapshot of a deleted message that turns to dust, message share images) draws a layer's
// `contents` itself, in the process, and may draw nothing for a pixel buffer or an IOSurface, as a CGImage never did. So
// the sticker's layer draws a CGImage made from the surface it shows while it renders. The emoji layers do the same
// (`dctRenderWithImageContents`; this module cannot depend on that one).

/// A CGImage with a copy of the pixels of a BGRA surface (a pixel buffer or an IOSurface, as the sticker layer holds
/// them), or nil for anything else (a CGImage needs no conversion).
func surfaceSnapshotImage(fromContents contents: Any?) -> CGImage? {
    guard let contents else {
        return nil
    }
    let typeId = CFGetTypeID(contents as CFTypeRef)
    let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    func copyImage(base: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int) -> CGImage? {
        guard width > 0, height > 0, bytesPerRow >= width * 4 else {
            return nil
        }
        let data = Data(bytes: base, count: bytesPerRow * height)
        guard let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow, space: DeviceGraphicsContextSettings.shared.colorSpace, bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
    if typeId == CVPixelBufferGetTypeID() {
        let pixelBuffer = unsafeBitCast(contents as AnyObject, to: CVPixelBuffer.self)
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA, !CVPixelBufferIsPlanar(pixelBuffer) else {
            return nil
        }
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
        }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }
        return copyImage(base: UnsafeRawPointer(base), width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer), bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer))
    }
    if typeId == IOSurfaceGetTypeID() {
        let surface = unsafeBitCast(contents as AnyObject, to: IOSurfaceRef.self)
        guard IOSurfaceGetPixelFormat(surface) == kCVPixelFormatType_32BGRA, IOSurfaceGetPlaneCount(surface) == 0 else {
            return nil
        }
        guard IOSurfaceLock(surface, .readOnly, nil) == 0 else {
            return nil
        }
        defer {
            IOSurfaceUnlock(surface, .readOnly, nil)
        }
        return copyImage(base: UnsafeRawPointer(IOSurfaceGetBaseAddress(surface)), width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface), bytesPerRow: IOSurfaceGetBytesPerRow(surface))
    }
    return nil
}

/// A layer that draws an image of the surface it shows in `render(in:)`, with actions off and the surface back as its
/// contents in the same transaction. A layer that shows anything else renders as before.
final class SurfaceSnapshotLayer: CALayer {
    override func render(in ctx: CGContext) {
        // The swap changes the model layer, so it is made on the main thread only (where the renderer writes the contents
        // too); off it the layer draws as it is, as `MetalImageLayer` does.
        guard Thread.isMainThread else {
            super.render(in: ctx)
            return
        }
        let contents = self.contents
        guard let image = surfaceSnapshotImage(fromContents: contents) else {
            super.render(in: ctx)
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.contents = image
        super.render(in: ctx)
        self.contents = contents
        CATransaction.commit()
    }
}
