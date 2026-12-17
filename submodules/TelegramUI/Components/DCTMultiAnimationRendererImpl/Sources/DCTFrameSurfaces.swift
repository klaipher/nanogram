import Foundation
import UIKit
import CoreVideo
import IOSurface
import ObjectiveC
import Accelerate
import SwiftSignalKit
import Display
import MultiAnimationRenderer
import AnimationCache

// RGBA emoji frames reach their layers as IOSurface-backed BGRA pixel buffers from a pool, not as CGImages over our
// malloc'd bytes.
//
// r1215 device builds 202612162003 and 202612170103: every 64x64 (16 384 B) and 80x80 (25 600 B) frame bitmap the
// renderer made stayed alive (sampled live ~= made, thousands, 30-50 MB in minutes); 96x96, 112x112 and 128x128 frames,
// made the same way and shown on the same layer classes, were freed. The leak witnesses showed what holds them: the
// frame's CGImage was freed, but its data provider kept two extra references (the two Core Animation takes while the
// image is on screen) after the layer had moved on to later frames, for minutes. A frame's provider and bytes are held
// below the image, inside Core Animation, and only for small bitmaps; the simulator never holds them. Nothing in our code
// can release such a reference. So these frames no longer give Core Animation a data provider at all: their pixels are
// copied into a pooled BGRA surface, Core Animation shows the surface without copying it, and a surface comes back to
// the pool once nothing shows it, so what a layer can hold is a few surfaces, reused, not one bitmap per frame.

/// The frame surfaces that exist, for the memory log (readable from any thread).
public enum DCTFrameSurfaceDiagnostics {
    public struct Snapshot: Equatable {
        /// Surfaces alive now: shown by a layer, held by Core Animation, the current frame of an item, or free in a pool.
        /// A healthy count stays near a few per animated item on screen; one that climbs with `made` means something
        /// keeps the surfaces as it kept the bitmaps.
        public var alive: Int
        public var aliveBytes: Int
        /// Surfaces the pools allocated since launch (a reused surface is not counted again).
        public var made: Int
    }

    private static let state = Atomic<Snapshot>(value: Snapshot(alive: 0, aliveBytes: 0, made: 0))

    public static var snapshot: Snapshot {
        return state.with { $0 }
    }

    /// "alive 42 (1.3 MB), made 61".
    public static var summary: String {
        let value = self.snapshot
        return "alive \(value.alive) (\(String(format: "%.1f", Double(value.aliveBytes) / (1024.0 * 1024.0))) MB), made \(value.made)"
    }

    fileprivate static func surfaceMade(bytes: Int) {
        let _ = state.modify { current in
            var current = current
            current.alive += 1
            current.aliveBytes += bytes
            current.made &+= 1
            return current
        }
    }

    fileprivate static func surfaceFreed(bytes: Int) {
        let _ = state.modify { current in
            var current = current
            current.alive -= 1
            current.aliveBytes -= bytes
            return current
        }
    }
}

// Associated with a surface the first time a pool hands it out, so it lives exactly as long as the surface: a reused
// surface keeps it, a freed one ends it. (A pool buffer's CoreVideo attachments are dropped each time it goes back to
// the pool, so they cannot mark a surface.)
private final class DCTFrameSurfaceMarker {
    let bytes: Int

    init(bytes: Int) {
        self.bytes = bytes
        DCTFrameSurfaceDiagnostics.surfaceMade(bytes: bytes)
    }

    deinit {
        DCTFrameSurfaceDiagnostics.surfaceFreed(bytes: self.bytes)
    }
}

private var frameSurfaceMarkerKey: UInt8 = 0

/// Pools of IOSurface-backed BGRA (premultiplied, the cache's RGBA byte order) pixel buffers, one per frame size.
/// Like YuvaPixelBufferPools: a buffer goes back to its pool when the frame and Core Animation let go of it, and the
/// pool hands it out again only when the render server no longer uses its surface.
final class BgraPixelBufferPools {
    static let shared = BgraPixelBufferPools()

    private struct Key: Hashable {
        let width: Int
        let height: Int
    }

