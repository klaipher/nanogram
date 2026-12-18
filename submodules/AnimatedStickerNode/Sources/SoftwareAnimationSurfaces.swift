import Foundation
import UIKit
import CoreVideo
import IOSurface
import YuvConversion
import SwiftSignalKit
import Display
import TelegramCore

// CPU stickers (`SoftwareAnimationRenderer`, YUVA frames of Lottie stickers) used to make a new bitmap for every frame
// (decodeYUVAToRGBA into a new DrawingContext, a new CGImage as the layer's contents): 576 KB written and 36 page faults
// for a 384 px sticker, per frame, and on device Core Animation kept the data providers of small frame images for good
// (the emoji leak, see DCTFrameSurfaces.swift; the 72x72 site of `SoftwareAnimationRenderer.render` ratcheted
// 600 -> 2160 live in r1215 device logs).
//
// Here a frame is written into a pooled IOSurface-backed 32BGRA pixel buffer with the very conversion the bitmap path uses
// (decodeYUVAToRGBA: per-pixel, premultiplied, the same bytes), tagged with the colour space the bitmap path draws in
// (`DeviceGraphicsContextSettings.shared.colorSpace`, Display P3 on wide-gamut screens), and the layer shows the pixel
// buffer: no bitmap, no data provider. The first version wrote 420v + alpha planes; its chroma was premultiplied by the
// mean alpha of a 2x2 block, which fringed saturated edges, and it carried no colour-space tag, so colours differed from the
// bitmap path and jumped between the two. The pool belongs to one renderer and holds a few buffers that rotate; a buffer
// is written only when it is neither the layer's contents nor in use by the render server, and the free ones are given
// back when the sticker pauses, leaves the screen, the app goes to the background or memory runs low.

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
        public var directSurfaceFrames: Int = 0
    }

    private static let state = Atomic<Snapshot>(value: Snapshot(alive: 0, aliveBytes: 0, made: 0, surfaceFrames: 0, fallbackFrames: 0))

    public static var snapshot: Snapshot {
        return self.state.with { $0 }
    }

    /// "alive 12 (4.4 MB), made 14, surface frames 9120, bitmap fallbacks 0".
    public static var summary: String {
        let value = self.snapshot
        return "alive \(value.alive) (\(String(format: "%.1f", Double(value.aliveBytes) / (1024.0 * 1024.0))) MB), made \(value.made), surface frames \(value.surfaceFrames), bitmap fallbacks \(value.fallbackFrames), direct surface frames \(value.directSurfaceFrames)"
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
            Logger.sharedIfInstalled?.log("AnimatedSticker", "CPU sticker surfaces on: \(SoftwareFrameSurfacePool.normalBufferCount) buffers per renderer (at most \(SoftwareFrameSurfacePool.maximumBufferCount)), first one \(width)x\(height), \(bytes) B (BGRA)")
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

    static func surfaceFrameShown(direct: Bool) {
        let _ = self.state.modify { current in
            var current = current
            current.surfaceFrames &+= 1
            if direct {
                current.directSurfaceFrames &+= 1
            }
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

    /// A free surface must not retain a CVPixelBuffer. The wrapper itself makes
    /// IOSurfaceIsInUse true, even for a frame that never reached Core Animation.
    final class Storage {
        let surface: IOSurface
        fileprivate var reserved = false
        fileprivate var lastUse: UInt64 = 0
        private let bytes: Int

        fileprivate init(surface: IOSurface, width: Int, height: Int) {
            self.surface = surface
            self.bytes = IOSurfaceGetAllocSize(surface)
            SoftwareAnimationSurfaceDiagnostics.surfaceMade(bytes: self.bytes, width: width, height: height)
        }

        deinit {
            SoftwareAnimationSurfaceDiagnostics.surfaceFreed(bytes: self.bytes)
        }
    }

    final class Slot {
        let buffer: CVPixelBuffer
        fileprivate let storage: Storage
        var surface: IOSurface { self.storage.surface }

        fileprivate init(buffer: CVPixelBuffer, storage: Storage) {
            self.buffer = buffer
            self.storage = storage
        }

        /// What the layer holds to show this slot: the pixel buffer; in the simulator its IOSurface (tagged with the colour
        /// space like the buffer), as the simulator does not show the contents of a pixel buffer (the emoji layers do the
        /// same).
        var layerContents: AnyObject {
            #if targetEnvironment(simulator)
            return self.surface
            #else
            return self.buffer
            #endif
        }
    }

    private let lock = NSLock()
    /// Read by the tests (`@testable`), under no lock.
    private(set) var slots: [Storage] = []
    private var width = 0
    private var height = 0
    private(set) var shown: Slot?
    private var tick: UInt64 = 0
    private let isInUse: (IOSurface) -> Bool
    private let colorSpace: CGColorSpace

    /// `isInUse` answers whether the render server still uses a surface; replaceable in tests. `colorSpace` is the one
    /// the bitmap path draws in.
    init(isInUse: @escaping (IOSurface) -> Bool = { IOSurfaceIsInUse($0) }, colorSpace: CGColorSpace = DeviceGraphicsContextSettings.shared.colorSpace) {
        self.isInUse = isInUse
        self.colorSpace = colorSpace
        SoftwareFrameSurfacePool.registry.add(self)
    }

    /// A slot to write the next frame of this size into, or nil when every buffer is busy (the caller then takes the
    /// bitmap path for that frame).
    func acquire(width: Int, height: Int) -> Slot? {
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
        var best: Storage?
        for slot in self.slots where !slot.reserved && slot !== self.shown?.storage && !self.isInUse(slot.surface) {
            if let current = best, current.lastUse <= slot.lastUse {
                continue
            }
            best = slot
        }
        let slot: Slot
        if let best {
            var created: Unmanaged<CVPixelBuffer>?
            guard CVPixelBufferCreateWithIOSurface(kCFAllocatorDefault, best.surface, nil, &created) == kCVReturnSuccess, let buffer = created?.takeRetainedValue() else {
                return nil
            }
            CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, self.colorSpace, .shouldPropagate)
            slot = Slot(buffer: buffer, storage: best)
        } else {
            guard self.slots.count < SoftwareFrameSurfacePool.maximumBufferCount, let created = SoftwareFrameSurfacePool.makeSlot(width: width, height: height, colorSpace: self.colorSpace) else {
                return nil
            }
            self.slots.append(created.storage)
            slot = created
        }
        self.tick &+= 1
        slot.storage.lastUse = self.tick
        slot.storage.reserved = true
        return slot
    }

    /// The frame in `slot` is now the layer's contents; the previous one is free again once the render server lets go of it.
    func show(_ slot: Slot) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        slot.storage.reserved = false
        self.tick &+= 1
        slot.storage.lastUse = self.tick
        self.shown = slot
    }

    /// The frame in `slot` was not shown.
    func discard(_ slot: Slot) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        slot.storage.reserved = false
    }

    /// The layer shows something else now.
    func clearShown() {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        if let shown = self.shown {
            self.tick &+= 1
            shown.storage.lastUse = self.tick
        }
        self.shown = nil
    }

    /// Gives back every buffer but the one the layer shows and the ones being written (a sticker that paused, left the
    /// screen, the app in the background, low memory), and `keepingFree` free ones, the most recently used. The next frame
    /// makes buffers again for what was given back.
    func releaseUnused(keepingFree: Int = 0) {
        self.lock.lock()
        let shown = self.shown?.storage
        var free = self.slots.filter { !$0.reserved && $0 !== shown }.sorted(by: { $0.lastUse > $1.lastUse })
        free.removeFirst(min(max(0, keepingFree), free.count))
        let released = Set(free.map { ObjectIdentifier($0) })
        self.slots.removeAll(where: { released.contains(ObjectIdentifier($0)) })
        self.lock.unlock()
    }

    /// `releaseUnused` for every pool that exists.
    static func releaseUnusedInAllPools() {
        for pool in self.registry.all {
            pool.releaseUnused()
        }
    }

    private final class Registry {
        private let lock = NSLock()
        private let pools = NSHashTable<SoftwareFrameSurfacePool>.weakObjects()
        private var observers: [NSObjectProtocol] = []

        init() {
            // The app in the background or low on memory: no pool keeps buffers it does not show.
            for name in [UIApplication.didEnterBackgroundNotification, UIApplication.didReceiveMemoryWarningNotification] {
                self.observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil, using: { _ in
                    SoftwareFrameSurfacePool.releaseUnusedInAllPools()
                }))
            }
        }

        func add(_ pool: SoftwareFrameSurfacePool) {
            self.lock.lock()
            self.pools.add(pool)
            self.lock.unlock()
        }

        var all: [SoftwareFrameSurfacePool] {
            self.lock.lock()
            defer {
                self.lock.unlock()
            }
            return self.pools.allObjects
        }
    }

    private static let registry = Registry()

    private static func makeSlot(width: Int, height: Int, colorSpace: CGColorSpace) -> Slot? {
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferIOSurfaceCoreAnimationCompatibilityKey as String: true
        ]
        var created: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &created) == kCVReturnSuccess, let buffer = created, let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else {
            return nil
        }
        // The tag the emoji surfaces carry (DCTFrameSurfaces.swift): Core Animation reads it for a pixel buffer and for a
        // surface alike; untagged, the frame would be read as sRGB while the bitmap path draws in Display P3.
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, colorSpace, .shouldPropagate)
        if let properties = colorSpace.copyPropertyList() {
            IOSurfaceSetValue(surface, kIOSurfaceColorSpace, properties)
        }
        return Slot(buffer: buffer, storage: Storage(surface: surface, width: width, height: height))
    }
}

