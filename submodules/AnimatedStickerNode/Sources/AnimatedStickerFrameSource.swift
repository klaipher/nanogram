import Foundation
import Compression
import Display
import SwiftSignalKit
import MediaResources
import LottieBinding
import GZip
import ManagedFile
import DiskWriteAccounting
import AnimationCompression
import TelegramCore

private let sharedStoreQueue = Queue.concurrentDefaultQueue()

// The GPU time of the sticker encoder and renderer, logged at most once a minute. Installed on first use.
private let installGPUTimeReporter: Void = {
    GPUTimeCounters.shared.setReporter({ line in
        Logger.shared.log("AnimatedSticker", line)
    })
}()

public extension EmojiFitzModifier {
    var lottieFitzModifier: LottieFitzModifier {
        switch self {
        case .type12:
            return .type12
        case .type3:
            return .type3
        case .type4:
            return .type4
        case .type5:
            return .type5
        case .type6:
            return .type6
        }
    }
}

public protocol AnimatedStickerFrameSource: AnyObject {
    var frameRate: Int { get }
    var frameCount: Int { get }
    var frameIndex: Int { get }
    
    /// Whether `takeFrame(draw: false)` moves on without decoding anything, so a frame that is dropped costs nothing. False
    /// for sources whose frames depend on the one before (delta-coded caches, VP9): they decode every frame they pass.
    var skipsWithoutDecoding: Bool { get }
    
    func takeFrame(draw: Bool) -> AnimatedStickerFrame?
    /// Moves on by one frame that nobody shows, with whatever the decoder needs to stay in step: a source whose frames
    /// depend on the one before decodes it but does not copy the result out. When the frame turns out to be the loop's last
    /// (a source may only know at the end of its data, whatever its header says) it is returned, made for real, and the
    /// caller keeps it. Nil for any other frame.
    @discardableResult
    func passFrame() -> AnimatedStickerFrame?
    func skipToEnd()
    func skipToFrameIndex(_ index: Int)
}

extension AnimatedStickerFrameSource {
    public var skipsWithoutDecoding: Bool {
        return false
    }

    @discardableResult
    public func passFrame() -> AnimatedStickerFrame? {
        guard let frame = self.takeFrame(draw: true), frame.isLastFrame else {
            return nil
        }
        return frame
    }
}

final class AnimatedStickerFrameSourceWrapper {
    let value: AnimatedStickerFrameSource
    
    init(_ value: AnimatedStickerFrameSource) {
        self.value = value
    }
}


public final class AnimatedStickerCachedFrameSource: AnimatedStickerFrameSource {
    private let queue: Queue
    private var data: Data
    private var dataComplete: Bool
    private let notifyUpdated: () -> Void
    
    private var scratchBuffer: Data
    let width: Int
    let bytesPerRow: Int
    let height: Int
    public let frameRate: Int
    public let frameCount: Int
    public var frameIndex: Int
    private let initialOffset: Int
    private var offset: Int
    var decodeBuffer: Data
    var frameBuffer: Data
    
