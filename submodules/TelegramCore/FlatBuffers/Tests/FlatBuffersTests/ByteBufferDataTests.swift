import Foundation
import XCTest
@testable import FlatBuffers

/// Upstream 13.5 added `ByteBuffer(referencing:)` and `ownedDataView(count:)` to its FlatBuffers 24.x runtime and tested
/// them against that runtime's mutable storage (`memory`, `write`, `push`, `clear`, `_storage.dataOwner`). Nanogram
/// runs FlatBuffers 25.12.19, where `ByteBuffer` is a read-only view over a blob (the builder writes into its own
/// `_InternalByteBuffer`), so the two APIs were ported onto the 25.x blob storage and these tests check the port's
/// contract instead of upstream's:
/// - `init(referencing:)` keeps 8-byte aligned `Data` as is (no copy) and copies misaligned input into aligned memory.
/// - `ownedDataView` slices a `Data` blob without copying; every other owned blob is copied, so a view never aliases
///   memory a builder can still write to; memory the buffer does not own has no view (nil).
final class ByteBufferDataTests: XCTestCase {
    private static func baseAddress(of data: Data) -> Int {
        return data.withUnsafeBytes { bytes in
            bytes.baseAddress.map { Int(bitPattern: $0) } ?? 0
        }
    }

    private static func readAddress(of buffer: ByteBuffer) -> Int {
        return buffer.withUnsafePointerToSlice(index: 0, count: 1) { bytes in
            bytes.baseAddress.map { Int(bitPattern: $0) } ?? 0
        }
    }

    func testDataConstructorKeepsInputValue() {
        var data = Data((0..<128).map(UInt8.init))
        let original = data
        let buffer = ByteBuffer(data: data)
        data[0] = 255
        XCTAssertEqual(buffer.readSlice(index: 0, count: 128) as [UInt8], Array(original))
    }

    func testDataConstructorAcceptsEmptyInput() {
        let buffer = ByteBuffer(data: Data())
        XCTAssertEqual(buffer.size, 0)
        XCTAssertEqual(buffer.ownedDataView(), Data())
    }

    func testReferencingAlignedDataSharesStorage() {
        // 64 bytes live on the heap (malloc is 16-byte aligned), so no copy is needed.
        let input = Data(repeating: 42, count: 64)
        XCTAssertEqual(Self.baseAddress(of: input) % MemoryLayout<UInt64>.alignment, 0)
        let buffer = ByteBuffer(referencing: input)
        XCTAssertEqual(Self.readAddress(of: buffer), Self.baseAddress(of: input))
        guard let view = buffer.ownedDataView() else {
            return XCTFail("an owned Data blob must have a view")
        }
        XCTAssertEqual(view, input)
        XCTAssertEqual(Self.baseAddress(of: view), Self.baseAddress(of: input))
    }

    func testReferencingInputKeepsValueSemantics() {
        var input = Data(repeating: 42, count: 64)
        let buffer = ByteBuffer(referencing: input)
        let view = buffer.ownedDataView()
        input[0] = 29
        XCTAssertEqual(buffer.read(def: UInt8.self, position: 0), 42)
        XCTAssertEqual(view?.first, 42)
    }

    func testReferencingConstructorAlignsMisalignedData() {
        let input = Data(repeating: 42, count: 65).dropFirst()
        XCTAssertEqual(Self.baseAddress(of: input) % MemoryLayout<UInt64>.alignment, 1)
        let buffer = ByteBuffer(referencing: input)
        XCTAssertEqual(Self.readAddress(of: buffer) % MemoryLayout<UInt64>.alignment, 0)
        XCTAssertEqual(buffer.read(def: UInt64.self, position: 0), 0x2a2a2a2a2a2a2a2a)
        XCTAssertEqual(buffer.ownedDataView(), input)
    }

    func testReferencingConstructorPreservesAlignedSliceRanges() {
        let input = Data((0..<128).map(UInt8.init)).dropFirst(8)
        XCTAssertEqual(input.startIndex, 8)
        let buffer = ByteBuffer(referencing: input)
        XCTAssertEqual(buffer.ownedDataView(), input)
        XCTAssertEqual(buffer.ownedDataView(count: 4), Data([124, 125, 126, 127]))
        XCTAssertEqual(buffer.ownedDataView(count: 64), Data((64..<128).map(UInt8.init)))
        XCTAssertEqual(buffer.ownedDataView(count: 0), Data())
    }

    func testOwnedDataViewRejectsOutOfRangeCounts() {
        let buffer = ByteBuffer(data: Data(repeating: 42, count: 64))
        XCTAssertNil(buffer.ownedDataView(count: 65))
        XCTAssertNil(buffer.ownedDataView(count: -1))
    }

    func testUnownedBufferDoesNotExposeOwningDataView() {
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 16)
        defer { pointer.deallocate() }
        let buffer = ByteBuffer(assumingMemoryBound: pointer, capacity: 64)
        XCTAssertNil(buffer.ownedDataView())
    }

    func testCopiedMemoryViewOutlivesBuffer() {
        var view: Data?
        let source: [UInt8] = Array(repeating: 42, count: 64)
        autoreleasepool {
            let buffer = source.withUnsafeBytes { bytes -> ByteBuffer? in
                guard let baseAddress = bytes.baseAddress else {
                    return nil
                }
                return ByteBuffer(copyingMemoryBound: baseAddress, capacity: bytes.count)
            }
            view = buffer?.ownedDataView()
        }
        XCTAssertEqual(view, Data(source))
    }

    func testBuilderBufferViewIsIndependentOfLaterBuilderWrites() {
        var builder = FlatBufferBuilder(initialSize: 64)
        let string = builder.create(string: "nanogram")
        builder.finish(offset: string)
        let expected = builder.data
        guard let view = builder.buffer.ownedDataView() else {
            return XCTFail("a builder's buffer must have a view")
        }
        XCTAssertEqual(view, expected)
        builder.clear(keepingCapacity: true)
        let other = builder.create(string: "telegram")
        builder.finish(offset: other)
        XCTAssertNotEqual(builder.data, expected)
        XCTAssertEqual(view, expected)
    }
}
