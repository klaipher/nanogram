import Foundation
import UIKit
import CoreVideo
import IOSurface
import Accelerate
import SwiftSignalKit
import Display
import TelegramCore

// CPU stickers (`SoftwareAnimationRenderer`, YUVA frames of Lottie stickers) used to make a new bitmap for every frame
// (decodeYUVAToRGBA into a new DrawingContext, a new CGImage as the layer's contents): 576 KB written and 36 page faults
// for a 384 px sticker, per frame, and on device Core Animation kept the data providers of small frame images for good
// (the emoji leak, see DCTFrameSurfaces.swift; the 72x72 site of `SoftwareAnimationRenderer.render` ratcheted
// 600 -> 2160 live in r1215 device logs).
//
// Here a frame is written straight from the decoded YUVA planes into a pooled IOSurface-backed
// 420YpCbCr8VideoRange_8A_TriPlanar pixel buffer, and the layer shows the surface: no bitmap, no data provider, no
// YUVA -> BGRA conversion. The pool belongs to one renderer and holds a few buffers that rotate; a buffer is written only
// when it is neither the layer's contents nor in use by the render server.

/// The switch of the surface path (Debug Settings). Off: every frame takes the bitmap path, as before.
public enum SoftwareAnimationSurfaceSettings {
    private static let enabled = Atomic<Bool>(value: true)

    public static var usesSurfaceContents: Bool {
        get {
            return self.enabled.with { $0 }
        }
        set {
            let _ = self.enabled.swap(newValue)
        }
    }
}

/// What the surface path did, for the memory log (readable from any thread).
public enum SoftwareAnimationSurfaceDiagnostics {
    public struct Snapshot: Equatable {
        /// Surfaces owned by renderers' pools now (a surface Core Animation still shows after its renderer is gone is not counted).
        public var alive: Int
        public var aliveBytes: Int
        /// Surfaces allocated since launch (a reused one is not counted again).
        public var made: Int
        /// Frames shown as a surface, and frames that wanted one but took the bitmap path (every buffer busy, or the
        /// planes did not fit).
        public var surfaceFrames: Int
        public var fallbackFrames: Int
    }

    private static let state = Atomic<Snapshot>(value: Snapshot(alive: 0, aliveBytes: 0, made: 0, surfaceFrames: 0, fallbackFrames: 0))

    public static var snapshot: Snapshot {
        return self.state.with { $0 }
    }

    /// "alive 12 (4.4 MB), made 14, surface frames 9120, bitmap fallbacks 0".
    public static var summary: String {
        let value = self.snapshot
        return "alive \(value.alive) (\(String(format: "%.1f", Double(value.aliveBytes) / (1024.0 * 1024.0))) MB), made \(value.made), surface frames \(value.surfaceFrames), bitmap fallbacks \(value.fallbackFrames)"
    }

    private static let loggedFirstSurface = Atomic<Bool>(value: false)
    private static let loggedFirstFallback = Atomic<Bool>(value: false)

    fileprivate static func surfaceMade(bytes: Int, width: Int, height: Int) {
        let _ = self.state.modify { current in
            var current = current
            current.alive += 1
            current.aliveBytes += bytes
            current.made &+= 1
            return current
        }
        if !self.loggedFirstSurface.swap(true) {
            Logger.sharedIfInstalled?.log("AnimatedSticker", "CPU sticker surfaces on: \(SoftwareFrameSurfacePool.normalBufferCount) buffers per renderer (at most \(SoftwareFrameSurfacePool.maximumBufferCount)), first one \(width)x\(height), \(bytes) B (420v + alpha)")
        }
    }

    fileprivate static func surfaceFreed(bytes: Int) {
        let _ = self.state.modify { current in
            var current = current
            current.alive -= 1
            current.aliveBytes -= bytes
            return current
        }
    }

    static func surfaceFrameShown() {
        let _ = self.state.modify { current in
            var current = current
            current.surfaceFrames &+= 1
            return current
        }
    }

