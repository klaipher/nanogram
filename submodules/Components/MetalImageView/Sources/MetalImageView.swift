import Foundation
import UIKit
import Metal
import IOSurface
import Display

private func alignUp(size: Int, align: Int) -> Int {
    precondition(((align - 1) & align) == 0, "Align must be a power of two")

    let alignmentMask = align - 1
    return (size + alignmentMask) & ~alignmentMask
}

open class MetalImageLayer: CALayer {
    fileprivate final class TextureStoragePool {
        let width: Int
        let height: Int
        
        // Contents come back from the CGImage data provider's deallocator, on whichever thread
        // releases the image, while drawables are taken on the renderer's.
        private let lock = NSLock()
        private var items: [TextureStorage.Content] = []
        
        init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
        
        func recycle(content: TextureStorage.Content) {
            self.lock.lock()
            defer {
                self.lock.unlock()
            }
            if self.items.count < 4 {
                self.items.append(content)
            }
        }
        
        func take() -> TextureStorage.Content? {
            self.lock.lock()
            defer {
                self.lock.unlock()
            }
            if self.items.isEmpty {
                return nil
            }
            return self.items.removeLast()
        }
    }
    
    fileprivate final class TextureStorage {
        final class Content {
            #if !targetEnvironment(simulator)
            let buffer: MTLBuffer
            #endif
            
            let width: Int
            let height: Int
            let bytesPerRow: Int
            let texture: MTLTexture
            
            init?(device: MTLDevice, width: Int, height: Int) {
                if #available(iOS 12.0, *) {
                    let bytesPerPixel = 4
                    let pixelRowAlignment = device.minimumLinearTextureAlignment(for: .bgra8Unorm)
                    let bytesPerRow = alignUp(size: width * bytesPerPixel, align: pixelRowAlignment)
                    
                    self.width = width
                    self.height = height
                    self.bytesPerRow = bytesPerRow
                    
                    #if targetEnvironment(simulator)
                    let textureDescriptor = MTLTextureDescriptor()
                    textureDescriptor.textureType = .type2D
                    textureDescriptor.pixelFormat = .bgra8Unorm
                    textureDescriptor.width = width
                    textureDescriptor.height = height
                    textureDescriptor.usage = [.renderTarget]
                    textureDescriptor.storageMode = .shared
                    
                    guard let texture = device.makeTexture(descriptor: textureDescriptor) else {
                        return nil
                    }
                    #else
                    guard let buffer = device.makeBuffer(length: bytesPerRow * height, options: MTLResourceOptions.storageModeShared) else {
                        return nil
                    }
                    self.buffer = buffer
                    
                    let textureDescriptor = MTLTextureDescriptor()
                    textureDescriptor.textureType = .type2D
                    textureDescriptor.pixelFormat = .bgra8Unorm
                    textureDescriptor.width = width
                    textureDescriptor.height = height
                    textureDescriptor.usage = [.renderTarget]
                    textureDescriptor.storageMode = buffer.storageMode
                    
                    guard let texture = buffer.makeTexture(descriptor: textureDescriptor, offset: 0, bytesPerRow: bytesPerRow) else {
                        return nil
                    }
                    #endif
                    
                    self.texture = texture
                } else {
                    return nil
                }
            }
        }
        
        private weak var pool: TextureStoragePool?
        let content: Content
        private var isInvalidated: Bool = false
        
        init(pool: TextureStoragePool, content: Content) {
            self.pool = pool
            self.content = content
        }
        
        deinit {
            if !self.isInvalidated {
                self.pool?.recycle(content: self.content)
            }
        }
        