    public init?(queue: Queue, data: Data, complete: Bool, notifyUpdated: @escaping () -> Void) {
        self.queue = queue
        self.data = data
        self.dataComplete = complete
        self.notifyUpdated = notifyUpdated
        self.scratchBuffer = Data(count: compression_decode_scratch_buffer_size(COMPRESSION_LZFSE))
        
        var offset = 0
        var width = 0
        var height = 0
        var bytesPerRow = 0
        var frameRate = 0
        var frameCount = 0
        
        if !self.data.withUnsafeBytes({ buffer -> Bool in
            guard let bytes = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            var frameRateValue: Int32 = 0
            var frameCountValue: Int32 = 0
            var widthValue: Int32 = 0
            var heightValue: Int32 = 0
            var bytesPerRowValue: Int32 = 0
            memcpy(&frameRateValue, bytes.advanced(by: offset), 4)
            offset += 4
            memcpy(&frameCountValue, bytes.advanced(by: offset), 4)
            offset += 4
            memcpy(&widthValue, bytes.advanced(by: offset), 4)
            offset += 4
            memcpy(&heightValue, bytes.advanced(by: offset), 4)
            offset += 4
            memcpy(&bytesPerRowValue, bytes.advanced(by: offset), 4)
            offset += 4
            frameRate = Int(frameRateValue)
            frameCount = Int(frameCountValue)
            width = Int(widthValue)
            height = Int(heightValue)
            bytesPerRow = Int(bytesPerRowValue)
            
            return true
        }) {
            return nil
        }
        
        self.bytesPerRow = bytesPerRow
        
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.frameCount = frameCount
        
        self.frameIndex = 0
        self.initialOffset = offset
        self.offset = offset
        
        self.decodeBuffer = Data(count: self.bytesPerRow * height)
        self.frameBuffer = Data(count: self.bytesPerRow * height)
        let frameBufferLength = self.frameBuffer.count
        self.frameBuffer.withUnsafeMutableBytes { buffer -> Void in
            guard let bytes = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return
            }
            memset(bytes, 0, frameBufferLength)
        }
    }
    
    deinit {
        assert(self.queue.isCurrent())
    }
    
    public func takeFrame(draw: Bool) -> AnimatedStickerFrame? {
        return self.readFrame(draw: draw, makesOutput: draw)
    }

    /// Decodes the next frame into the running frame buffer (each frame is stored as the difference to the one before) and
    /// moves on, without copying the frame out: the decode is the same, the allocation and the copy of the whole frame are
    /// not made.
    @discardableResult
    public func passFrame() -> AnimatedStickerFrame? {
        guard let frame = self.readFrame(draw: true, makesOutput: false), frame.isLastFrame else {
            return nil
        }
        return frame
    }

    private func readFrame(draw: Bool, makesOutput: Bool) -> AnimatedStickerFrame? {
        var frameData: Data?
        var isLastFrame = false
        
        let dataLength = self.data.count
        let decodeBufferLength = self.decodeBuffer.count
        let frameBufferLength = self.frameBuffer.count
        
        let frameIndex = self.frameIndex
        
        self.data.withUnsafeBytes { buffer -> Void in
            guard let bytes = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return
            }

            if self.offset + 4 > dataLength {
                if self.dataComplete {
                    self.frameIndex = 0
                    self.offset = self.initialOffset
                    self.frameBuffer.withUnsafeMutableBytes { buffer -> Void in
                        guard let bytes = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                            return
                        }
                        memset(bytes, 0, frameBufferLength)
                    }
                }
                return
            }
            
            var frameLength: Int32 = 0
            memcpy(&frameLength, bytes.advanced(by: self.offset), 4)
            
            if self.offset + 4 + Int(frameLength) > dataLength {
                return
            }
            
            // The frame that ends the data ends the loop: its output is made even for a pass.
            let isEndOfData = self.offset + 4 + Int(frameLength) == dataLength && self.dataComplete
            self.offset += 4
            
            if draw {
                self.scratchBuffer.withUnsafeMutableBytes { scratchBuffer -> Void in
                    guard let scratchBytes = scratchBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        return
                    }

                    self.decodeBuffer.withUnsafeMutableBytes { decodeBuffer -> Void in
                        guard let decodeBytes = decodeBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                            return
                        }

                        self.frameBuffer.withUnsafeMutableBytes { frameBuffer -> Void in
                            guard let frameBytes = frameBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                                return
                            }

                            compression_decode_buffer(decodeBytes, decodeBufferLength, bytes.advanced(by: self.offset), Int(frameLength), UnsafeMutableRawPointer(scratchBytes), COMPRESSION_LZFSE)
                            
                            var lhs = UnsafeMutableRawPointer(frameBytes).assumingMemoryBound(to: UInt64.self)
                            var rhs = UnsafeRawPointer(decodeBytes).assumingMemoryBound(to: UInt64.self)
                            for _ in 0 ..< decodeBufferLength / 8 {
                                lhs.pointee = lhs.pointee ^ rhs.pointee
                                lhs = lhs.advanced(by: 1)
                                rhs = rhs.advanced(by: 1)
                            }
                            var lhsRest = UnsafeMutableRawPointer(frameBytes).assumingMemoryBound(to: UInt8.self).advanced(by: (decodeBufferLength / 8) * 8)
                            var rhsRest = UnsafeMutableRawPointer(decodeBytes).assumingMemoryBound(to: UInt8.self).advanced(by: (decodeBufferLength / 8) * 8)
                            for _ in (decodeBufferLength / 8) * 8 ..< decodeBufferLength {
                                lhsRest.pointee = rhsRest.pointee ^ lhsRest.pointee
                                lhsRest = lhsRest.advanced(by: 1)
                                rhsRest = rhsRest.advanced(by: 1)
                            }
                            
                            if makesOutput || isEndOfData {
                                frameData = Data(bytes: frameBytes, count: decodeBufferLength)
                            }
                        }
                    }
                }
            }
            
            self.frameIndex += 1
            self.offset += Int(frameLength)
            if self.offset == dataLength && self.dataComplete {
                isLastFrame = true
                self.frameIndex = 0
                self.offset = self.initialOffset
                self.frameBuffer.withUnsafeMutableBytes { buffer -> Void in
                    guard let bytes = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        return
                    }
                    memset(bytes, 0, frameBufferLength)
                }
            }
        }
        
        if let frameData = frameData, draw {
            return AnimatedStickerFrame(data: frameData, type: .yuva, width: self.width, height: self.height, bytesPerRow: self.bytesPerRow, index: frameIndex, isLastFrame: isLastFrame, totalFrames: self.frameCount)
        } else {
            return nil
        }
    }
    
    func updateData(data: Data, complete: Bool) {
        self.data = data
        self.dataComplete = complete
    }
    
    public func skipToEnd() {
    }

    public func skipToFrameIndex(_ index: Int) {
    }
}