    static func fallbackFrame(reason: String) {
        let _ = self.state.modify { current in
            var current = current
            current.fallbackFrames &+= 1
            return current
        }
        if !self.loggedFirstFallback.swap(true) {
            Logger.sharedIfInstalled?.log("AnimatedSticker", "CPU sticker surface frame took the bitmap path: \(reason) (logged once)")
        }
    }
}

/// The few surfaces of one renderer.
///
/// A slot is free when it is neither reserved (acquired, not yet shown or discarded), nor the surface the layer shows, nor in
/// use by the render server (IOSurfaceIsInUse: Core Animation holds the surface of the committed frame until it has
/// committed the next one). The least recently used free slot is taken, so with three buffers a frame is written
/// into a buffer that was shown two frames ago at the earliest. All members are safe to call from any thread: frames
/// are written on the render queue, shown on the main thread.
final class SoftwareFrameSurfacePool {
    static let normalBufferCount = 3
    static let maximumBufferCount = 4

    final class Slot {
        let buffer: CVPixelBuffer
        let surface: IOSurface
        fileprivate var reserved = false
        fileprivate var lastUse: UInt64 = 0
        private let bytes: Int

        fileprivate init(buffer: CVPixelBuffer, surface: IOSurface, width: Int, height: Int) {
            self.buffer = buffer
            self.surface = surface
            self.bytes = IOSurfaceGetAllocSize(surface)
            SoftwareAnimationSurfaceDiagnostics.surfaceMade(bytes: self.bytes, width: width, height: height)
        }

        deinit {
            SoftwareAnimationSurfaceDiagnostics.surfaceFreed(bytes: self.bytes)
        }
    }

    private let lock = NSLock()
    private var slots: [Slot] = []
    private var width = 0
    private var height = 0
    private var shown: Slot?
    private var tick: UInt64 = 0
    private let isInUse: (IOSurface) -> Bool

    /// `isInUse` answers whether the render server still uses a surface; replaceable in tests.
    init(isInUse: @escaping (IOSurface) -> Bool = { IOSurfaceIsInUse($0) }) {
        self.isInUse = isInUse
    }

    var bufferCount: Int {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.slots.count
    }

    /// A slot to write the next frame of this size into, or nil when every buffer is busy (the caller then takes the
    /// bitmap path for that frame).
    /// - Parameter ignoreServerUse: the layer is not in a window, so the render server never sees what it shows (a layer
    ///   that is not committed does not release the surfaces it showed before either); only the buffer it shows is kept.
    func acquire(width: Int, height: Int, ignoreServerUse: Bool = false) -> Slot? {
        guard width > 0, height > 0, width <= 4096, height <= 4096 else {
            return nil
        }
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        if self.width != width || self.height != height {
            // A new size: the old buffers are dropped (one Core Animation still shows stays alive on its own).
            self.slots.removeAll()
            self.shown = nil
            self.width = width
            self.height = height
        }
        var best: Slot?
        for slot in self.slots where !slot.reserved && slot !== self.shown && (ignoreServerUse || !self.isInUse(slot.surface)) {
            if let current = best, current.lastUse <= slot.lastUse {
                continue
            }
            best = slot
        }
        if best == nil, self.slots.count < SoftwareFrameSurfacePool.maximumBufferCount, let created = SoftwareFrameSurfacePool.makeSlot(width: width, height: height) {
            self.slots.append(created)
            best = created
        }
        guard let slot = best else {
            return nil
        }
        self.tick &+= 1
        slot.lastUse = self.tick
        slot.reserved = true
        return slot
    }

    /// The frame in `slot` is now the layer's contents; the previous one is free again once the render server lets go of it.
    func show(_ slot: Slot) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        slot.reserved = false
        self.tick &+= 1
        slot.lastUse = self.tick
        self.shown = slot
    }

    /// The frame in `slot` was not shown.
    func discard(_ slot: Slot) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        slot.reserved = false
    }

    /// The layer shows something else now.
    func clearShown() {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        if let shown = self.shown {
            self.tick &+= 1
            shown.lastUse = self.tick
        }
        self.shown = nil
    }

    func isShown(_ surface: AnyObject) -> Bool {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.shown?.surface === surface
    }

    private static func makeSlot(width: Int, height: Int) -> Slot? {
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8VideoRange_8A_TriPlanar,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferIOSurfaceCoreAnimationCompatibilityKey as String: true
        ]
        var created: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr8VideoRange_8A_TriPlanar, attributes as CFDictionary, &created) == kCVReturnSuccess, let buffer = created, let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else {
            return nil
        }
        // Without the matrix Core Animation assumes BT.601 (the emoji surfaces carry it too).
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        return Slot(buffer: buffer, surface: surface, width: width, height: height)
    }
}

