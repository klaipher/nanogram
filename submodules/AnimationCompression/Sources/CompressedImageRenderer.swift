import Foundation
import UIKit
import Metal
import MetalKit
import simd
import DctHuffman
import MetalImageView

private struct Vertex {
    var position: vector_float2
    var textureCoordinate: vector_float2
}

public final class CompressedImageRenderer {
    final class Shared {
        static let sharedIfAvailable: Shared? = AnimationCompressor.SharedContext.sharedIfAvailable.flatMap(Shared.init(sharedContext:))
        static var shared: Shared {
            return Shared.sharedIfAvailable!
        }
        
        let sharedContext: AnimationCompressor.SharedContext
        
        let computeIdctPipelineState: MTLComputePipelineState
        /// Reads Int16 coefficient planes; nil when the library lacks the kernel, which keeps Float32 planes.
        let computeIdctInt16PipelineState: MTLComputePipelineState?
        let renderIdctPipelineState: MTLRenderPipelineState
        let renderRgbPipelineState: MTLRenderPipelineState
        let renderYuvaPipelineState: MTLRenderPipelineState
        
        init?(sharedContext: AnimationCompressor.SharedContext) {
            self.sharedContext = sharedContext
            
            guard let idctFunction = self.sharedContext.defaultLibrary.makeFunction(name: "idctKernel") else {
                return nil
            }
            
            guard let computeIdctPipelineState = try? self.sharedContext.device.makeComputePipelineState(function: idctFunction) else {
                return nil
            }
            self.computeIdctPipelineState = computeIdctPipelineState
            if let int16Function = self.sharedContext.defaultLibrary.makeFunction(name: "idctKernelInt16") {
                self.computeIdctInt16PipelineState = try? self.sharedContext.device.makeComputePipelineState(function: int16Function)
            } else {
                self.computeIdctInt16PipelineState = nil
            }
            
            guard let vertexShader = self.sharedContext.defaultLibrary.makeFunction(name: "vertexShader") else {
                return nil
            }
            guard let samplingIdctShader = self.sharedContext.defaultLibrary.makeFunction(name: "samplingIdctShader") else {
                return nil
            }
            guard let samplingRgbShader = self.sharedContext.defaultLibrary.makeFunction(name: "samplingRgbShader") else {
                return nil
            }
            guard let samplingYuvaShader = self.sharedContext.defaultLibrary.makeFunction(name: "samplingYuvaShader") else {
                return nil
            }
            
            let idctPipelineStateDescriptor = MTLRenderPipelineDescriptor()
            idctPipelineStateDescriptor.label = "Render IDCT Pipeline"
            idctPipelineStateDescriptor.vertexFunction = vertexShader
            idctPipelineStateDescriptor.fragmentFunction = samplingIdctShader
            idctPipelineStateDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            
            guard let renderIdctPipelineState = try? self.sharedContext.device.makeRenderPipelineState(descriptor: idctPipelineStateDescriptor) else {
                return nil
            }
            self.renderIdctPipelineState = renderIdctPipelineState
            
            let rgbPipelineStateDescriptor = MTLRenderPipelineDescriptor()
            rgbPipelineStateDescriptor.label = "Render RGB Pipeline"
            rgbPipelineStateDescriptor.vertexFunction = vertexShader
            rgbPipelineStateDescriptor.fragmentFunction = samplingRgbShader
            rgbPipelineStateDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            
            guard let renderRgbPipelineState = try? self.sharedContext.device.makeRenderPipelineState(descriptor: rgbPipelineStateDescriptor) else {
                return nil
            }
            self.renderRgbPipelineState = renderRgbPipelineState
            
            let yuvaPipelineStateDescriptor = MTLRenderPipelineDescriptor()
            yuvaPipelineStateDescriptor.label = "Render YUVA Pipeline"
            yuvaPipelineStateDescriptor.vertexFunction = vertexShader
            yuvaPipelineStateDescriptor.fragmentFunction = samplingYuvaShader
            yuvaPipelineStateDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            
            guard let renderYuvaPipelineState = try? self.sharedContext.device.makeRenderPipelineState(descriptor: yuvaPipelineStateDescriptor) else {
                return nil
            }
            self.renderYuvaPipelineState = renderYuvaPipelineState
        }
    }
    
