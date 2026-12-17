import Foundation
import UIKit
import Metal
import CoreVideo
import IOSurface

/// IOSurface-backed BGRA buffers a Metal pass renders into and Core Animation shows as `layer.contents`
/// without preparing or uploading them again (the CGImage path wraps CPU-visible bytes, which Core Animation
/// copies to the GPU like any CPU frame).
///
/// A surface is never handed out while it is in flight (taken, not yet presented or discarded), while it is the
/// layer's current contents, while the contents it replaced have not been replaced in turn (Core Animation may
/// still read them until its next commit), or while the system reports the IOSurface in use. Thread-safe: frames
/// are taken and encoded off the main thread; `present` runs on the main thread.
public final class MetalSurfacePool {
    public final class Surface {
        public let pixelBuffer: CVPixelBuffer
        public let ioSurface: IOSurfaceRef
        public let texture: MTLTexture
        
        fileprivate var isInFlight = true
        fileprivate var isDisplayed = false
        /// `presentCount` when this surface stopped being the contents; nil while it is or was never.
        fileprivate var retiredAt: Int?
        
        fileprivate init(pixelBuffer: CVPixelBuffer, ioSurface: IOSurfaceRef, texture: MTLTexture) {
            self.pixelBuffer = pixelBuffer
            self.ioSurface = ioSurface
            self.texture = texture
        }
    }
    
    public struct Statistics: Equatable {
        public var created = 0
        public var taken = 0
        public var exhausted = 0
        public var presented = 0
        
        public init() {
        }
    }
    
    public static let defaultMaximumCount = 5
    /// Fewer than three would make a frame wait for the one on screen and the one still being read.
    public static let minimumMaximumCount = 3
    
    public let width: Int
    public let height: Int
    public let maximumCount: Int
    
    private let device: MTLDevice
    private let colorSpace: CGColorSpace
    private let lock = NSLock()
    private var surfaces: [Surface] = []
    private var displayed: Surface?
    private var presentCount = 0
    private var statistics = Statistics()
    
    private final class Registry {
        private let lock = NSLock()
        private let pools = NSHashTable<MetalSurfacePool>.weakObjects()
        private var observers: [NSObjectProtocol] = []
        
        init() {
            // The app in the background or low on memory: no pool keeps surfaces nobody shows or renders into.
            for name in [UIApplication.didEnterBackgroundNotification, UIApplication.didReceiveMemoryWarningNotification] {
                self.observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil, using: { [weak self] _ in
                    self?.trimAll()
                }))
            }
        }
        
        func add(_ pool: MetalSurfacePool) {
            self.lock.lock()
            self.pools.add(pool)
            self.lock.unlock()
        }
        
        private func trimAll() {
            self.lock.lock()
            let all = self.pools.allObjects
            self.lock.unlock()
            for pool in all {
                pool.trim()
            }
        }
    }
    
    private static let registry = Registry()
    
    public init?(device: MTLDevice, width: Int, height: Int, colorSpace: CGColorSpace, maximumCount: Int = MetalSurfacePool.defaultMaximumCount) {
        guard width > 0, height > 0, width <= 8192, height <= 8192 else {
            return nil
        }
        self.device = device
        self.width = width
        self.height = height
        self.colorSpace = colorSpace
        self.maximumCount = max(MetalSurfacePool.minimumMaximumCount, maximumCount)
        MetalSurfacePool.registry.add(self)
    }
    
    /// Gives back every surface that is not being rendered into and is not the layer's contents (the sticker paused or
    /// left the screen, the app went to the background, memory is low). A surface Core Animation still reads stays alive
    /// on its own until it is done; the next frames make surfaces again.
    public func trim() {
        self.lock.lock()
        self.surfaces.removeAll(where: { !$0.isInFlight && !$0.isDisplayed })
        self.lock.unlock()
    }
    
    public var currentStatistics: Statistics {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.statistics
    }
    
    public var surfaceCount: Int {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.surfaces.count
    }
    
    private func isReusableLocked(_ surface: Surface) -> Bool {
        if surface.isInFlight || surface.isDisplayed {
            return false
        }
        if let retiredAt = surface.retiredAt, self.presentCount - retiredAt < 1 {
            return false
        }
        return !IOSurfaceIsInUse(surface.ioSurface)
    }
    
    /// A surface to render into, nil when all of them are busy (the frame is dropped) or none can be made.
    public func take() -> Surface? {
        self.lock.lock()
        if let reusable = self.surfaces.first(where: { self.isReusableLocked($0) }) {
            reusable.isInFlight = true
            reusable.retiredAt = nil
            self.statistics.taken += 1
            self.lock.unlock()
            return reusable
        }
        if self.surfaces.count >= self.maximumCount {
            self.statistics.exhausted += 1
            self.lock.unlock()
            return nil
        }
        // Reserve the slot before creating outside the lock.
        self.lock.unlock()
        
        guard let created = self.makeSurface() else {
            return nil
        }
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        if self.surfaces.count >= self.maximumCount {
            self.statistics.exhausted += 1
            return nil
        }
        self.surfaces.append(created)
        self.statistics.created += 1
        self.statistics.taken += 1
        return created
    }
    
    /// The frame was not drawn: the surface is free again.
    public func discard(_ surface: Surface) {
        self.lock.lock()
        surface.isInFlight = false
        self.lock.unlock()
    }
    
    /// Main thread, right before the surface becomes the layer's contents.
    public func didPresent(_ surface: Surface) {
        self.lock.lock()
        self.presentCount += 1
        if let previous = self.displayed, previous !== surface {
            previous.isDisplayed = false
            previous.retiredAt = self.presentCount
        }
        surface.isInFlight = false
        surface.isDisplayed = true
        surface.retiredAt = nil
        self.displayed = surface
        self.statistics.presented += 1
        self.lock.unlock()
    }
    
    /// The layer's contents were replaced by something that is not one of these surfaces.
    public func didStopDisplaying() {
        self.lock.lock()
        if let previous = self.displayed {
            previous.isDisplayed = false
            previous.retiredAt = self.presentCount
        }
        self.displayed = nil
        self.lock.unlock()
    }
    
    /// A copy of the displayed frame, for consumers that need a CGImage (snapshots, highlight overlays).
    public func snapshotImage() -> CGImage? {
        self.lock.lock()
        let surface = self.displayed
        self.lock.unlock()
        guard let surface else {
            return nil
        }
        let pixelBuffer = surface.pixelBuffer
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
        }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let data = Data(bytes: base, count: bytesPerRow * self.height)
        guard let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }
        return CGImage(
            width: self.width,
            height: self.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: self.colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
    
    private func makeSurface() -> Surface? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: self.width,
            kCVPixelBufferHeightKey: self.height,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfaceCoreAnimationCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]
        ]
        var pixelBufferValue: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, self.width, self.height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &pixelBufferValue) == kCVReturnSuccess, let pixelBuffer = pixelBufferValue else {
            return nil
        }
        guard let ioSurface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else {
            return nil
        }
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferCGColorSpaceKey, self.colorSpace, .shouldPropagate)
        if let iccData = self.colorSpace.copyICCData() {
            IOSurfaceSetValue(ioSurface, "IOSurfaceColorSpace" as CFString, iccData)
        }
        
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: self.width, height: self.height, mipmapped: false)
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .shared
        guard let texture = self.device.makeTexture(descriptor: descriptor, iosurface: ioSurface, plane: 0) else {
            return nil
        }
        return Surface(pixelBuffer: pixelBuffer, ioSurface: ioSurface, texture: texture)
    }
}
