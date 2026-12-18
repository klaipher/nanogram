import Foundation
import XCTest
import SwiftSignalKit
import AnimationCache
@testable import DCTAnimationCacheImpl

final class DCTAnimationCacheFailureTests: XCTestCase {
    private let root = DCTAnimationCacheTestSupport.makeTempDirectory()
    private let size = CGSize(width: 32, height: 32)

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: self.root)
        try? FileManager.default.removeItem(atPath: self.root + "-temp")
        super.tearDown()
    }

    private static func writeFrame(_ options: AnimationCacheFetchOptions) -> Disposable {
        options.writer.add(with: { surface in
            memset(surface.argb, 0x7f, surface.length)
            return 1.0
        }, proposedWidth: 32, proposedHeight: 32, insertKeyframe: true)
        options.writer.finish()
        return EmptyDisposable
    }

    private func assertFinalFailure(_ cache: AnimationCache, fetch: @escaping (AnimationCacheFetchOptions) -> Disposable) {
        let done = expectation(description: "failed item completes")
        let events = Atomic<[Bool]>(value: [])
        let request = cache.get(sourceId: "item", size: self.size, fetch: fetch).start(next: { result in
            XCTAssertNil(result.item)
            let _ = events.modify { $0 + [result.isFinal] }
        }, completed: {
            done.fulfill()
        })
        wait(for: [done], timeout: 5)
        request.dispose()
        XCTAssertEqual(events.with { $0 }, [false, true])
    }

    func testWriterOpenFailureAllowsFreshRequestForTheSameKey() throws {
        let temp = self.root + "/missing"
        let cache = DCTAnimationCacheImpl(basePath: self.root, allocateTempFile: {
            return temp + "/" + UUID().uuidString
        }, updateStorageStats: { _, _ in })
        self.assertFinalFailure(cache, fetch: DCTAnimationCacheTestSupport.failingFetch)
        try FileManager.default.createDirectory(atPath: temp, withIntermediateDirectories: true)
        let retry = DCTAnimationCacheTestSupport.getItem(cache: cache, sourceId: "item", width: 32, height: 32, timeout: 5, fetch: Self.writeFrame)
        XCTAssertEqual(retry?.numFrames, 1)
    }

    func testEmptyWriterCompletesLiveWaitersOnly() throws {
        let cache = DCTAnimationCacheTestSupport.makeCache(basePath: self.root)
        let joined = expectation(description: "three subscribers joined")
        joined.expectedFulfillmentCount = 3
        let done = expectation(description: "live subscribers completed")
        done.expectedFulfillmentCount = 2
        let writer = Atomic<AnimationCacheItemWriter?>(value: nil)
        let requests = (0 ..< 3).map { index in
            return cache.get(sourceId: "item", size: self.size, fetch: { options in
                XCTAssertNil(writer.swap(options.writer))
                return EmptyDisposable
            }).start(next: { result in
                XCTAssertNil(result.item)
                if result.isFinal {
                    XCTAssertNotEqual(index, 0)
                } else {
                    joined.fulfill()
                }
            }, completed: {
                XCTAssertNotEqual(index, 0)
                done.fulfill()
            })
        }
        defer { requests.forEach { $0.dispose() } }
        wait(for: [joined], timeout: 5)
        requests[0].dispose()
        let active = try XCTUnwrap(writer.with { $0 })
        active.finish()
        wait(for: [done], timeout: 5)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: self.root + "-temp"), [])
    }

    func testDuplicateFinishCannotSupersedeSuccessfulStore() {
        let cache = DCTAnimationCacheTestSupport.makeCache(basePath: self.root)
        let item = DCTAnimationCacheTestSupport.getItem(cache: cache, sourceId: "item", width: 32, height: 32, timeout: 5, fetch: { options in
            let disposable = Self.writeFrame(options)
            options.writer.finish()
            return disposable
        })
        XCTAssertEqual(item?.numFrames, 1)
        let hit = DCTAnimationCacheTestSupport.getItem(cache: cache, sourceId: "item", width: 32, height: 32, timeout: 5, fetch: DCTAnimationCacheTestSupport.failingFetch)
        XCTAssertEqual(hit?.numFrames, 1)
    }

    func testStoreFailureDiscardsCompletedFilesForFullItemAndPreview() throws {
        let cache = DCTAnimationCacheTestSupport.makeCache(basePath: self.root)
        let path = DCTAnimationCacheTestSupport.itemPath(basePath: self.root, sourceId: "item", width: 32, height: 32)
        let shard = (path as NSString).deletingLastPathComponent
        try Data([1]).write(to: URL(fileURLWithPath: shard))
        self.assertFinalFailure(cache, fetch: Self.writeFrame)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: self.root + "-temp"), [])

        let queue = Queue()
        let results = Atomic<[Bool]>(value: [])
        let preview = cache.getFirstFrame(queue: queue, sourceId: "item", size: self.size, fetch: Self.writeFrame, completion: { result in
            XCTAssertNil(result.item)
            let _ = results.modify { $0 + [result.isFinal] }
        })
        queue.sync {}
        preview.dispose()
        XCTAssertEqual(results.with { $0 }, [false, true])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: self.root + "-temp"), [])
    }

    func testFailedMoveKeepsExistingDirectoryAndDiscardsTempFile() throws {
        let cache = DCTAnimationCacheTestSupport.makeCache(basePath: self.root)
        let path = DCTAnimationCacheTestSupport.itemPath(basePath: self.root, sourceId: "item", width: 32, height: 32)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        self.assertFinalFailure(cache, fetch: Self.writeFrame)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: self.root + "-temp"), [])
    }

    func testEvictionBeforeReopeningFinishesRequest() {
        let root = self.root
        let cache = DCTAnimationCacheImpl(basePath: root, allocateTempFile: {
            return root + "/" + UUID().uuidString
        }, updateStorageStats: { path, _ in
            try? FileManager.default.removeItem(atPath: path)
        })
        self.assertFinalFailure(cache, fetch: Self.writeFrame)
    }
}
