import Foundation
import XCTest
import SwiftSignalKit
import Postbox
@testable import TelegramCore

final class HttpMediaResponseTests: XCTestCase {
    func testExactlyOneDeliveryOwnsTheSubscriber() {
        let recipient = Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>()
        let delivery = HttpMediaDelivery(recipient)
        let owner = expectation(description: "exactly one delivery")
        owner.assertForOverFulfill = true
        DispatchQueue.concurrentPerform(iterations: 128) { _ in
            if delivery.take() != nil { owner.fulfill() }
        }
        wait(for: [owner], timeout: 1)
        XCTAssertNil(delivery.take())
    }

    func testDisposalDropsTheSubscriberBeforeALateReply() {
        weak var reference: HttpMediaDelivery.Recipient?
        let delivery: HttpMediaDelivery
        do {
            let recipient = HttpMediaDelivery.Recipient()
            reference = recipient
            delivery = HttpMediaDelivery(recipient)
        }
        XCTAssertNotNil(reference)
        delivery.cancel()
        delivery.cancel()
        XCTAssertNil(reference)
        XCTAssertNil(delivery.take())
    }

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
        XCTAssertEqual(HttpMediaResponse.url(signed, preserveExactUrl: false)?.absoluteString, signed)
        XCTAssertEqual(HttpMediaResponse.url("https://example.invalid/a b?q=a%2Bb", preserveExactUrl: false)?.absoluteString, "https://example.invalid/a%20b?q=a%2Bb")
        let escapedPercent = "https://example.invalid/a%252Fb"
        XCTAssertEqual(HttpMediaResponse.url(escapedPercent, preserveExactUrl: false)?.absoluteString, escapedPercent)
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