    /// Upload textures a frame owns from the moment the CPU writes them until its command buffer
    /// completes. Frames are rendered without waiting for the previous one, so a single texture was
    /// rewritten (on a global queue, by several frames at once) while the GPU still read it.
    final class UploadPool<T: AnyObject> {
        private let lock = NSLock()
        private var free: [T] = []
        private var inFlight = 0
        private let limit: Int
        
        init(limit: Int) {
            self.limit = limit
        }
        
        /// Nil when `limit` frames are already in flight or a texture cannot be made: the frame is dropped.
        func take(isReusable: (T) -> Bool, make: () -> T?) -> T? {
            self.lock.lock()
            if self.inFlight >= self.limit {
                self.lock.unlock()
                return nil
            }
            self.free.removeAll(where: { !isReusable($0) })
            let reused = self.free.popLast()
            self.inFlight += 1
            self.lock.unlock()
            
            if let reused {
                return reused
            }
            if let made = make() {
                return made
            }
            self.lock.lock()
            self.inFlight -= 1
            self.lock.unlock()
            return nil
        }
        
        func put(_ item: T) {
            self.lock.lock()
            self.inFlight -= 1
            self.free.append(item)
            self.lock.unlock()
        }
        
        func removeFree() {
            self.lock.lock()
            self.free.removeAll()
            self.lock.unlock()
        }
    }
    
    private static let maxFramesInFlight = 3
    
    let sharedContext: AnimationCompressor.SharedContext
    let shared: Shared
    
    let compressedTexturePool = UploadPool<TextureSet>(limit: CompressedImageRenderer.maxFramesInFlight)
    let compressedInt16TexturePool = UploadPool<TextureSet>(limit: CompressedImageRenderer.maxFramesInFlight)
    let rgbTexturePool = UploadPool<Texture>(limit: CompressedImageRenderer.maxFramesInFlight)
    let yuvaTexturePool = UploadPool<TextureSet>(limit: CompressedImageRenderer.maxFramesInFlight)
    
    // Written by the IDCT kernel and read by the render pass of the same command buffer; command
    // buffers of one queue are ordered, so frames can share it. Main queue on the legacy path; the
    // batch's encoding (any one thread at a time per renderer) on the surface path: `outputLock`.
    private var outputTextures: TextureSet?
    private let outputLock = NSLock()
    
    let commandQueue: MTLCommandQueue
    
    // CPU-side decoding and uploads, one frame at a time.
    private let uploadQueue = DispatchQueue(label: "org.telegram.CompressedImageRenderer.upload", qos: .userInitiated)
    
    /// Sets up the Metal device, the shader library and the render pipelines every renderer shares,
    /// once per process. Thread-safe; returns false where Metal is unavailable. The first renderer
    /// otherwise does this on the main thread.
    @discardableResult
    public static func prewarmSharedPipelines() -> Bool {
        return Shared.sharedIfAvailable != nil
    }
    
    /// `MetalPathOptions.useSurfaceOutput` as it was when this renderer was made: a layer draws through one path
    /// for good (switching in the middle would mix main-thread CGImages with surfaces on one layer).
    public let usesSurfaceOutput: Bool
    private let latchedInt16Coefficients: Bool
    
    public init?(sharedContext: AnimationCompressor.SharedContext) {
        self.sharedContext = sharedContext
        self.shared = Shared.shared
        self.usesSurfaceOutput = MetalPathOptions.useSurfaceOutput
        self.latchedInt16Coefficients = MetalPathOptions.useInt16Coefficients
        self.commandQueue = sharedContext.renderCommandQueue
    }
    
    // Main queue only: MetalImageLayer's renderer is not thread-safe.
    private func getNextDrawable(layer: MetalImageLayer, drawableSize: CGSize) -> MetalImageLayer.Drawable? {
        layer.renderer.drawableSize = drawableSize
        return layer.renderer.nextDrawable()
    }
    