        func createCGImage() -> CGImage? {
            if self.isInvalidated {
                return nil
            }
            self.isInvalidated = true
            
            #if targetEnvironment(simulator)
            guard let data = NSMutableData(capacity: self.content.bytesPerRow * self.content.height) else {
                return nil
            }
            data.length = self.content.bytesPerRow * self.content.height
            self.content.texture.getBytes(data.mutableBytes, bytesPerRow: self.content.bytesPerRow, bytesPerImage: self.content.bytesPerRow * self.content.height, from: MTLRegion(origin: MTLOrigin(), size: MTLSize(width: self.content.width, height: self.content.height, depth: 1)), mipmapLevel: 0, slice: 0)
            
            guard let dataProvider = CGDataProvider(data: data as CFData) else {
                return nil
            }
            #else
            let content = self.content
            let pool = self.pool
            guard let dataProvider = CGDataProvider(data: Data(bytesNoCopy: self.content.buffer.contents(), count: self.content.buffer.length, deallocator: .custom { [weak pool] _, _ in
                guard let pool = pool else {
                    return
                }
                pool.recycle(content: content)
            }) as CFData) else {
                return nil
            }
            #endif

            guard let image = CGImage(
                width: Int(self.content.width),
                height: Int(self.content.height),
                bitsPerComponent: 8,
                bitsPerPixel: 8 * 4,
                bytesPerRow: self.content.bytesPerRow,
                space: DeviceGraphicsContextSettings.shared.colorSpace,
                bitmapInfo: DeviceGraphicsContextSettings.shared.transparentBitmapInfo,
                provider: dataProvider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            ) else {
                return nil
            }
            
            return image
        }
    }
    
    public final class Drawable {
        private weak var renderer: Renderer?
        fileprivate let textureStorage: TextureStorage
        public var texture: MTLTexture {
            return self.textureStorage.content.texture
        }
        
        fileprivate init(renderer: Renderer, textureStorage: TextureStorage) {
            self.renderer = renderer
            self.textureStorage = textureStorage
        }
        
        public func present(completion: @escaping () -> Void) {
            self.renderer?.present(drawable: self)
            completion()
        }
    }
    
    public final class Renderer {
        public var device: MTLDevice?
        private var storagePool: TextureStoragePool?
        
        public var imageUpdated: ((CGImage?) -> Void)?
        
        public var drawableSize: CGSize = CGSize() {
            didSet {
                if self.drawableSize != oldValue {
                    if !self.drawableSize.width.isZero && !self.drawableSize.height.isZero {
                        self.storagePool = TextureStoragePool(width: Int(self.drawableSize.width), height: Int(self.drawableSize.height))
                    } else {
                        self.storagePool = nil
                    }
                }
            }
        }
        
        public func nextDrawable() -> Drawable? {
            guard let device = self.device else {
                return nil
            }
            guard let storagePool = self.storagePool else {
                return nil
            }

            if let content = storagePool.take() {
                return Drawable(renderer: self, textureStorage: TextureStorage(pool: storagePool, content: content))
            } else {
                guard let content = TextureStorage.Content(device: device, width: storagePool.width, height: storagePool.height) else {
                    return nil
                }
                return Drawable(renderer: self, textureStorage: TextureStorage(pool: storagePool, content: content))
            }
        }
        
        fileprivate func present(drawable: Drawable) {
            if let imageUpdated = self.imageUpdated {
                imageUpdated(drawable.textureStorage.createCGImage())
            }
        }
    }
    
    public let renderer = Renderer()
    
    private let surfaceLock = NSLock()
    private var surfacePool: MetalSurfacePool?
    private var surfacePoolUnavailable = false
    
    /// The IOSurface pool for frames of `width` x `height`, made on first use and again when the size changes.
    /// Thread-safe. Nil when surfaces cannot be made here (no device, or the system refuses): draw through
    /// `renderer.nextDrawable()` instead.
    public func surfacePool(width: Int, height: Int) -> MetalSurfacePool? {
        self.surfaceLock.lock()
        defer {
            self.surfaceLock.unlock()
        }
        if self.surfacePoolUnavailable {
            return nil
        }
        if let pool = self.surfacePool, pool.width == width, pool.height == height {
            return pool
        }
        guard let device = self.renderer.device, let pool = MetalSurfacePool(device: device, width: width, height: height, colorSpace: DeviceGraphicsContextSettings.shared.colorSpace) else {
            return nil
        }
        // One frame decides whether surfaces work here at all; later sizes are not probed again.
        if self.surfacePool == nil {
            guard let probe = pool.take() else {
                self.surfacePoolUnavailable = true
                return nil
            }
            pool.discard(probe)
        }
        self.surfacePool = pool
        return pool
    }
    
    /// The sticker paused or left the screen: surfaces that are not shown are given back (`MetalSurfacePool.trim`).
    public func trimSurfaces() {
        self.surfaceLock.lock()
        let pool = self.surfacePool
        self.surfaceLock.unlock()
        pool?.trim()
    }
    
    /// `render(in:)` (the snapshot of a deleted message that turns to dust, a share image) draws a layer's `contents` itself,
    /// in the process, and may draw nothing for an IOSurface, as a CGImage never did: while it renders, the layer's contents
    /// are a copy of the surface it shows, put back in the same transaction.
    /// The swap changes the model layer, so it is made on the main thread only (where the display link's `present` writes the
    /// contents too); off it the layer draws as it is.
    override open func render(in ctx: CGContext) {
        guard Thread.isMainThread else {
            super.render(in: ctx)
            return
        }
        let contents = self.contents
        guard let contents, CFGetTypeID(contents as CFTypeRef) == IOSurfaceGetTypeID(), let image = self.currentFrameImage() else {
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
    
    private var presentationOrder = FramePresentationOrder()
    
    /// Main thread: shows `surface` (rendered into by a completed command buffer) as the layer's contents.
    public func present(surface: MetalSurfacePool.Surface, from pool: MetalSurfacePool) {
        pool.didPresent(surface)
        self.contents = surface.ioSurface
    }
    
    /// Main thread: as `present(surface:from:)`, unless a frame made later was already shown (batches can complete
    /// in another order than they were made in): then `surface` is given back unshown. Returns whether it was shown.
    @discardableResult
    public func present(surface: MetalSurfacePool.Surface, from pool: MetalSurfacePool, sequence: UInt64) -> Bool {
        if !self.presentationOrder.accept(sequence: sequence) {
            pool.discard(surface)
            return false
        }
        self.present(surface: surface, from: pool)
        return true
    }
    
    /// A CGImage copy of what the layer shows: the surface path keeps no CGImage in `contents`.
    public func currentFrameImage() -> CGImage? {
        self.surfaceLock.lock()
        let pool = self.surfacePool
        self.surfaceLock.unlock()
        if let contents = self.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
            return unsafeDowncast(contents as AnyObject, to: CGImage.self)
        }
        return pool?.snapshotImage()
    }
    
    override public init() {
        super.init()
        
        self.renderer.imageUpdated = { [weak self] image in
            guard let self else {
                return
            }
            self.surfaceLock.lock()
            let pool = self.surfacePool
            self.surfaceLock.unlock()
            pool?.didStopDisplaying()
            self.contents = image
        }
    }
    
    override public init(layer: Any) {
        preconditionFailure()
    }
    
    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override open func action(forKey event: String) -> CAAction? {
        return nullAction
    }
}

open class MetalImageView: UIView {
    public static override var layerClass: AnyClass {
        return MetalImageLayer.self
    }
}

/// The sequence numbers of the frames a layer showed: a frame older than the last one shown is not shown.
public struct FramePresentationOrder {
    private var last: UInt64 = 0
    
    public init() {
    }
    
    public mutating func accept(sequence: UInt64) -> Bool {
        if sequence <= self.last {
            return false
        }
        self.last = sequence
        return true
    }
}