// The frames are full-range BT.709 with a 4-bit alpha; 'v0a8' is video range, so the values are remapped.
private let fullToVideoRangeLuma: [UInt8] = (0 ... 255).map { value in
    return UInt8(clamping: Int((16.0 + Double(value) * 219.0 / 255.0).rounded()))
}

/// The bytes of a YUVA sticker frame (see `compressFrame`): luma `width * height`, interleaved CbCr (`width` bytes per row,
/// half the rows), then the 4-bit alpha two pixels per byte, each row starting on a new byte.
func yuvaStickerFrameLength(width: Int, height: Int) -> Int {
    return width * height * 2 + ((width + 1) / 2) * height
}

/// Writes a YUVA sticker frame into a 420v + alpha pixel buffer of the same size, premultiplied as the bitmap path
/// shows it (decodeYUVAToRGBA converts straight YUV to RGB, then premultiplies; the surface holds the premultiplied
/// planes, as the emoji cache does: luma times alpha, chroma offset from 128 times the alpha of the 2x2 block). Only
/// even sizes: the chroma plane of an odd one does not fit the frame's rows.
func writeYuvaStickerFrame(data: Data, width: Int, height: Int, into pixelBuffer: CVPixelBuffer) -> Bool {
    guard width >= 2, height >= 2, width % 2 == 0, height % 2 == 0, width <= 4096, height <= 4096 else {
        return false
    }
    guard CVPixelBufferGetWidth(pixelBuffer) == width, CVPixelBufferGetHeight(pixelBuffer) == height, CVPixelBufferGetPlaneCount(pixelBuffer) == 3 else {
        return false
    }
    guard data.count >= yuvaStickerFrameLength(width: width, height: height) else {
        return false
    }
    guard CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
        return false
    }
    defer {
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
    }
    guard let destinationY = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0), let destinationCbCr = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1), let destinationAlpha = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 2) else {
        return false
    }
    let strideY = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
    let strideCbCr = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
    let strideAlpha = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 2)
    guard strideY >= width, strideCbCr >= width, strideAlpha >= width else {
        return false
    }
    return data.withUnsafeBytes { bytes -> Bool in
        guard let base = bytes.baseAddress else {
            return false
        }
        let source = base.assumingMemoryBound(to: UInt8.self)
        let sourceCbCr = source.advanced(by: width * height)
        let sourceAlpha = source.advanced(by: width * height * 2)
        let sourceAlphaStride = (width + 1) / 2

        // The alpha plane first (4 bits to 8 as the bitmap path expands them: a | a >> 4); the other planes read it.
        let alphaPlane = destinationAlpha.assumingMemoryBound(to: UInt8.self)
        for y in 0 ..< height {
            let packed = sourceAlpha.advanced(by: y * sourceAlphaStride)
            let row = alphaPlane.advanced(by: y * strideAlpha)
            for x in 0 ..< width / 2 {
                let value = packed[x]
                let high = value & 0xf0
                let low = (value & 0x0f) << 4
                row[x * 2] = high | (high >> 4)
                row[x * 2 + 1] = low | (low >> 4)
            }
        }

        var sourceLuma = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source), height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
        var alphaBuffer = vImage_Buffer(data: destinationAlpha, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: strideAlpha)
        var destinationLuma = vImage_Buffer(data: destinationY, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: strideY)
        guard vImagePremultiplyData_Planar8(&sourceLuma, &alphaBuffer, &destinationLuma, vImage_Flags(kvImageDoNotTile)) == kvImageNoError else {
            return false
        }
        guard vImageTableLookUp_Planar8(&destinationLuma, &destinationLuma, fullToVideoRangeLuma, vImage_Flags(kvImageDoNotTile)) == kvImageNoError else {
            return false
        }

        let chromaOut = destinationCbCr.assumingMemoryBound(to: UInt8.self)
        for cy in 0 ..< height / 2 {
            let alphaTop = alphaPlane.advanced(by: cy * 2 * strideAlpha)
            let alphaBottom = alphaTop.advanced(by: strideAlpha)
            let input = sourceCbCr.advanced(by: cy * width)
            let output = chromaOut.advanced(by: cy * strideCbCr)
            for cx in 0 ..< width / 2 {
                let sum = Int32(alphaTop[cx * 2]) + Int32(alphaTop[cx * 2 + 1]) + Int32(alphaBottom[cx * 2]) + Int32(alphaBottom[cx * 2 + 1])
                let alpha = (sum + 2) >> 2
                output[cx * 2] = scaledChroma(input[cx * 2], alpha: alpha)
                output[cx * 2 + 1] = scaledChroma(input[cx * 2 + 1], alpha: alpha)
            }
        }
        return true
    }
}