private func alignUp(size: Int, align: Int) -> Int {
    precondition(((align - 1) & align) == 0, "Align must be a power of two")

    let alignmentMask = align - 1
    return (size + alignmentMask) & ~alignmentMask
}

final class AnimatedStickerDirectFrameSourceCache {
    private enum FrameRangeResult {
        case range(Range<Int>)
        case notFound
        case corruptedFile
    }
    
    private let queue: Queue
    private let storeQueue: Queue
    private let file: ManagedFile
    private let frameCount: Int
    private let width: Int
    private let height: Int
    
    private let useHardware: Bool
    
    private var isStoringFrames = Set<Int>()
    private var gpuEncodeRetryPolicy = GPUEncodeRetryPolicy()
    
    private var scratchBuffer: Data
    private let decodedFrameLength: Int
    
    private var frameCompressor: AnimationCompressor?
    
    // 4: software frames are LZ4 (3 was LZFSE).
    static let version = 4
    let path: String
    private let previousVersionPath: String
    
    // The Metal (DCT) cache's own format version. 2: the encoder flushes its last block, and frames
    // whose planes were read back from a failed or reused command buffer are no longer stored.
    // Files of version 1 may hold such frames, so they are not read.
    static let metalVersion = 2
    
    static func path(pathPrefix: String, width: Int, height: Int, suffix: String, version: Int, useHardware: Bool, metalVersion: Int = AnimatedStickerDirectFrameSourceCache.metalVersion) -> String {
        let metalSuffix: String
        if useHardware {
            metalSuffix = metalVersion == 1 ? "-mtl" : "-mtl\(metalVersion)"
        } else {
            metalSuffix = ""
        }
        return "\(pathPrefix)_\(width):\(height)\(suffix).stickerframecachev\(version)\(metalSuffix)"
    }
    