    private let lock = NSLock()
    private var pools: [Key: CVPixelBufferPool] = [:]
    private var observers: [NSObjectProtocol] = []
    let colorSpace: CGColorSpace
    private let colorSpaceProperties: CFPropertyList?

    init(colorSpace: CGColorSpace = DeviceGraphicsContextSettings.shared.colorSpace) {
        // The colour space the image path tags its frames with (Display P3 on wide-gamut screens), so the colours stay
        // as they were.
        self.colorSpace = colorSpace
        self.colorSpaceProperties = colorSpace.copyPropertyList()
        let center = NotificationCenter.default
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.didReceiveMemoryWarningNotification] {
            self.observers.append(center.addObserver(forName: name, object: nil, queue: nil, using: { [weak self] _ in
                self?.flush()
            }))
        }
    }

    deinit {
        self.observers.forEach(NotificationCenter.default.removeObserver)
    }

    var poolCount: Int {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.pools.count
    }

    /// Releases the free buffers and forgets the pools; buffers in use keep their pool alive until they are released.
    func flush() {
        self.lock.lock()
        let current = Array(self.pools.values)
        self.pools.removeAll()
        self.lock.unlock()
        for pool in current {
            CVPixelBufferPoolFlush(pool, .excessBuffers)
        }
    }

    func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        guard width > 0, height > 0, width <= 4096, height <= 4096 else {
            return nil
        }
        let key = Key(width: width, height: height)
        self.lock.lock()
        var pool = self.pools[key]
        if pool == nil {
            // Emoji come in a dozen sizes or so; past this many the pools start over (buffers in use are unaffected).
            if self.pools.count >= 32 {
                self.pools.removeAll()
            }
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
            ]
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &created)
            pool = created
            self.pools[key] = created
        }
        self.lock.unlock()
        guard let pool else {
            return nil
        }
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
        guard let pixelBuffer, let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else {
            return nil
        }
        if objc_getAssociatedObject(surface, &frameSurfaceMarkerKey) == nil {
            objc_setAssociatedObject(surface, &frameSurfaceMarkerKey, DCTFrameSurfaceMarker(bytes: IOSurfaceGetAllocSize(surface)), .OBJC_ASSOCIATION_RETAIN)
            // Once per surface (it keeps the value when reused). Core Animation reads it for a pixel buffer and for a
            // surface alike; untagged, the frame would be read as sRGB.
            if let colorSpaceProperties = self.colorSpaceProperties {
                IOSurfaceSetValue(surface, kIOSurfaceColorSpace, colorSpaceProperties)
            }
        }
        return pixelBuffer
    }
}

/// Which of a frame's forms its targets will show (`ItemAnimationContext.Frame`): made with the frame on the loading
/// queue so the main thread only assigns them; a form nobody asked for is made on the main thread when needed.
struct DCTFrameOutputs: Equatable {
    /// A BGRA surface of an RGBA frame (targets that take pixel buffers, not drawing alpha only).
    var surface: Bool
    /// A BGRA surface with the frame's alpha in every channel (targets that take pixel buffers and draw alpha only).
    var maskSurface: Bool
    /// A CGImage (targets that take images only).
    var image: Bool

    static let image = DCTFrameOutputs(surface: false, maskSurface: false, image: true)

    static func forTargets(_ targets: [MultiAnimationRenderTarget]) -> DCTFrameOutputs {
        var result = DCTFrameOutputs(surface: false, maskSurface: false, image: false)
        for target in targets {
            if target.acceptsPixelBufferContents {
                if target.contentsAlphaIsMask {
                    result.maskSurface = true
                } else {
                    result.surface = true
                }
            } else {
                result.image = true
            }
        }
        if !result.surface && !result.maskSurface && !result.image {
            return .image
        }
        return result
    }
}

