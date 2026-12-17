import Foundation
import UIKit
import Metal
import simd
import MetalImageView

/// One frame for the surface path.
public enum CompressedFrameInput {
    /// A frame of the Metal DCT cache.
    case idct(Data)
    /// BGRA rows. `multiplyAlpha`: not premultiplied (decoded video).
    case rgb(width: Int, height: Int, bytesPerRow: Int, data: Data, multiplyAlpha: Bool)
    /// A frame of the CPU YUVA caches.
    case yuva(width: Int, height: Int, data: Data)
}

public enum CompressedFrameBatchResult {
    /// Surfaces cannot be used for this layer (or the frame cannot be set up): nothing was done, use `renderIdct`,
    /// `renderRgb` or `renderYuva`.
    case unavailable
    /// The frame was taken: `completion` runs on the main thread once it is presented, or dropped.
    case taken
}

/// The frames of one clock tick, encoded into one command buffer and presented with one main-thread hop.
final class SurfaceFrameBatcher {
    enum Kind {
        case idct(coefficients: TextureSet, output: TextureSet, int16: Bool)
        case rgb(texture: Texture, multiplyAlpha: Bool)
        case yuva(textures: TextureSet)
    }
    
    struct Entry {
        let renderer: CompressedImageRenderer
        let layer: MetalImageLayer
        let pool: MetalSurfacePool
        let surface: MetalSurfacePool.Surface
        let kind: Kind
        let release: () -> Void
        let completion: () -> Void
        /// Given when the frame joins a batch, in the order the frames were made (see FrameBatchQueue).
        var sequence: UInt64 = 0
        
        func withSequence(_ sequence: UInt64) -> Entry {
            var copy = self
            copy.sequence = sequence
            return copy
        }
    }
    
    static let shared = SurfaceFrameBatcher()
    
    private let queue = FrameBatchQueue<Entry>(key: { ObjectIdentifier($0.renderer) })
    
    /// True when `entry` opened a batch: its adder must make sure `flush` runs after the tick's other frames.
    func add(_ entry: Entry) -> (opened: Bool, flushed: [Entry]) {
        let added = self.queue.add(entry)
        return (added.opened, SurfaceFrameBatcher.sequenced(added.flushed))
    }
    
    func takeOpen() -> [Entry] {
        return SurfaceFrameBatcher.sequenced(self.queue.takeOpen())
    }
    
    private static func sequenced(_ entries: [(item: Entry, sequence: UInt64)]) -> [Entry] {
        return entries.map { $0.item.withSequence($0.sequence) }
    }
    
