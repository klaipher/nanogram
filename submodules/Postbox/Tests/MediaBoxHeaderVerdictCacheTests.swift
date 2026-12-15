import Foundation
import XCTest
@testable import Postbox

final class MediaBoxHeaderVerdictCacheTests: XCTestCase {
    private var directory: String!

    override func setUp() {
        super.setUp()
        self.directory = NSTemporaryDirectory() + "MediaBoxHeaderVerdictCacheTests-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: self.directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: self.directory)
        super.tearDown()
    }

    private func write(_ name: String, header: Bool, payload: Int, atomically: Bool = true) -> String {
        var data = Data()
        if header {
            data.append(contentsOf: MediaBoxFileCipher.magic)
            data.append(Data(count: Int(MediaBoxFileCipher.headerLength) - MediaBoxFileCipher.magic.count))
        } else {
            data.append(Data(repeating: 0x41, count: Int(MediaBoxFileCipher.headerLength)))
        }
        data.append(Data(repeating: 0x42, count: payload))
        let path = self.directory + "/" + name
        try? data.write(to: URL(fileURLWithPath: path), options: atomically ? [.atomic] : [])
        return path
    }

    func testVerdictIsProbedOncePerFileVersion() {
        let path = self.write("a", header: true, payload: 100)
        let cache = MediaBoxHeaderVerdictCache()
        XCTAssertEqual(mediaBoxContentSize(path, cache: cache), 100)
        XCTAssertEqual(mediaBoxContentSize(path, cache: cache), 100)
        XCTAssertEqual(cache.count, 1)
        var probes = 0
        var value = stat()
        XCTAssertEqual(lstat(path, &value), 0)
        _ = cache.hasHeader(identity: MediaBoxFileIdentity(value), probe: { probes += 1; return false })
        XCTAssertEqual(probes, 0, "the identity is already known")
    }

    func testRewriteWithTheSameSizeIsProbedAgain() {
        let path = self.write("b", header: true, payload: 100)
        let cache = MediaBoxHeaderVerdictCache()
        let headerLength = MediaBoxFileCipher.headerLength
        XCTAssertEqual(mediaBoxContentSize(path, cache: cache), 100)
        // Same size, no header: atomic replace gives a new inode.
        _ = self.write("b", header: false, payload: 100)
        XCTAssertEqual(mediaBoxContentSize(path, cache: cache), 100 + headerLength)
        // Same size, rewritten in place (same inode): the change time moves.
        Thread.sleep(forTimeInterval: 0.01)
        _ = self.write("b", header: true, payload: 100, atomically: false)
        XCTAssertEqual(mediaBoxContentSize(path, cache: cache), 100)
    }

    func testSmallFilesAndMissingFilesNeedNoProbe() {
        let cache = MediaBoxHeaderVerdictCache()
        let small = self.directory + "/small"
        FileManager.default.createFile(atPath: small, contents: Data(count: 3))
        XCTAssertEqual(mediaBoxContentSize(small, cache: cache), 3)
        XCTAssertNil(mediaBoxContentSize(self.directory + "/missing", cache: cache))
        XCTAssertEqual(cache.count, 0)
    }

    func testCacheIsBounded() {
        let cache = MediaBoxHeaderVerdictCache(capacity: 3)
        for index in 0 ..< 20 {
            let path = self.write("f\(index)", header: index % 2 == 0, payload: index + 1)
            XCTAssertEqual(mediaBoxContentSize(path, cache: cache), index % 2 == 0 ? Int64(index + 1) : Int64(index + 1) + MediaBoxFileCipher.headerLength)
            XCTAssertLessThanOrEqual(cache.count, 3)
        }
    }

    func testConcurrentLookupsAgree() {
        let withHeader = self.write("h", header: true, payload: 10)
        let plain = self.write("p", header: false, payload: 10)
        let cache = MediaBoxHeaderVerdictCache(capacity: 4)
        let expectedPlain = 10 + MediaBoxFileCipher.headerLength
        DispatchQueue.concurrentPerform(iterations: 200) { _ in
            XCTAssertEqual(mediaBoxContentSize(withHeader, cache: cache), 10)
            XCTAssertEqual(mediaBoxContentSize(plain, cache: cache), expectedPlain)
        }
    }

    func testFailedProbeIsNotCached() {
        let cache = MediaBoxHeaderVerdictCache()
        let path = self.write("n", header: true, payload: 10)
        var value = stat()
        XCTAssertEqual(lstat(path, &value), 0)
        let identity = MediaBoxFileIdentity(value)
        XCTAssertFalse(cache.hasHeader(identity: identity, probe: { nil }))
        XCTAssertEqual(cache.count, 0)
        XCTAssertTrue(cache.hasHeader(identity: identity, probe: { true }), "the next lookup probes again")
        XCTAssertEqual(cache.count, 1)
    }

    func testProbeOfAMissingOrShortFileIsNil() {
        XCTAssertNil(mediaBoxFileHeaderProbe(path: self.directory + "/missing"))
        let short = self.directory + "/short"
        FileManager.default.createFile(atPath: short, contents: Data(count: MediaBoxFileCipher.magic.count - 1))
        XCTAssertNil(mediaBoxFileHeaderProbe(path: short))
        XCTAssertEqual(mediaBoxFileHeaderProbe(path: self.write("full", header: true, payload: 1)), true)
        XCTAssertEqual(mediaBoxFileHeaderProbe(path: self.write("plain", header: false, payload: 1)), false)
    }

    func testMissingFileAtProbeTimeIsNotRememberedThroughContentSize() {
        let cache = MediaBoxHeaderVerdictCache()
        let path = self.write("gone", header: true, payload: 100)
        var value = stat()
        XCTAssertEqual(lstat(path, &value), 0)
        let identity = MediaBoxFileIdentity(value)
        try? FileManager.default.removeItem(atPath: path)
        XCTAssertFalse(cache.hasHeader(identity: identity, probe: { mediaBoxFileHeaderProbe(path: path) }))
        XCTAssertEqual(cache.count, 0)
    }

    func testVerdictIsNotCachedWhenTheFileChangedDuringTheProbe() {
        let cache = MediaBoxHeaderVerdictCache()
        let path = self.write("c", header: true, payload: 100)
        var value = stat()
        XCTAssertEqual(lstat(path, &value), 0)
        let before = MediaBoxFileIdentity(value)
        _ = self.write("c", header: false, payload: 200)
        var after = stat()
        XCTAssertEqual(lstat(path, &after), 0)
        XCTAssertTrue(cache.hasHeader(identity: before, probe: { true }, current: { MediaBoxFileIdentity(after) }))
        XCTAssertEqual(cache.count, 0)
        XCTAssertTrue(cache.hasHeader(identity: before, probe: { true }, current: { before }))
        XCTAssertEqual(cache.count, 1)
    }
}