    init?(queue: Queue, pathPrefix: String, width: Int, height: Int, frameCount: Int, fitzModifier: EmojiFitzModifier?, useHardware: Bool) {
        self.queue = queue
        self.storeQueue = sharedStoreQueue
        
        self.frameCount = frameCount
        self.width = width// alignUp(size: width, align: 8)
        self.height = height//alignUp(size: height, align: 8)
        self.useHardware = useHardware
        
        let suffix : String
        if let fitzModifier = fitzModifier {
            suffix = "_fitz\(fitzModifier.rawValue)"
        } else {
            suffix = ""
        }
        self.path = AnimatedStickerDirectFrameSourceCache.path(pathPrefix: pathPrefix, width: width, height: height, suffix: suffix, version: AnimatedStickerDirectFrameSourceCache.version, useHardware: useHardware)
        self.previousVersionPath = AnimatedStickerDirectFrameSourceCache.path(pathPrefix: pathPrefix, width: width, height: height, suffix: suffix, version: AnimatedStickerDirectFrameSourceCache.version - 1, useHardware: useHardware)
        let path = self.path
        var file = ManagedFile(queue: queue, path: path, mode: .readwrite)
        if let file = file {
            self.file = file
        } else {
            let _ = try? FileManager.default.removeItem(atPath: path)
            file = ManagedFile(queue: queue, path: path, mode: .readwrite)
            if let file = file {
                self.file = file
            } else {
                return nil
            }
        }
        
        self.scratchBuffer = Data(count: compression_decode_scratch_buffer_size(stickerFrameCompressionAlgorithm))
        
        let yuvaPixelsPerAlphaRow = (Int(width) + 1) & (~1)
        let yuvaLength = Int(width) * Int(height) * 2 + yuvaPixelsPerAlphaRow * Int(height) / 2
        self.decodedFrameLength = yuvaLength
        
        if self.initializeFrameTable() {
            // A new file replaces the previous version's, which nothing reads any more.
            unlink(self.previousVersionPath)
            if useHardware {
                unlink(AnimatedStickerDirectFrameSourceCache.path(pathPrefix: pathPrefix, width: width, height: height, suffix: suffix, version: AnimatedStickerDirectFrameSourceCache.version, useHardware: true, metalVersion: AnimatedStickerDirectFrameSourceCache.metalVersion - 1))
            }
        }
    }
    
    @discardableResult
    private func initializeFrameTable() -> Bool {
        if let size = self.file.getSize(), size >= self.frameCount * 4 * 2 {
            return false
        } else {
            self.file.truncate(count: 0)
            for _ in 0 ..< self.frameCount {
                var zero: Int32 = 0
                let _ = self.file.write(&zero, count: 4)
                let _ = self.file.write(&zero, count: 4)
            }
            return true
        }
    }
    
    private func readFrameRange(index: Int) -> FrameRangeResult {
        if index < 0 || index >= self.frameCount {
            return .notFound
        }
        
        let _ = self.file.seek(position: Int64(index * 4 * 2))
        var offset: Int32 = 0
        var length: Int32 = 0
        if self.file.read(&offset, 4) != 4 {
            return .corruptedFile
        }
        if self.file.read(&length, 4) != 4 {
            return .corruptedFile
        }
        if length == 0 {
            return .notFound
        }
        if length < 0 || offset < 0 {
            return .corruptedFile
        }
        if Int64(offset) + Int64(length) > 200 * 1024 * 1024 {
            return .corruptedFile
        }
        
        return .range(Int(offset) ..< Int(offset + length))
    }
    
    func storeUncompressedRgbFrame(index: Int, rgbData: Data) {
        if self.useHardware {
            self.storeUncompressedRgbFrameMetal(index: index, rgbData: rgbData)
        } else {
            self.storeUncompressedRgbFrameSoft(index: index, rgbData: rgbData)
        }
    }
    