/// The bytes of a YUVA sticker frame (see `compressFrame`): luma `width * height`, interleaved CbCr (`width` bytes per row,
/// half the rows), then the 4-bit alpha two pixels per byte, each row starting on a new byte.
func yuvaStickerFrameLength(width: Int, height: Int) -> Int {
    return width * height * 2 + ((width + 1) / 2) * height
}

/// Writes a YUVA sticker frame into a BGRA pixel buffer of the same size with the conversion of the bitmap path
/// (`decodeYUVAToRGBA`: straight YUV to RGB per pixel, premultiplied), so the surface holds the bytes the bitmap holds.
/// Only even sizes (the renderer's own condition for a surface).
func writeYuvaStickerFrame(data: Data, width: Int, height: Int, into pixelBuffer: CVPixelBuffer) -> Bool {
    guard width >= 2, height >= 2, width % 2 == 0, height % 2 == 0, width <= 4096, height <= 4096 else {
        return false
    }
    guard CVPixelBufferGetWidth(pixelBuffer) == width, CVPixelBufferGetHeight(pixelBuffer) == height, CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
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
    guard let destination = CVPixelBufferGetBaseAddress(pixelBuffer) else {
        return false
    }
    let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
    guard bytesPerRow >= width * 4, bytesPerRow <= Int(Int32.max) else {
        return false
    }
    return data.withUnsafeBytes { bytes -> Bool in
        guard let base = bytes.baseAddress else {
            return false
        }
        decodeYUVAToRGBA(base.assumingMemoryBound(to: UInt8.self), destination.assumingMemoryBound(to: UInt8.self), Int32(width), Int32(height), Int32(bytesPerRow))
        return true
    }
}

/// A frame surface as a bitmap (the bytes the bitmap path makes): for the consumers that need an image (reaction
/// placeholders, a tinted overlay, a clone), made when one asks, not per frame.
func makeImage(fromSurface pixelBuffer: CVPixelBuffer) -> UIImage? {
    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    guard width > 0, height > 0, CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
        return nil
    }
    guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
        return nil
    }
    defer {
        CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
    }
    guard let source = CVPixelBufferGetBaseAddress(pixelBuffer) else {
        return nil
    }
    let sourceBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
    return generateImagePixel(CGSize(width: CGFloat(width), height: CGFloat(height)), scale: 1.0, pixelGenerator: { _, pixelData, contextBytesPerRow in
        let rowLength = min(width * 4, sourceBytesPerRow, contextBytesPerRow)
        for y in 0 ..< height {
            memcpy(pixelData.advanced(by: y * contextBytesPerRow), source.advanced(by: y * sourceBytesPerRow), rowLength)
        }
    })
}