// 128 + (value - 128) * alpha / 255, in the video range (x 224 / 255), rounded half away from zero.
@inline(__always)
private func scaledChroma(_ value: UInt8, alpha: Int32) -> UInt8 {
    let scaled = (Int32(value) - 128) * alpha * 224
    let rounded = scaled >= 0 ? (scaled + 32512) / 65025 : -((-scaled + 32512) / 65025)
    return UInt8(clamping: 128 + rounded)
}

private func videoRangeToRgbConversion() -> vImage_YpCbCrToARGB {
    var info = vImage_YpCbCrToARGB()
    var pixelRange = vImage_YpCbCrPixelRange(Yp_bias: 16, CbCr_bias: 128, YpRangeMax: 235, CbCrRangeMax: 240, YpMax: 255, YpMin: 0, CbCrMax: 255, CbCrMin: 0)
    vImageConvert_YpCbCrToARGB_GenerateConversion(kvImage_YpCbCrToARGBMatrix_ITU_R_709_2, &pixelRange, &info, kvImage420Yp8_Cb8_Cr8, kvImageARGB8888, 0)
    return info
}

private let videoRangeConversion: vImage_YpCbCrToARGB = videoRangeToRgbConversion()

/// A frame surface as a bitmap (premultiplied BGRA, the form the bitmap path makes): for the consumers that need an image
/// (reaction placeholders, a tinted overlay), made when one asks, not per frame.
func makeImage(fromYuvaSurface pixelBuffer: CVPixelBuffer) -> UIImage? {
    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    guard width > 0, height > 0, CVPixelBufferGetPlaneCount(pixelBuffer) == 3 else {
        return nil
    }
    guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
        return nil
    }
    defer {
        CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
    }
    guard let planeY = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0), let planeCbCr = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1), let planeAlpha = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 2) else {
        return nil
    }
    var info = videoRangeConversion
    var sourceY = vImage_Buffer(data: planeY, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0))
    var sourceCbCr = vImage_Buffer(data: planeCbCr, height: vImagePixelCount(height / 2), width: vImagePixelCount(width / 2), rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1))
    var sourceAlpha = vImage_Buffer(data: planeAlpha, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 2))
    var ok = true
    let image = generateImagePixel(CGSize(width: CGFloat(width), height: CGFloat(height)), scale: 1.0, pixelGenerator: { _, pixelData, contextBytesPerRow in
        var destination = vImage_Buffer(data: pixelData, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: contextBytesPerRow)
        let permuteMap: [UInt8] = [3, 2, 1, 0]
        // The planes already hold premultiplied values, so the conversion gives premultiplied BGRA; the alpha is the
        // fourth byte of each pixel.
        ok = vImageConvert_420Yp8_CbCr8ToARGB8888(&sourceY, &sourceCbCr, &destination, &info, permuteMap, 255, vImage_Flags(kvImageDoNotTile)) == kvImageNoError
        ok = ok && vImageOverwriteChannels_ARGB8888(&sourceAlpha, &destination, &destination, 0x1, vImage_Flags(kvImageDoNotTile)) == kvImageNoError
    })
    return ok ? image : nil
}