    /// Encodes `entries` into one command buffer and commits it. Any thread.
    static func commit(_ entries: [Entry]) {
        guard let first = entries.first else {
            return
        }
        let shared = first.renderer.shared
        
        func failAll() {
            MetalPathCounters.shared.recordSurfaceCommandBuffer(frames: entries.count, failed: true)
            for entry in entries {
                entry.release()
                entry.pool.discard(entry.surface)
            }
            DispatchQueue.main.async {
                for entry in entries {
                    entry.completion()
                }
            }
        }
        
        guard let commandBuffer = first.renderer.commandQueue.makeCommandBuffer() else {
            failAll()
            return
        }
        commandBuffer.label = "StickerBatch"
        
        let hasIdct = entries.contains(where: { if case .idct = $0.kind { return true } else { return false } })
        if hasIdct {
            guard let computeEncoder = commandBuffer.makeComputeCommandEncoder() else {
                failAll()
                return
            }
            for entry in entries {
                guard case let .idct(coefficients, output, int16) = entry.kind else {
                    continue
                }
                computeEncoder.setComputePipelineState((int16 ? shared.computeIdctInt16PipelineState : nil) ?? shared.computeIdctPipelineState)
                for i in 0 ..< 4 {
                    computeEncoder.setTexture(coefficients.textures[i].texture, index: 0)
                    computeEncoder.setTexture(output.textures[i].texture, index: 1)
                    var colorPlane = Int32(clamping: i)
                    computeEncoder.setBytes(&colorPlane, length: 4, index: 2)
                    let threadgroupSize = MTLSize(width: 8, height: 8, depth: 1)
                    let threadgroupCount = MTLSize(width: (coefficients.textures[i].width + threadgroupSize.width - 1) / threadgroupSize.width, height: (coefficients.textures[i].height + threadgroupSize.height - 1) / threadgroupSize.height, depth: 1)
                    computeEncoder.dispatchThreadgroups(threadgroupCount, threadsPerThreadgroup: threadgroupSize)
                }
            }
            computeEncoder.endEncoding()
        }
        
        var drawn = [Bool](repeating: false, count: entries.count)
        for (index, entry) in entries.enumerated() {
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = entry.surface.texture
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].storeAction = .store
            descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
                continue
            }
            encoder.label = "StickerFrame"
            switch entry.kind {
            case let .idct(_, output, _):
                encoder.setRenderPipelineState(shared.renderIdctPipelineState)
                for i in 0 ..< 4 {
                    encoder.setFragmentTexture(output.textures[i].texture, index: i)
                }
            case let .rgb(texture, multiplyAlpha):
                encoder.setRenderPipelineState(shared.renderRgbPipelineState)
                encoder.setFragmentTexture(texture.texture, index: 0)
                var multiplyAlphaValue: UInt32 = multiplyAlpha ? 1 : 0
                encoder.setFragmentBytes(&multiplyAlphaValue, length: 4, index: 0)
            case let .yuva(textures):
                encoder.setRenderPipelineState(shared.renderYuvaPipelineState)
                encoder.setFragmentTexture(textures.textures[0].texture, index: 0)
                encoder.setFragmentTexture(textures.textures[1].texture, index: 1)
                encoder.setFragmentTexture(textures.textures[2].texture, index: 2)
                var alphaSize = simd_uint2(UInt32(clamping: textures.textures[0].texture.width), UInt32(clamping: textures.textures[0].texture.height))
                encoder.setFragmentBytes(&alphaSize, length: 8, index: 3)
            }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            encoder.endEncoding()
            drawn[index] = true
        }
        
        // Handed to the main block, which is what releases the layers there.
        var pending: [Entry]? = entries
        let drawnFlags = drawn
        commandBuffer.addCompletedHandler { commandBuffer in
            let succeeded = commandBuffer.status == .completed && commandBuffer.error == nil
            GPUTimeCounters.shared.record(.render, gpuSeconds: succeeded ? commandBuffer.gpuEndTime - commandBuffer.gpuStartTime : nil)
            let entries = pending ?? []
            pending = nil
            for entry in entries {
                entry.release()
            }
            MetalPathCounters.shared.recordSurfaceCommandBuffer(frames: entries.count, failed: !succeeded)
            DispatchQueue.main.async {
                autoreleasepool {
                    for (index, entry) in entries.enumerated() {
                        if succeeded && drawnFlags[index] {
                            entry.layer.present(surface: entry.surface, from: entry.pool, sequence: entry.sequence)
                        } else {
                            entry.pool.discard(entry.surface)
                        }
                        entry.completion()
                    }
                }
            }
        }
        commandBuffer.commit()
    }
    
    /// Commits what the tick gathered.
    func flush() {
        SurfaceFrameBatcher.commit(self.takeOpen())
    }
}