    func storeUncompressedRgbFrameMetal(index: Int, rgbData: Data) {
        if index < 0 || index >= self.frameCount {
            return
        }
        // The DCT encoder works on 8x8 blocks of full-size luma and alpha and half-size chroma. A frame the GPU
        // cannot encode, or that failed to encode again and again (or a source whose encodes keep failing), is
        // stored by the CPU path instead (LZ4 YUVA, read back like any cached frame), so it is not rendered again
        // at every loop.
        if !AnimationCompressor.canCompress(width: self.width, height: self.height) || !self.gpuEncodeRetryPolicy.shouldAttempt(index: index) {
            self.storeUncompressedRgbFrameSoft(index: index, rgbData: rgbData)
            return
        }
        if self.isStoringFrames.contains(index) {
            return
        }
        self.isStoringFrames.insert(index)
        
        let _: Void = installGPUTimeReporter
        if self.frameCompressor == nil {
            self.frameCompressor = AnimationCompressor(sharedContext: AnimationCompressor.SharedContext.shared)
        }
        
        let queue = self.queue
        let frameCompressor = self.frameCompressor
        let width = self.width
        let height = self.height
        // Rows of a rendered frame are padded to the device's row alignment, so the stride is not
        // always width * 4 (72 pixels at 64-byte alignment: 320 bytes, not 288).
        let bytesPerRow = rgbData.count / height
        DispatchQueue.main.async { [weak self] in
            frameCompressor?.compress(image: AnimationCompressor.ImageData(width: width, height: height, bytesPerRow: bytesPerRow, data: rgbData), completion: { compressedData in
                queue.async {
                    guard let strongSelf = self else {
                        return
                    }
                    guard let compressedData else {
                        // Not compressed (see AnimationCompressor.compress): stays uncached, so the
                        // CPU-rendered frame is used and a later pass tries again, up to the retry limits; past
                        // them the frame is stored by the CPU path.
                        strongSelf.isStoringFrames.remove(index)
                        if strongSelf.gpuEncodeRetryPolicy.recordFailure(index: index) {
                            Logger.shared.log("AnimatedSticker", "GPU encoding stopped for a sticker after \(GPUEncodeRetryPolicy.maxFailuresInTotal) failures, its frames are cached by the CPU path")
                        }
                        return
                    }
                    strongSelf.gpuEncodeRetryPolicy.recordSuccess(index: index)
                    guard let currentSize = strongSelf.file.getSize() else {
                        return
                    }
                    
                    let _ = strongSelf.file.seek(position: Int64(index * 4 * 2))
                    var offset = Int32(currentSize)
                    var length = Int32(compressedData.data.count)
                    let _ = strongSelf.file.write(&offset, count: 4)
                    let _ = strongSelf.file.write(&length, count: 4)
                    let _ = strongSelf.file.seek(position: Int64(currentSize))
                    compressedData.data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Void in
                        if let baseAddress = buffer.baseAddress {
                            let _ = strongSelf.file.write(baseAddress, count: Int(length))
                        }
                    }
                    DiskWriteAccounting.shared.add(DiskWriteCategory.stickerFrameCache, bytes: Int(length) + 8)
                }
            })
        }
    }
    
    func storeUncompressedRgbFrameSoft(index: Int, rgbData: Data) {
        if index < 0 || index >= self.frameCount {
            return
        }
        if self.isStoringFrames.contains(index) {
            return
        }
        self.isStoringFrames.insert(index)
        
        let width = self.width
        let height = self.height
        
        let queue = self.queue
        self.storeQueue.async { [weak self] in
            let compressedData = compressFrame(width: width, height: height, rgbData: rgbData, unpremultiply: true)
            
            queue.async {
                guard let strongSelf = self else {
                    return
                }
                guard let currentSize = strongSelf.file.getSize() else {
                    return
                }
                guard let compressedData = compressedData else {
                    return
                }
                
                let _ = strongSelf.file.seek(position: Int64(index * 4 * 2))
                var offset = Int32(currentSize)
                var length = Int32(compressedData.count)
                let _ = strongSelf.file.write(&offset, count: 4)
                let _ = strongSelf.file.write(&length, count: 4)
                let _ = strongSelf.file.seek(position: Int64(currentSize))
                compressedData.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Void in
                    if let baseAddress = buffer.baseAddress {
                        let _ = strongSelf.file.write(baseAddress, count: Int(length))
                    }
                }
                DiskWriteAccounting.shared.add(DiskWriteCategory.stickerFrameCache, bytes: Int(length) + 8)
            }
        }
    }
    
    /*func readUncompressedYuvaFrameOld(index: Int) -> Data? {
        if index < 0 || index >= self.frameCount {
            return nil
        }
        let rangeResult = self.readFrameRange(index: index)
        
        switch rangeResult {
        case let .range(range):
            self.file.seek(position: Int64(range.lowerBound))
            let length = range.upperBound - range.lowerBound
            let compressedData = self.file.readData(count: length)
            if compressedData.count != length {
                return nil
            }
            
            var frameData: Data?
            
            let decodeBufferLength = self.decodeBuffer.count
            
            compressedData.withUnsafeBytes { buffer -> Void in
                guard let bytes = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return
                }
                
                self.scratchBuffer.withUnsafeMutableBytes { scratchBuffer -> Void in
                    guard let scratchBytes = scratchBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        return
                    }

                    self.decodeBuffer.withUnsafeMutableBytes { decodeBuffer -> Void in
                        guard let decodeBytes = decodeBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                            return
                        }

                        let resultLength = compression_decode_buffer(decodeBytes, decodeBufferLength, bytes, length, UnsafeMutableRawPointer(scratchBytes), COMPRESSION_LZFSE)
                        
                        frameData = Data(bytes: decodeBytes, count: resultLength)
                    }
                }
            }
            
            return frameData
        case .notFound:
            return nil
        case .corruptedFile:
            self.file.truncate(count: 0)
            self.initializeFrameTable()
            
            return nil
        }
    }*/
    
    func readCompressedFrame(index: Int, totalFrames: Int) -> AnimatedStickerFrame? {
        if index < 0 || index >= self.frameCount {
            return nil
        }
        let rangeResult = self.readFrameRange(index: index)
        
        switch rangeResult {
        case let .range(range):
            let _ = self.file.seek(position: Int64(range.lowerBound))
            let length = range.upperBound - range.lowerBound
            let compressedData = self.file.readData(count: length)
            if compressedData.count != length {
                return nil
            }
            
            if compressedData.count > 4 {
                var magic: Int32 = 0
                compressedData.withUnsafeBytes { bytes in
                    let _ = memcpy(&magic, bytes.baseAddress!, 4)
                }
                if magic == 0x543ee445 {
                    return AnimatedStickerFrame(data: compressedData, type: .dct, width: 0, height: 0, bytesPerRow: 0, index: index, isLastFrame: index == frameCount - 1, totalFrames: frameCount)
                }
            }
            
            // Straight into the frame's own buffer: copying a decoded frame cost a vm_copy per frame.
            let decodedFrameLength = self.decodedFrameLength
            let frameData = compressedData.withUnsafeBytes { buffer -> Data? in
                guard let bytes = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return nil
                }
                return self.scratchBuffer.withUnsafeMutableBytes { scratchBuffer -> Data? in
                    return decompressFrame(bytes: bytes, length: length, decodedLength: decodedFrameLength, scratch: scratchBuffer.baseAddress)
                }
            }
            
            if let frameData = frameData {
                return AnimatedStickerFrame(data: frameData, type: .yuva, width: self.width, height: self.height, bytesPerRow: self.width * 2, index: index, isLastFrame: index == frameCount - 1, totalFrames: frameCount)
            } else {
                return nil
            }
        case .notFound:
            return nil
        case .corruptedFile:
            self.file.truncate(count: 0)
            self.initializeFrameTable()
            
            return nil
        }
    }
}


