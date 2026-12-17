import Foundation
import UIKit
import CoreVideo
import IOSurface
import Display

// `CALayer.render(in:)` (message share images, snapshots drawn by code) draws a layer's `contents` itself, in the
// process. Layers whose contents are CVPixelBuffers or IOSurfaces (DCTFrameSurfaces.swift) may draw nothing there, as
// a CGImage always did. So such a layer draws a CGImage made from its current surface while it renders.

/// A CGImage with a copy of the pixels of a BGRA surface (a pixel buffer or an IOSurface, as layers hold them), or
/// nil for anything else (a CGImage needs no conversion, a YUV surface has no such image).
public func dctSnapshotImage(fromContents contents: Any?) -> CGImage? {
    guard let contents else {
        return nil
    }
    let typeId = CFGetTypeID(contents as CFTypeRef)
    let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    func copyImage(base: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int, colorSpace: CGColorSpace) -> CGImage? {
        guard width > 0, height > 0, bytesPerRow >= width * 4 else {
            return nil
        }
        let data = Data(bytes: base, count: bytesPerRow * height)
        guard let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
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
        return copyImage(base: UnsafeRawPointer(base), width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer), bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer), colorSpace: BgraPixelBufferPools.shared.colorSpace)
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
        return copyImage(base: UnsafeRawPointer(IOSurfaceGetBaseAddress(surface)), width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface), bytesPerRow: IOSurfaceGetBytesPerRow(surface), colorSpace: BgraPixelBufferPools.shared.colorSpace)
    }
    return nil
}

/// Runs `render` (the layer's `super.render(in:)`) with a CGImage of the layer's surface contents in place of the
/// surface, then puts the surface back. `setRawContents` sets the CALayer's own `contents` (`super.contents = ...`
/// in the layer subclass, not its overriding property, which has side effects). A layer that shows anything else
/// renders as before.
public func dctRenderWithImageContents(contents: Any?, setRawContents: (Any?) -> Void, render: () -> Void) {
    // The swap changes the model layer, so it is made on the main thread only (where the renderer writes the contents
    // too); off it the layer draws as it is, as `MetalImageLayer` does.
    guard Thread.isMainThread else {
        render()
        return
    }
    guard let image = dctSnapshotImage(fromContents: contents) else {
        render()
        return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    setRawContents(image)
    render()
    setRawContents(contents)
    CATransaction.commit()
}

/// A plain layer that gets surfaces copied to its contents (the reply pattern tiles of `MessageInlineBlockBackgroundView`)
/// and draws an image of them in `render(in:)`, as the emoji layers do.
public final class DCTSurfaceSnapshotSimpleLayer: SimpleLayer {
    override public func render(in ctx: CGContext) {
        dctRenderWithImageContents(contents: self.contents, setRawContents: { super.contents = $0 }, render: { super.render(in: ctx) })
    }
}
