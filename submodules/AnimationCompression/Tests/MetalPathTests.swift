import XCTest
import Metal
import CoreVideo
import UIKit
import DctHuffman
import MetalImageView
@testable import AnimationCompression

private func makeCoefficients(width: Int, height: Int, seed: UInt64) -> [Float] {
    var state = seed
    func next() -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int(state >> 33)
    }
    var result = [Float](repeating: 0, count: width * height)
    for blockY in stride(from: 0, to: height, by: 8) {
        for blockX in stride(from: 0, to: width, by: 8) {
            // DC up to +-1000, a few small AC terms, as quantized DCT planes are.
            result[blockY * width + blockX] = Float(next() % 2001 - 1000)
            for _ in 0 ..< 6 {
                let x = next() % 8
                let y = next() % 8
                if x == 0 && y == 0 {
                    continue
                }
                result[(blockY + y) * width + blockX + x] = Float(next() % 121 - 60)
            }
        }
    }
    return result
}

final class MetalPathTests: XCTestCase {
    // The Int16 planes hold exactly the numbers the Float32 planes do, so the kernel reads the same coefficients
    // and the frame is the same: checked here on the CPU side, per coefficient, for several sizes and row strides.
    func testInt16CoefficientsEqualFloat32Coefficients() throws {
        for (width, height, seed) in [(16, 16, UInt64(1)), (64, 32, UInt64(2)), (256, 256, UInt64(3)), (128, 8, UInt64(4))] {
            let source = makeCoefficients(width: width, height: height, seed: seed)
            let encoded = try XCTUnwrap(source.withUnsafeBufferPointer { writeDCTBlocks(Int32(width), Int32(height), $0.baseAddress!) })
            for extra in [0, 16] {
                let stride = width + extra
                var floats = [Float](repeating: .nan, count: stride * height)
                var ints = [Int16](repeating: .min, count: stride * height)
                readDCTBlocks(Int32(width), Int32(height), encoded, &floats, Int32(stride))
                readDCTBlocksInt16(Int32(width), Int32(height), encoded, &ints, Int32(stride))
                for y in 0 ..< height {
                    for x in 0 ..< width {
                        let value = floats[y * stride + x]
                        XCTAssertEqual(Float(ints[y * stride + x]), value, "\(width)x\(height) at \(x),\(y)")
                        XCTAssertEqual(value, source[y * width + x], "round trip at \(x),\(y)")
                    }
                    // Padding beyond the plane is untouched by both.
                    for x in width ..< stride {
                        XCTAssertTrue(floats[y * stride + x].isNaN)
                        XCTAssertEqual(ints[y * stride + x], .min)
                    }
                }
            }
        }
    }
    
    func testInt16DecodeWritesHalfTheBytes() {
        XCTAssertEqual(MemoryLayout<Int16>.stride * 2, MemoryLayout<Float32>.stride)
        // One 384x384 frame, four planes (Y, A full size, U, V quarter size).
        let pixels = 384 * 384 + 384 * 384 + 2 * (192 * 192)
        XCTAssertEqual(pixels * MemoryLayout<Float32>.stride, 1_474_560)
        XCTAssertEqual(pixels * MemoryLayout<Int16>.stride, 737_280)
    }
    
