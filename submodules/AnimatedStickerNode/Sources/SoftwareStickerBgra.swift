import Foundation
import Accelerate
import CoreVideo

func canPoolStickerFrame(type: AnimationRendererFrameType, width: Int, height: Int, bytesPerRow: Int, count: Int) -> Bool {
    guard width >= 2, height >= 2, width <= 4096, height <= 4096, bytesPerRow > 0, bytesPerRow <= count / height else {
        return false
    }
    switch type {
    case .yuva:
        return width.isMultiple(of: 2) && height.isMultiple(of: 2)
    case .argb:
        // Match the band of small providers sampled by ASCGImageBuffer.
        return width <= bytesPerRow / 4 && bytesPerRow.isMultiple(of: 4) && (12 * 1024 ... 28 * 1024).contains(bytesPerRow * height)
    case .dct:
        return false
    }
}

func writeArgbStickerFrame(data: Data, width: Int, height: Int, bytesPerRow: Int, multiplyAlpha: Bool, into pixelBuffer: CVPixelBuffer) -> Bool {
    guard canPoolStickerFrame(type: .argb, width: width, height: height, bytesPerRow: bytesPerRow, count: data.count),
          CVPixelBufferGetWidth(pixelBuffer) == width, CVPixelBufferGetHeight(pixelBuffer) == height,
          CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
          CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
        return false
    }
    defer {
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
    }
    // The input and Core Video may pad rows differently. Treat the input padding
    // as extra columns and copy only the actual pixels into the locked surface.
    let pixels = Array(data.prefix(bytesPerRow * height))
    let source = vImage.PixelBuffer<vImage.Interleaved8x4>(pixelValues: pixels, size: vImage.Size(width: bytesPerRow / 4, height: height))
    let target = vImage.PixelBuffer<vImage.Interleaved8x4>(referencing: pixelBuffer, planeIndex: 0)
    source.crop(at: .zero, destination: target)
    if multiplyAlpha {
        target.premultiply(channelOrdering: .RGBA)
    }
    return true
}