/// Copies an RGBA cache frame (BGRA in memory, premultiplied) into a pooled surface; with `alphaOnly` every channel
/// gets the pixel's alpha (premultiplied white), which a tinted target shows the same whether or not its contentsSwizzle
/// "AAAA" is applied to the surface.
func makeBgraFrameSurface(data: Data, width: Int, height: Int, bytesPerRow: Int, alphaOnly: Bool, pools: BgraPixelBufferPools = .shared) -> CVPixelBuffer? {
    guard width > 0, height > 0, bytesPerRow >= width * 4 else {
        return nil
    }
    let (length, overflow) = bytesPerRow.multipliedReportingOverflow(by: height)
    guard !overflow, data.count >= length else {
        return nil
    }
    guard let pixelBuffer = pools.makeBuffer(width: width, height: height) else {
        return nil
    }
    guard CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
        return nil
    }
    defer {
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
    }
    guard let destination = CVPixelBufferGetBaseAddress(pixelBuffer) else {
        return nil
    }
    let destinationBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
    guard destinationBytesPerRow >= width * 4 else {
        return nil
    }
    let ok = data.withUnsafeBytes { bytes -> Bool in
        guard let source = bytes.baseAddress else {
            return false
        }
        if alphaOnly {
            var sourceBuffer = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source), height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: bytesPerRow)
            var destinationBuffer = vImage_Buffer(data: destination, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: destinationBytesPerRow)
            // BGRA in memory: alpha is the fourth byte.
            let permuteMap: [UInt8] = [3, 3, 3, 3]
            return vImagePermuteChannels_ARGB8888(&sourceBuffer, &destinationBuffer, permuteMap, vImage_Flags(kvImageDoNotTile)) == kvImageNoError
        }
        if destinationBytesPerRow == bytesPerRow {
            memcpy(destination, source, length)
        } else {
            for row in 0 ..< height {
                memcpy(destination.advanced(by: row * destinationBytesPerRow), source.advanced(by: row * bytesPerRow), width * 4)
            }
        }
        return true
    }
    return ok ? pixelBuffer : nil
}

/// The alpha plane of a YUVA cache frame in every channel of a pooled BGRA surface (see makeBgraFrameSurface).
func makeBgraMaskSurface(alpha: AnimationCacheItemFrame.Plane, pools: BgraPixelBufferPools = .shared) -> CVPixelBuffer? {
    guard alpha.width > 0, alpha.height > 0, alpha.bytesPerRow >= alpha.width else {
        return nil
    }
    let (length, overflow) = alpha.bytesPerRow.multipliedReportingOverflow(by: alpha.height)
    guard !overflow, alpha.data.count >= length else {
        return nil
    }
    guard let pixelBuffer = pools.makeBuffer(width: alpha.width, height: alpha.height) else {
        return nil
    }
    guard CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
        return nil
    }
    defer {
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
    }
    guard let destination = CVPixelBufferGetBaseAddress(pixelBuffer) else {
        return nil
    }
    var destinationBuffer = vImage_Buffer(data: destination, height: vImagePixelCount(alpha.height), width: vImagePixelCount(alpha.width), rowBytes: CVPixelBufferGetBytesPerRow(pixelBuffer))
    let ok = alpha.data.withUnsafeBytes { bytes -> Bool in
        guard let source = bytes.baseAddress else {
            return false
        }
        var plane = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source), height: vImagePixelCount(alpha.height), width: vImagePixelCount(alpha.width), rowBytes: alpha.bytesPerRow)
        return vImageConvert_Planar8toARGB8888(&plane, &plane, &plane, &plane, &destinationBuffer, vImage_Flags(kvImageDoNotTile)) == kvImageNoError
    }
    return ok ? pixelBuffer : nil
}

/// Whether `current` (a layer's contents) is `wanted`, or is the surface of the pixel buffer `wanted` (targets in the
/// simulator show a pixel buffer's surface).
func dctContentsMatch(_ current: AnyObject, _ wanted: AnyObject) -> Bool {
    if current === wanted {
        return true
    }
    if CFGetTypeID(wanted as CFTypeRef) == CVPixelBufferGetTypeID() {
        let pixelBuffer = unsafeBitCast(wanted, to: CVPixelBuffer.self)
        if let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue(), (surface as AnyObject) === current {
            return true
        }
    }
    return false
}