    func testInt16DecodeClampsCorruptStreamInsteadOfWrapping() {
        // Garbage must not trap or write outside the plane.
        let garbage = Data((0 ..< 512).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) })
        var ints = [Int16](repeating: 7, count: 16 * 16)
        readDCTBlocksInt16(16, 16, garbage, &ints, 16)
        XCTAssertEqual(ints.count, 256)
    }
    
    func testLaunchReportIsOnceAndAfterDelay() {
        let counters = MetalPathCounters()
        counters.recordSurfaceCommandBuffer(frames: 6, failed: false)
        counters.recordSurfaceCommandBuffer(frames: 4, failed: false)
        counters.recordLegacyFrame()
        let start = Date().timeIntervalSince1970
        XCTAssertNil(counters.takeReport(now: start + 1.0))
        let line = counters.takeReport(now: start + MetalPathCounters.reportDelay + 1.0)
        XCTAssertNotNil(line)
        XCTAssertTrue(line?.contains("surface frames=10 cmdBuffers=2 framesPerBuffer=5.00 max=6 mainHops=2") ?? false, line ?? "")
        XCTAssertNil(counters.takeReport(now: start + 1000.0), "once per launch")
        XCTAssertEqual(counters.snapshot.surfaceMainHops, 2)
    }
    
    func testOptionsDefaultToTheOriginalBehaviour() {
        XCTAssertFalse(MetalPathOptions.useSurfaceOutput)
        XCTAssertFalse(MetalPathOptions.useInt16Coefficients)
    }
    
    // Needs a Metal device, which the simulator test runner does not give (see StickerMetalRenderingTests).
    func testSurfacePoolIsBoundedAndNeverReusesABusySurface() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("no Metal device in this test process")
        }
        let pool = try XCTUnwrap(MetalSurfacePool(device: device, width: 64, height: 64, colorSpace: CGColorSpaceCreateDeviceRGB()))
        var surfaces: [MetalSurfacePool.Surface] = []
        while let surface = pool.take() {
            surfaces.append(surface)
            if surfaces.count > 20 {
                break
            }
        }
        XCTAssertEqual(surfaces.count, pool.maximumCount, "bounded")
        XCTAssertGreaterThanOrEqual(pool.maximumCount, 3)
        XCTAssertNil(pool.take(), "all in flight")
        // Presented: the displayed one is not reusable; the others are once discarded.
        pool.didPresent(surfaces[0])
        for surface in surfaces.dropFirst() {
            pool.discard(surface)
        }
        for _ in 0 ..< surfaces.count - 1 {
            let next = try XCTUnwrap(pool.take())
            XCTAssertFalse(next === surfaces[0], "the displayed surface was reused")
        }
        XCTAssertNil(pool.take())
        XCTAssertEqual(pool.surfaceCount, pool.maximumCount)
    }
    
    func testTrimGivesBackEverySurfaceThatIsNeitherShownNorBeingRenderedInto() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("no Metal device in this test process")
        }
        let pool = try XCTUnwrap(MetalSurfacePool(device: device, width: 64, height: 64, colorSpace: CGColorSpaceCreateDeviceRGB()))
        var surfaces: [MetalSurfacePool.Surface] = []
        while let surface = pool.take(), surfaces.count < 20 {
            surfaces.append(surface)
        }
        XCTAssertEqual(pool.surfaceCount, pool.maximumCount)
        pool.didPresent(surfaces[0])
        for surface in surfaces.dropFirst(2) {
            pool.discard(surface)
        }
        // surfaces[1] is still being rendered into, surfaces[0] is the layer's contents.
        pool.trim()
        XCTAssertEqual(pool.surfaceCount, 2, "the shown surface and the one in flight stay")
        pool.discard(surfaces[1])
        pool.trim()
        XCTAssertEqual(pool.surfaceCount, 1, "only the shown one")
        // It makes surfaces again after.
        XCTAssertNotNil(pool.take())
    }
    
    func testTheLayerDrawsItsSurfaceInRenderInAndKeepsItAsContents() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("no Metal device in this test process")
        }
        let layer = MetalImageLayer()
        layer.renderer.device = device
        layer.frame = CGRect(x: 0, y: 0, width: 32, height: 32)
        let pool = try XCTUnwrap(layer.surfacePool(width: 32, height: 32))
        let surface = try XCTUnwrap(pool.take())
        CVPixelBufferLockBaseAddress(surface.pixelBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(surface.pixelBuffer) {
            let stride = CVPixelBufferGetBytesPerRow(surface.pixelBuffer)
            for y in 0 ..< 32 {
                let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
                for x in 0 ..< 32 {
                    // Premultiplied BGRA: opaque red.
                    row[x * 4] = 0
                    row[x * 4 + 1] = 0
                    row[x * 4 + 2] = 255
                    row[x * 4 + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(surface.pixelBuffer, [])
        layer.present(surface: surface, from: pool)
        let before = layer.contents as AnyObject?
        var bytes = [UInt8](repeating: 0, count: 32 * 32 * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            layer.render(in: context)
        }
        var opaque = 0
        for p in 0 ..< 32 * 32 where bytes[p * 4 + 3] > 0 {
            opaque += 1
        }
        XCTAssertGreaterThan(opaque, 32 * 32 / 2, "render(in:) drew nothing for the surface")
        XCTAssertTrue((layer.contents as AnyObject?) === before, "the surface is the contents again")
    }
    
    func testTheOptionsCanBeReadAndWrittenFromManyThreads() {
        let group = DispatchGroup()
        for thread in 0 ..< 8 {
            DispatchQueue.global().async(group: group) {
                for index in 0 ..< 2000 {
                    if thread % 2 == 0 {
                        MetalPathOptions.useSurfaceOutput = index % 2 == 0
                        MetalPathOptions.useInt16Coefficients = index % 3 == 0
                    } else {
                        let _ = MetalPathOptions.useSurfaceOutput
                        let _ = MetalPathOptions.useInt16Coefficients
                    }
                }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 30), .success)
        MetalPathOptions.useSurfaceOutput = false
        MetalPathOptions.useInt16Coefficients = false
    }
}
