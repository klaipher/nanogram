import XCTest
import UIKit
@testable import ShareItems

final class ShareGifTests: XCTestCase {
    func testUsesConvertedMetadataAndRemovesTemporaryFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = Data([1, 2, 3])
        let size = CGSize(width: 64, height: 48)
        let result: NSDictionary = ["path": url.path, "duration": 0.45, "dimensions": NSValue(cgSize: size)]
        XCTAssertNil(consumeSharedGif(result))
        try bytes.write(to: url)
        let converted = try XCTUnwrap(consumeSharedGif(result))
        XCTAssertEqual(converted.0, bytes)
        XCTAssertEqual(converted.1, size)
        XCTAssertEqual(converted.2, 0.45)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try bytes.write(to: url)
        XCTAssertNil(consumeSharedGif(["path": url.path, "duration": -1.0] as NSDictionary))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
