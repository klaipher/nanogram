import XCTest

final class VideoReadRangeTests: XCTestCase {
    func testChunkedReadAndBackwardSeek() throws {
        let end = try XCTUnwrap(VideoReadRange.end(start: 90, length: 0, all: true, size: 524_400))
        XCTAssertEqual(VideoReadRange.chunkLength(offset: 90, end: end), 262_144)
        XCTAssertEqual(VideoReadRange.chunkLength(offset: 524_378, end: end), 22)
        XCTAssertEqual(VideoReadRange.chunkLength(offset: end, end: end), 0)
        let seek = try XCTUnwrap(VideoReadRange.end(start: 3, length: 100, all: false, size: end))
        XCTAssertEqual(VideoReadRange.chunkLength(offset: 3, end: seek), 100)
        XCTAssertNil(VideoReadRange.chunkLength(offset: 524_378, end: seek))
    }

    func testEndOfFileAndSeek() {
        XCTAssertEqual(VideoReadRange.end(start: 7, length: 2, all: false, size: 15), 9)
        XCTAssertEqual(VideoReadRange.end(start: 7, length: 2, all: true, size: 15), 15)
        XCTAssertEqual(VideoReadRange.end(start: 7, length: Int.max, all: false, size: 15), 15)
        XCTAssertEqual(VideoReadRange.end(start: 15, length: 1, all: false, size: 15), 15)
        XCTAssertNil(VideoReadRange.end(start: -1, length: 10, all: false, size: 10))
        XCTAssertNil(VideoReadRange.end(start: 1, length: -1, all: false, size: 10))
        XCTAssertNil(VideoReadRange.end(start: 18, length: 0, all: true, size: 15))
    }
}