public final class AnimatedStickerDirectFrameSource: AnimatedStickerFrameSource {
    private let queue: Queue
    private let data: Data
    private let width: Int
    private let height: Int
    private let cache: AnimatedStickerDirectFrameSourceCache?
    private let bytesPerRow: Int
    public let frameCount: Int
    public let frameRate: Int
    fileprivate var currentFrame: Int
    private let animation: LottieInstance
    
    public var frameIndex: Int {
        return self.currentFrame % self.frameCount
    }
    
    /// Every frame of a Lottie sticker is rendered on its own: `takeFrame(draw: false)` only advances the index.
    public var skipsWithoutDecoding: Bool {
        return true
    }
    
    public init?(queue: Queue, data: Data, width: Int, height: Int, cachePathPrefix: String?, useMetalCache: Bool = false, fitzModifier: EmojiFitzModifier?) {
        var width = width
        var height = height
        if useMetalCache && cachePathPrefix != nil {
            // The Metal cache stores whole 16x16 blocks (see storeUncompressedRgbFrameMetal). Rendering
            // a few pixels larger keeps every frame cacheable; the layer scales it to the node's size.
            width = alignUp(size: width, align: 16)
            height = alignUp(size: height, align: 16)
        }
        self.queue = queue
        self.data = data
        self.width = width
        self.height = height
        self.bytesPerRow = DeviceGraphicsContextSettings.shared.bytesPerRow(forWidth: Int(width))
        self.currentFrame = 0
        let decompressedData = TGGUnzipData(data, 8 * 1024 * 1024) ?? data
        
        guard let animation = makeLottieInstance(data: decompressedData, fitzModifier: fitzModifier?.lottieFitzModifier ?? .none, colorReplacements: nil) else {
            print("Could not load sticker data")
            return nil
        }
        self.animation = animation
        let frameCount = max(1, Int(animation.frameCount))
        self.frameCount = frameCount
        self.frameRate = max(1, Int(animation.frameRate))
        
        self.cache = cachePathPrefix.flatMap { cachePathPrefix in
            AnimatedStickerDirectFrameSourceCache(queue: queue, pathPrefix: cachePathPrefix, width: width, height: height, frameCount: frameCount, fitzModifier: fitzModifier, useHardware: useMetalCache)
        }
    }
    
