import Foundation
import XCTest
import FetchVideoMediaResource
import LocalMediaResources
import SwiftSignalKit
@testable import ChatMediaSend

final class LocalGifResourceTests: XCTestCase {
    func testMissingAndBrokenInputReportAnError() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        for missing in [true, false] {
            if !missing {
                try Data("GIF89a".utf8).write(to: url)
            }
            let failed = self.expectation(description: "fetch failed")
            let resource = LocalFileGifMediaResource(randomId: 1, path: url.path)
            let disposable = fetchLocalFileGifMediaResource(resource: resource).start(error: { _ in
                failed.fulfill()
            }, completed: {
                XCTFail("An invalid GIF has no output")
            })
            self.wait(for: [failed], timeout: 5)
            disposable.dispose()
        }
    }

    func testFailedReplacementPreservesPlayableFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cached = dir.appendingPathComponent("cached.mp4")
        let data = Data([1, 2, 3])
        try data.write(to: cached)
        XCTAssertFalse(chatMediaSendMoveConvertedGif(from: dir.appendingPathComponent("missing").path, to: cached.path))
        XCTAssertEqual(try Data(contentsOf: cached), data)
    }
}
