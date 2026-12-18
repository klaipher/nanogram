import CoreVideo
import Foundation
import LibYuvBinding
import TelegramVoip

struct CallI420Frame {
    let width: Int
    let height: Int
    private let y: Data
    private let u: Data
    private let v: Data
    private let strideY: Int32
    private let strideU: Int32
    private let strideV: Int32

    init?(_ buffer: OngoingGroupCallContext.VideoFrameData.I420Buffer) {
        let width = buffer.width
        let height = buffer.height
        guard width > 0, height > 0, width < Int32.max, height < Int32.max else { return nil }

        let y = buffer.y
        let u = buffer.u
        let v = buffer.v
        let chromaWidth = (width + 1) / 2
        let chromaHeight = (height + 1) / 2
        guard let strideY = Self.stride(buffer.strideY, covering: width, rows: height, bytes: y.count),
              let strideU = Self.stride(buffer.strideU, covering: chromaWidth, rows: chromaHeight, bytes: u.count),
              let strideV = Self.stride(buffer.strideV, covering: chromaWidth, rows: chromaHeight, bytes: v.count) else {
            return nil
        }
        self.width = width
        self.height = height
        self.y = y
        self.u = u
        self.v = v
        self.strideY = strideY
        self.strideU = strideU
        self.strideV = strideV
    }

    private static func stride(_ stride: Int, covering columns: Int, rows: Int, bytes: Int) -> Int32? {
        guard stride >= columns, bytes >= columns, rows - 1 <= (bytes - columns) / stride else { return nil }
        return Int32(exactly: stride)
    }

    func copy(to pixelBuffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
              CVPixelBufferGetPlaneCount(pixelBuffer) == 2,
              CVPixelBufferGetWidthOfPlane(pixelBuffer, 0) == self.width,
              CVPixelBufferGetHeightOfPlane(pixelBuffer, 0) == self.height,
              CVPixelBufferGetWidthOfPlane(pixelBuffer, 1) >= (self.width + 1) / 2,
              CVPixelBufferGetHeightOfPlane(pixelBuffer, 1) >= (self.height + 1) / 2,
              CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let width = Int32(exactly: self.width), let height = Int32(exactly: self.height),
              let dstY = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
              let dstUV = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1),
              let dstStrideY = Int32(exactly: CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)),
              let dstStrideUV = Int32(exactly: CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)),
              dstStrideY >= self.width, dstStrideUV >= ((self.width + 1) / 2) * 2 else { return false }

        return self.y.withUnsafeBytes { (y: UnsafeRawBufferPointer) in
            self.u.withUnsafeBytes { (u: UnsafeRawBufferPointer) in
                self.v.withUnsafeBytes { (v: UnsafeRawBufferPointer) in
                    guard let y = y.baseAddress, let u = u.baseAddress, let v = v.baseAddress else { return false }
                    return libyuv_I420ToNV12(
                        y.assumingMemoryBound(to: UInt8.self), self.strideY,
                        u.assumingMemoryBound(to: UInt8.self), self.strideU,
                        v.assumingMemoryBound(to: UInt8.self), self.strideV,
                        dstY.assumingMemoryBound(to: UInt8.self), dstStrideY,
                        dstUV.assumingMemoryBound(to: UInt8.self), dstStrideUV,
                        width, height
                    )
                }
            }
        }
    }
}

// Each renderer owns its pool and uses it on a single queue.
final class CallVideoBufferPool {
    private var current: (width: Int, height: Int, pool: CVPixelBufferPool)?
    private let allocationLimit = [kCVPixelBufferPoolAllocationThresholdKey as String: 5] as CFDictionary

    func convert(_ frame: CallI420Frame) -> CVPixelBuffer? {
        let pool: CVPixelBufferPool
        if let current = self.current, current.width == frame.width, current.height == frame.height {
            pool = current.pool
        } else {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                kCVPixelBufferWidthKey as String: frame.width,
                kCVPixelBufferHeightKey as String: frame.height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as NSDictionary
            ]
            let options = [kCVPixelBufferPoolMinimumBufferCountKey as String: 4]
            var created: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, options as CFDictionary, attributes as CFDictionary, &created) == kCVReturnSuccess, let created else { return nil }
            self.current = (frame.width, frame.height, created)
            pool = created
        }

        var pixels: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, self.allocationLimit, &pixels) == kCVReturnSuccess,
              let pixels, frame.copy(to: pixels) else { return nil }
        return pixels
    }
}