    deinit {
        assert(self.queue.isCurrent())
    }
    
    public func takeFrame(draw: Bool) -> AnimatedStickerFrame? {
        let frameIndex = self.currentFrame % self.frameCount
        self.currentFrame += 1
        if draw {
            if let cache = self.cache, let compressedFrame = cache.readCompressedFrame(index: frameIndex, totalFrames: self.frameCount) {
                return compressedFrame
            } else {
                var frameData = Data(count: self.bytesPerRow * self.height)
                frameData.withUnsafeMutableBytes { buffer -> Void in
                    guard let bytes = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        return
                    }

                    memset(bytes, 0, self.bytesPerRow * self.height)
                    self.animation.renderFrame(with: Int32(frameIndex), into: bytes, width: Int32(self.width), height: Int32(self.height), bytesPerRow: Int32(self.bytesPerRow))
                }
                if let cache = self.cache {
                    cache.storeUncompressedRgbFrame(index: frameIndex, rgbData: frameData)
                }
                return AnimatedStickerFrame(data: frameData, type: .argb, width: self.width, height: self.height, bytesPerRow: self.bytesPerRow, index: frameIndex, isLastFrame: frameIndex == self.frameCount - 1, totalFrames: self.frameCount)
            }
        } else {
            return nil
        }
    }
    
    public func skipToEnd() {
        self.currentFrame = self.frameCount - 1
    }

    public func skipToFrameIndex(_ index: Int) {
        self.currentFrame = index
    }
}