    /// Writes `source` (rows of `rowLength` bytes, `bytesPerRow` apart) into `texture`.
    static func upload(_ source: UnsafeRawPointer, rowLength: Int, height: Int, bytesPerRow: Int, to texture: Texture) {
        if let directBuffer = texture.directBuffer {
            let destination = directBuffer.buffer.contents()
            if directBuffer.bytesPerRow == bytesPerRow {
                memcpy(destination, source, bytesPerRow * height)
            } else {
                for y in 0 ..< height {
                    memcpy(destination.advanced(by: y * directBuffer.bytesPerRow), source.advanced(by: y * bytesPerRow), rowLength)
                }
            }
        } else {
            let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: texture.width, height: texture.height, depth: 1))
            texture.texture.replace(region: region, mipmapLevel: 0, withBytes: source, bytesPerRow: bytesPerRow)
        }
    }
    
    /// Huffman-decodes a plane into its coefficient texture.
    static func upload(plane: CompressedImageLayout.Plane, to texture: Texture, int16: Bool = false) {
        // Sizes come from a validated CompressedImageLayout: at most 4096 pixels wide.
        let width = Int32(clamping: plane.width)
        let height = Int32(clamping: plane.height)
        if int16 {
            if let directBuffer = texture.directBuffer, directBuffer.bytesPerRow % 2 == 0 {
                readDCTBlocksInt16(width, height, plane.data, directBuffer.buffer.contents().assumingMemoryBound(to: Int16.self), Int32(clamping: directBuffer.bytesPerRow / 2))
            } else {
                let bytesPerRow = plane.width * 2
                var coefficients = Data(count: bytesPerRow * plane.height)
                coefficients.withUnsafeMutableBytes { bytes in
                    guard let baseAddress = bytes.baseAddress else {
                        return
                    }
                    readDCTBlocksInt16(width, height, plane.data, baseAddress.assumingMemoryBound(to: Int16.self), Int32(clamping: plane.width))
                    let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: plane.width, height: plane.height, depth: 1))
                    texture.texture.replace(region: region, mipmapLevel: 0, withBytes: baseAddress, bytesPerRow: bytesPerRow)
                }
            }
            return
        }
        if let directBuffer = texture.directBuffer, directBuffer.bytesPerRow % 4 == 0 {
            readDCTBlocks(width, height, plane.data, directBuffer.buffer.contents().assumingMemoryBound(to: Float32.self), Int32(clamping: directBuffer.bytesPerRow / 4))
        } else {
            var coefficients = Data(count: plane.bytesPerRow * plane.height)
            coefficients.withUnsafeMutableBytes { bytes in
                guard let baseAddress = bytes.baseAddress else {
                    return
                }
                readDCTBlocks(width, height, plane.data, baseAddress.assumingMemoryBound(to: Float32.self), Int32(clamping: plane.bytesPerRow / 4))
                let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: plane.width, height: plane.height, depth: 1))
                texture.texture.replace(region: region, mipmapLevel: 0, withBytes: baseAddress, bytesPerRow: plane.bytesPerRow)
            }
        }
    }
    
    func uploadIdctTextures(layout: CompressedImageLayout, int16: Bool = false) -> TextureSet? {
        let device = self.sharedContext.device
        let coefficientFormat: MTLPixelFormat = int16 ? .r16Sint : .r32Float
        guard let compressedTextures = (int16 ? self.compressedInt16TexturePool : self.compressedTexturePool).take(isReusable: { $0.width == layout.width && $0.height == layout.height }, make: {
            return TextureSet(
                device: device,
                width: layout.width,
                height: layout.height,
                descriptions: [
                    TextureSet.Description(
                        fractionWidth: 1, fractionHeight: 1,
                        pixelFormat: coefficientFormat
                    ),
                    TextureSet.Description(
                        fractionWidth: 2, fractionHeight: 2,
                        pixelFormat: coefficientFormat
                    ),
                    TextureSet.Description(
                        fractionWidth: 2, fractionHeight: 2,
                        pixelFormat: coefficientFormat
                    ),
                    TextureSet.Description(
                        fractionWidth: 1, fractionHeight: 1,
                        pixelFormat: coefficientFormat
                    )
                ],
                usage: .shaderRead,
                isShared: true
            )
        }) else {
            return nil
        }
        
        for i in 0 ..< 4 {
            CompressedImageRenderer.upload(plane: layout.planes[i], to: compressedTextures.textures[i], int16: int16)
        }
        return compressedTextures
    }
    
    public func renderIdct(layer: MetalImageLayer, compressedImage: AnimationCompressor.CompressedImageData, completion: @escaping () -> Void) {
        let int16 = self.usesInt16Coefficients
        MetalPathCounters.shared.recordLegacyFrame()
        self.uploadQueue.async {
            // A frame read from the cache file: its sizes decide what is written where, so a frame
            // that does not describe whole blocks of this format is not drawn.
            guard let layout = CompressedImageLayout(data: compressedImage.data), let compressedTextures = self.uploadIdctTextures(layout: layout, int16: int16) else {
                MetalPathCounters.shared.recordDroppedInFlight()
                DispatchQueue.main.async {
                    completion()
                }
                return
            }
            
            DispatchQueue.main.async {
                self.encodeIdct(layer: layer, compressedTextures: compressedTextures, int16: int16, completion: completion)
            }
        }
    }
    
    /// Int16 coefficient planes are on and the library has their kernel.
    var usesInt16Coefficients: Bool {
        return self.latchedInt16Coefficients && self.shared.computeIdctInt16PipelineState != nil
    }
    
    /// The IDCT output planes (R8, written by the kernel, read by the render pass), made on first use.
    func idctOutputTextures(width: Int, height: Int) -> TextureSet? {
        self.outputLock.lock()
        defer {
            self.outputLock.unlock()
        }
        if let current = self.outputTextures, current.width == width, current.height == height {
            return current
        }
        guard let textures = TextureSet(
            device: self.sharedContext.device,
            width: width,
            height: height,
            descriptions: [
                TextureSet.Description(fractionWidth: 1, fractionHeight: 1, pixelFormat: .r8Unorm),
                TextureSet.Description(fractionWidth: 2, fractionHeight: 2, pixelFormat: .r8Unorm),
                TextureSet.Description(fractionWidth: 2, fractionHeight: 2, pixelFormat: .r8Unorm),
                TextureSet.Description(fractionWidth: 1, fractionHeight: 1, pixelFormat: .r8Unorm)
            ],
            usage: [.shaderRead, .shaderWrite],
            isShared: false
        ) else {
            return nil
        }
        self.outputTextures = textures
        return textures
    }
    
    private func encodeIdct(layer: MetalImageLayer, compressedTextures: TextureSet, int16: Bool, completion: @escaping () -> Void) {
        let compressedTexturePool = int16 ? self.compressedInt16TexturePool : self.compressedTexturePool
        let fail = {
            compressedTexturePool.put(compressedTextures)
            completion()
        }
        
        guard let outputTextures = self.idctOutputTextures(width: compressedTextures.width, height: compressedTextures.height) else {
            fail()
            return
        }
        
        let drawableSize = CGSize(width: CGFloat(outputTextures.textures[0].width), height: CGFloat(outputTextures.textures[0].height))
        guard let drawable = self.getNextDrawable(layer: layer, drawableSize: drawableSize) else {
            fail()
            return
        }
        
        guard let commandBuffer = self.commandQueue.makeCommandBuffer() else {
            fail()
            return
        }
        commandBuffer.label = "MyCommand"
        
        guard let computeEncoder = commandBuffer.makeComputeCommandEncoder() else {
            fail()
            return
        }
        
        computeEncoder.setComputePipelineState((int16 ? self.shared.computeIdctInt16PipelineState : nil) ?? self.shared.computeIdctPipelineState)
        
        for i in 0 ..< 4 {
            computeEncoder.setTexture(compressedTextures.textures[i].texture, index: 0)
            computeEncoder.setTexture(outputTextures.textures[i].texture, index: 1)
            
            var colorPlaneInt32 = Int32(clamping: i)
            computeEncoder.setBytes(&colorPlaneInt32, length: 4, index: 2)
            
            let threadgroupSize = MTLSize(width: 8, height: 8, depth: 1)
            let threadgroupCount = MTLSize(width: (compressedTextures.textures[i].width + threadgroupSize.width - 1) / threadgroupSize.width, height: (compressedTextures.textures[i].height + threadgroupSize.height - 1) / threadgroupSize.height, depth: 1)
            
            computeEncoder.dispatchThreadgroups(threadgroupCount, threadsPerThreadgroup: threadgroupSize)
        }
        
        computeEncoder.endEncoding()
        
        let renderPassDescriptor = MTLRenderPassDescriptor()
        renderPassDescriptor.colorAttachments[0].texture = drawable.texture
        renderPassDescriptor.colorAttachments[0].loadAction = .clear
        renderPassDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        
        guard let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            // The compute pass is encoded: let it run before the textures are reused.
            commandBuffer.addCompletedHandler { _ in
                compressedTexturePool.put(compressedTextures)
            }
            commandBuffer.commit()
            completion()
            return
        }
        renderEncoder.label = "MyRenderEncoder"
        
        renderEncoder.setRenderPipelineState(self.shared.renderIdctPipelineState)
        
        for i in 0 ..< 4 {
            renderEncoder.setFragmentTexture(outputTextures.textures[i].texture, index: i)
        }
        
        renderEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        
        renderEncoder.endEncoding()
        
        self.commit(commandBuffer: commandBuffer, drawable: drawable, completion: completion, release: {
            compressedTexturePool.put(compressedTextures)
        })
    }
    
    /// Commits and presents the drawable once the GPU is done. `release` returns the frame's upload
    /// textures; a failed command buffer presents nothing.
    private func commit(commandBuffer: MTLCommandBuffer, drawable: MetalImageLayer.Drawable, completion: @escaping () -> Void, release: @escaping () -> Void) {
        MetalPathCounters.shared.recordLegacyCommit()
        var storedDrawable: MetalImageLayer.Drawable? = drawable
        commandBuffer.addCompletedHandler { commandBuffer in
            release()
            let succeeded = commandBuffer.status == .completed && commandBuffer.error == nil
            GPUTimeCounters.shared.record(.render, gpuSeconds: succeeded ? commandBuffer.gpuEndTime - commandBuffer.gpuStartTime : nil)
            DispatchQueue.main.async {
                autoreleasepool {
                    if succeeded, let drawable = storedDrawable {
                        drawable.present(completion: completion)
                    } else {
                        completion()
                    }
                    storedDrawable = nil
                }
            }
        }
        commandBuffer.commit()
    }
    
    /// Draws a BGRA frame. `multiplyAlpha`: the frame is not premultiplied (decoded video).
    public func renderRgb(layer: MetalImageLayer, width: Int, height: Int, bytesPerRow: Int, data: Data, multiplyAlpha: Bool, completion: @escaping () -> Void) {
        guard width > 0, height > 0, bytesPerRow >= width * 4, data.count >= bytesPerRow * height else {
            completion()
            return
        }
        
        MetalPathCounters.shared.recordLegacyFrame()
        let device = self.sharedContext.device
        guard let rgbTexture = self.rgbTexturePool.take(isReusable: { $0.width == width && $0.height == height }, make: {
            return Texture(device: device, width: width, height: height, pixelFormat: .bgra8Unorm, usage: .shaderRead, isShared: true)
        }) else {
            completion()
            return
        }
        let rgbTexturePool = self.rgbTexturePool
        let fail = {
            rgbTexturePool.put(rgbTexture)
            completion()
        }
        
        data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else {
                return
            }
            CompressedImageRenderer.upload(baseAddress, rowLength: width * 4, height: height, bytesPerRow: bytesPerRow, to: rgbTexture)
        }
        
        let drawableSize = CGSize(width: CGFloat(rgbTexture.width), height: CGFloat(rgbTexture.height))
        guard let drawable = self.getNextDrawable(layer: layer, drawableSize: drawableSize) else {
            fail()
            return
        }
        
        guard let commandBuffer = self.commandQueue.makeCommandBuffer() else {
            fail()
            return
        }
        commandBuffer.label = "MyCommand"

        let renderPassDescriptor = MTLRenderPassDescriptor()
        renderPassDescriptor.colorAttachments[0].texture = drawable.texture
        renderPassDescriptor.colorAttachments[0].loadAction = .clear
        renderPassDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        
        guard let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            fail()
            return
        }
        renderEncoder.label = "MyRenderEncoder"
        
        renderEncoder.setRenderPipelineState(self.shared.renderRgbPipelineState)
        renderEncoder.setFragmentTexture(rgbTexture.texture, index: 0)
        var multiplyAlphaValue: UInt32 = multiplyAlpha ? 1 : 0
        renderEncoder.setFragmentBytes(&multiplyAlphaValue, length: 4, index: 0)
        
        renderEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        
        renderEncoder.endEncoding()
        
        self.commit(commandBuffer: commandBuffer, drawable: drawable, completion: completion, release: {
            rgbTexturePool.put(rgbTexture)
        })
    }
    
    func uploadYuvaTextures(width: Int, height: Int, data: Data) -> TextureSet? {
        guard let layout = YuvaFrameLayout(width: width, height: height, dataCount: data.count) else {
            return nil
        }
        
        let device = self.sharedContext.device
        guard let yuvaTextures = self.yuvaTexturePool.take(isReusable: { $0.width == width && $0.height == height }, make: {
            return TextureSet(
                device: device,
                width: width,
                height: height,
                descriptions: [
                    TextureSet.Description(
                        fractionWidth: 1, fractionHeight: 1,
                        pixelFormat: .r8Unorm
                    ),
                    TextureSet.Description(
                        fractionWidth: 2, fractionHeight: 2,
                        pixelFormat: .rg8Unorm
                    ),
                    TextureSet.Description(
                        fractionWidth: 2, fractionHeight: 1,
                        pixelFormat: .r8Uint
                    )
                ],
                usage: .shaderRead,
                isShared: true
            )
        }) else {
            return nil
        }
        
        data.withUnsafeBytes { yuvaBuffer in
            guard let yuva = yuvaBuffer.baseAddress else {
                return
            }
            CompressedImageRenderer.upload(yuva.advanced(by: layout.lumaOffset), rowLength: width, height: height, bytesPerRow: layout.lumaBytesPerRow, to: yuvaTextures.textures[0])
            CompressedImageRenderer.upload(yuva.advanced(by: layout.chromaOffset), rowLength: width, height: height / 2, bytesPerRow: layout.chromaBytesPerRow, to: yuvaTextures.textures[1])
            CompressedImageRenderer.upload(yuva.advanced(by: layout.alphaOffset), rowLength: width / 2, height: height, bytesPerRow: layout.alphaBytesPerRow, to: yuvaTextures.textures[2])
        }
        return yuvaTextures
    }
    
    public func renderYuva(layer: MetalImageLayer, width: Int, height: Int, data: Data, completion: @escaping () -> Void) {
        MetalPathCounters.shared.recordLegacyFrame()
        self.uploadQueue.async {
            guard let yuvaTextures = self.uploadYuvaTextures(width: width, height: height, data: data) else {
                DispatchQueue.main.async {
                    completion()
                }
                return
            }
            
            DispatchQueue.main.async {
                self.encodeYuva(layer: layer, yuvaTextures: yuvaTextures, completion: completion)
            }
        }
    }
    
    private func encodeYuva(layer: MetalImageLayer, yuvaTextures: TextureSet, completion: @escaping () -> Void) {
        let yuvaTexturePool = self.yuvaTexturePool
        let fail = {
            yuvaTexturePool.put(yuvaTextures)
            completion()
        }
        
        let drawableSize = CGSize(width: CGFloat(yuvaTextures.width), height: CGFloat(yuvaTextures.height))
        guard let drawable = self.getNextDrawable(layer: layer, drawableSize: drawableSize) else {
            fail()
            return
        }
        
        guard let commandBuffer = self.commandQueue.makeCommandBuffer() else {
            fail()
            return
        }
        commandBuffer.label = "MyCommand"
        
        let renderPassDescriptor = MTLRenderPassDescriptor()
        renderPassDescriptor.colorAttachments[0].texture = drawable.texture
        renderPassDescriptor.colorAttachments[0].loadAction = .clear
        renderPassDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        
        guard let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            fail()
            return
        }
        renderEncoder.label = "MyRenderEncoder"
        
        renderEncoder.setRenderPipelineState(self.shared.renderYuvaPipelineState)
        renderEncoder.setFragmentTexture(yuvaTextures.textures[0].texture, index: 0)
        renderEncoder.setFragmentTexture(yuvaTextures.textures[1].texture, index: 1)
        renderEncoder.setFragmentTexture(yuvaTextures.textures[2].texture, index: 2)
        
        var alphaSize = simd_uint2(UInt32(clamping: yuvaTextures.textures[0].texture.width), UInt32(clamping: yuvaTextures.textures[0].texture.height))
        renderEncoder.setFragmentBytes(&alphaSize, length: 8, index: 3)
        
        renderEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        
        renderEncoder.endEncoding()
        
        self.commit(commandBuffer: commandBuffer, drawable: drawable, completion: completion, release: {
            yuvaTexturePool.put(yuvaTextures)
        })
    }
}
