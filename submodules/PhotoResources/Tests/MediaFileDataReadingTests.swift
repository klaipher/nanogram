import XCTest
import ImageIO
import Postbox
import UIKit
@testable import PhotoResources

final class MediaFileDataReadingTests: XCTestCase {
    private func makeTempFile(_ bytes: [UInt8]) throws -> String {
        let path = NSTemporaryDirectory() + "media-file-data-" + UUID().uuidString
        try Data(bytes).write(to: URL(fileURLWithPath: path))
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        return path
    }

    func testCompleteAndIncompleteReadsReturnTheSameBytes() throws {
        let bytes = (0 ..< 4096).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        let path = try makeTempFile(bytes)
        XCTAssertEqual(readMediaFileData(path: path, complete: true), Data(bytes))
        XCTAssertEqual(readMediaFileData(path: path, complete: false), Data(bytes))
    }

    func testEmptyFileReturnsEmptyData() throws {
        let path = try makeTempFile([])
        XCTAssertEqual(readMediaFileData(path: path, complete: true), Data())
    }

    func testImageDecoderRetainsEncryptedReaderAcrossUnlink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let box = MediaBox(basePath: root.path, isMainProcess: false)
        let key = try XCTUnwrap(MediaBoxEncryptionKey(id: 1, key: Data(repeating: 7, count: 32)))
        box.configureEncryption(key: key)
        box.encryptWrites = true
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let png = UIGraphicsImageRenderer(size: CGSize(width: 25, height: 17), format: format).pngData { renderer in
            UIColor.blue.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 25, height: 17))
        }
        let id = MediaResourceId("picture")
        box.storeResourceData(id, data: png, synchronous: true)
        let path = try XCTUnwrap(box.completedResourceStoragePath(id: id))
        XCTAssertTrue(MediaBoxContent.isEncrypted(path: path))
        let source = try XCTUnwrap(mediaImageSource(MediaBoxContent.reader(path: path)))
        try FileManager.default.removeItem(atPath: path)
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.width, 25)
        XCTAssertEqual(decoded.height, 17)
        XCTAssertNil(mediaImageSource(nil))
    }

    func testMissingFileReturnsNil() {
        let path = NSTemporaryDirectory() + "missing-" + UUID().uuidString
        XCTAssertNil(readMediaFileData(path: path, complete: true))
        XCTAssertNil(readMediaFileData(path: path, complete: false))
    }
}
