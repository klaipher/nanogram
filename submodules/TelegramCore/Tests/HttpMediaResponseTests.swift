import Foundation
import XCTest
@testable import TelegramCore

final class HttpMediaResponseTests: XCTestCase {
    private func valid(_ status: Int, _ headers: [String: String] = [:], bytes: Int64 = 100) throws -> Bool {
        let url = try XCTUnwrap(URL(string: "https://example.invalid/media"))
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
        return HttpMediaResponse.accepts(response, bytes: bytes)
    }

    func testRejectsErrorsAndUnrequestedRanges() throws {
        for code in [204, 206, 301, 304, 401, 403, 404, 416, 429, 500, 503] {
            XCTAssertFalse(try self.valid(code), "status \(code)")
        }
        XCTAssertFalse(try self.valid(200, ["Content-Range": "bytes 0-99/240"]))
    }

    func testOnlyComparesLengthForTheSameRepresentation() throws {
        XCTAssertTrue(try self.valid(200))
        XCTAssertTrue(try self.valid(200, ["Content-Length": "100"]))
        XCTAssertFalse(try self.valid(200, ["Content-Length": "101"]))
        XCTAssertFalse(try self.valid(200, ["Content-Length": "99"]))
        XCTAssertTrue(try self.valid(200, ["Content-Length": "55", "Content-Encoding": "gzip"]))
        XCTAssertTrue(try self.valid(200, ["Content-Length": "0"], bytes: 0))
    }

    func testRequiresAnAbsoluteHttpURL() {
        for text in ["", "broken", "file:///tmp/media", "data:,example", "https://"] {
            XCTAssertNil(HttpMediaResponse.url(text, preserveExactUrl: true))
        }
        let signed = "https://example.invalid/a%2Fb?q=a%2Bb"
        XCTAssertEqual(HttpMediaResponse.url(signed, preserveExactUrl: true)?.absoluteString, signed)
        XCTAssertNotNil(HttpMediaResponse.url("https://example.invalid/a b", preserveExactUrl: false))
    }

    func testFileDeliveryTransfersOwnershipWithoutChangingBytes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("source")
        let target = directory.appendingPathComponent("destination")
        let data = Data(repeating: 42, count: 1_048_579)
        try data.write(to: original)
        let item = try HttpMediaFile(download: original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
        XCTAssertTrue(item.copyTo(url: target))
        XCTAssertEqual(try Data(contentsOf: target), data)
        XCTAssertFalse(item.copyTo(url: target))
    }
}