extension CompressedImageRenderer {
    /// Draws a frame through the surface path: its textures are filled and its passes encoded on the calling
    /// thread (not the main thread), together with the other frames of the same tick, and a single main-thread hop
    /// presents them all. Any thread, but one at a time per renderer.
    ///
    /// `scheduleFlush` is called when this frame opened a batch: it must run its argument on the calling queue
    /// after the tick's other frames were added, never inline (`queue.justDispatch` from inside the tick's work does
    /// that; `Queue.async` runs the block at once when already on the queue, which makes every batch one frame). Frames added by other threads meanwhile join the batch.
    public func renderBatched(layer: MetalImageLayer, input: CompressedFrameInput, scheduleFlush: (@escaping () -> Void) -> Void, completion: @escaping () -> Void) -> CompressedFrameBatchResult {
        let width: Int
        let height: Int
        let int16 = self.usesInt16Coefficients
        var idctLayout: CompressedImageLayout?
        switch input {
        case let .idct(data):
            guard let layout = CompressedImageLayout(data: data) else {
                // Not a frame of this format: drawn as nothing, as the legacy path does.
                DispatchQueue.main.async(execute: completion)
                return .taken
            }
            idctLayout = layout
            width = layout.width
            height = layout.height
        case let .rgb(rgbWidth, rgbHeight, bytesPerRow, data, _):
            guard rgbWidth > 0, rgbHeight > 0, bytesPerRow >= rgbWidth * 4, data.count >= bytesPerRow * rgbHeight else {
                DispatchQueue.main.async(execute: completion)
                return .taken
            }
            width = rgbWidth
            height = rgbHeight
        case let .yuva(yuvaWidth, yuvaHeight, data):
            guard YuvaFrameLayout(width: yuvaWidth, height: yuvaHeight, dataCount: data.count) != nil else {
                return .unavailable
            }
            width = yuvaWidth
            height = yuvaHeight
        }
        
        guard let pool = layer.surfacePool(width: width, height: height) else {
            MetalPathCounters.shared.recordSurfacePoolFallback()
            return .unavailable
        }
        
        let kind: SurfaceFrameBatcher.Kind
        let release: () -> Void
        let device = self.sharedContext.device
        switch input {
        case .idct:
            guard let layout = idctLayout else {
                return .unavailable
            }
            let texturePool = int16 ? self.compressedInt16TexturePool : self.compressedTexturePool
            guard let coefficients = self.uploadIdctTextures(layout: layout, int16: int16) else {
                MetalPathCounters.shared.recordDroppedInFlight()
                DispatchQueue.main.async(execute: completion)
                return .taken
            }
            guard let output = self.idctOutputTextures(width: coefficients.width, height: coefficients.height) else {
                texturePool.put(coefficients)
                return .unavailable
            }
            kind = .idct(coefficients: coefficients, output: output, int16: int16)
            release = {
                texturePool.put(coefficients)
            }
        case let .rgb(rgbWidth, rgbHeight, bytesPerRow, data, multiplyAlpha):
            guard let texture = self.rgbTexturePool.take(isReusable: { $0.width == rgbWidth && $0.height == rgbHeight }, make: {
                return Texture(device: device, width: rgbWidth, height: rgbHeight, pixelFormat: .bgra8Unorm, usage: .shaderRead, isShared: true)
            }) else {
                MetalPathCounters.shared.recordDroppedInFlight()
                DispatchQueue.main.async(execute: completion)
                return .taken
            }
            data.withUnsafeBytes { bytes in
                guard let baseAddress = bytes.baseAddress else {
                    return
                }
                CompressedImageRenderer.upload(baseAddress, rowLength: rgbWidth * 4, height: rgbHeight, bytesPerRow: bytesPerRow, to: texture)
            }
            kind = .rgb(texture: texture, multiplyAlpha: multiplyAlpha)
            let texturePool = self.rgbTexturePool
            release = {
                texturePool.put(texture)
            }
        case let .yuva(yuvaWidth, yuvaHeight, data):
            guard let textures = self.uploadYuvaTextures(width: yuvaWidth, height: yuvaHeight, data: data) else {
                MetalPathCounters.shared.recordDroppedInFlight()
                DispatchQueue.main.async(execute: completion)
                return .taken
            }
            kind = .yuva(textures: textures)
            let texturePool = self.yuvaTexturePool
            release = {
                texturePool.put(textures)
            }
        }
        
        guard let surface = pool.take() else {
            // Every surface is on screen or in flight: the frame is dropped (the next tick draws a newer one).
            MetalPathCounters.shared.recordDroppedNoSurface()
            release()
            DispatchQueue.main.async(execute: completion)
            return .taken
        }
        
        let added = SurfaceFrameBatcher.shared.add(SurfaceFrameBatcher.Entry(renderer: self, layer: layer, pool: pool, surface: surface, kind: kind, release: release, completion: completion))
        if !added.flushed.isEmpty {
            SurfaceFrameBatcher.commit(added.flushed)
        }
        if added.opened {
            scheduleFlush({
                SurfaceFrameBatcher.shared.flush()
            })
        }
        return .taken
    }
    
    /// Commits the frames gathered so far. For callers that do not use `scheduleFlush`'s queue ordering.
    public static func flushBatchedFrames() {
        SurfaceFrameBatcher.shared.flush()
    }
}
