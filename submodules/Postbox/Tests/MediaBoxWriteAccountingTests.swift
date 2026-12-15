import Foundation
import XCTest
import SwiftSignalKit
import DiskWriteAccounting
@testable import Postbox

/// MediaBox and SQLite count what they write (DiskWriteAccounting), by media type and by database, so a MetricKit
/// disk-write report can be matched to its writers. Also: a resource that is only looked at (its status shown, never
/// downloaded) writes nothing; it used to write an empty `<id>_partial.meta` map the moment its file context opened
/// (MetricKit 2026-11-02, 4 of 101 disk-write samples).
final class MediaBoxWriteAccountingTests: XCTestCase {
    private final class TestResource: MediaResource {
        let id: MediaResourceId
        let size: Int64?

        init(_ id: String, size: Int64?) {
            self.id = MediaResourceId(id)
            self.size = size
        }

        var streamable: Bool {
            return true
        }

        var headerSize: Int32 {
            return 0
        }

        func isEqual(to: MediaResource) -> Bool {
            return (to as? TestResource)?.id == self.id
        }
    }

    private static let tempBoxInitialized: Bool = {
        TempBox.initializeShared(basePath: NSTemporaryDirectory() + "MediaBoxWriteAccountingTests-TempBox", processType: "tests", launchSpecificId: Int64(Date().timeIntervalSince1970 * 1000))
        return true
    }()

    private var basePath: String!
    private var mediaBox: MediaBox!

    override func setUp() {
        super.setUp()
        XCTAssertTrue(MediaBoxWriteAccountingTests.tempBoxInitialized)
        self.basePath = NSTemporaryDirectory() + "MediaBoxWriteAccountingTests-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: self.basePath, withIntermediateDirectories: true)
        self.mediaBox = MediaBox(basePath: self.basePath, isMainProcess: false)
    }

    override func tearDown() {
        self.mediaBox.dataQueue.sync {}
        for storageBox in [self.mediaBox.storageBox, self.mediaBox.cacheStorageBox] {
            let semaphore = DispatchSemaphore(value: 0)
            let disposable = storageBox.get(ids: []).start(completed: {
                semaphore.signal()
            })
            let _ = semaphore.wait(timeout: .now() + 10.0)
            disposable.dispose()
        }
        self.mediaBox = nil
        let _ = try? FileManager.default.removeItem(atPath: self.basePath)
        super.tearDown()
    }

    private func payload(_ count: Int) -> Data {
        return Data((0 ..< count).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    }

    /// A fetcher that serves `data` in parts of `partSize` bytes for whatever ranges are asked.
    private func installFetcher(data: Data, partSize: Int) {
        self.mediaBox.fetchResource = { _, ranges, _ in
            return ranges
            |> castError(MediaResourceDataFetchError.self)
            |> take(1)
            |> mapToSignal { ranges -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError> in
                return Signal { subscriber in
                    for (range, _) in ranges {
                        var offset = Int(range.lowerBound)
                        while offset < min(Int(range.upperBound), data.count) {
                            let end = min(offset + partSize, data.count)
                            subscriber.putNext(.dataPart(resourceOffset: Int64(offset), data: data.subdata(in: offset ..< end), range: 0 ..< Int64(end - offset), complete: end == data.count))
                            offset = end
                        }
                    }
                    return EmptyDisposable
                }
            }
        }
    }

    private func fetchRange(_ resource: TestResource, _ range: Range<Int64>, contentType: UInt8) {
        let parameters = MediaResourceFetchParameters(tag: nil, info: nil, location: nil, contentType: contentType, isRandomAccessAllowed: true)
        let done = self.expectation(description: "fetched")
        done.assertForOverFulfill = false
        let disposable = self.mediaBox.fetchedResourceData(resource, in: range, parameters: parameters).start(error: { _ in
            done.fulfill()
        }, completed: {
            done.fulfill()
        })
        self.wait(for: [done], timeout: 10.0)
        disposable.dispose()
        self.mediaBox.dataQueue.sync {}
    }

    /// A fetcher that serves the fixed `window` of `data` in 16 KB parts whatever is asked, as a ranged fetch that
    /// overlaps what an earlier one stored does.
    private func installWindowFetcher(data: Data, window: Range<Int>) {
        self.mediaBox.fetchResource = { _, ranges, _ in
            return ranges
            |> castError(MediaResourceDataFetchError.self)
            |> take(1)
            |> mapToSignal { _ -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError> in
                return Signal { subscriber in
                    var offset = window.lowerBound
                    while offset < window.upperBound {
                        let end = min(offset + 16 * 1024, window.upperBound)
                        subscriber.putNext(.dataPart(resourceOffset: Int64(offset), data: data.subdata(in: offset ..< end), range: 0 ..< Int64(end - offset), complete: false))
                        offset = end
                    }
                    return EmptyDisposable
                }
            }
        }
    }

    func testAFetchPartOverRangesAlreadyStoredIsNotWrittenAgain() throws {
        let data = self.payload(100_000)
        let resource = TestResource("video-overlap", size: Int64(data.count))
        let before = DiskWriteAccounting.shared.bytesWritten("mediaBox.video")
        self.installWindowFetcher(data: data, window: 0 ..< 32_768)
        self.fetchRange(resource, 0 ..< 30_000, contentType: 2)
        XCTAssertEqual(DiskWriteAccounting.shared.bytesWritten("mediaBox.video") - before, 32_768)

        // The second fetch's parts cover 16,384 ..< 49,152, half of it stored already.
        self.installWindowFetcher(data: data, window: 16_384 ..< 49_152)
        self.fetchRange(resource, 30_000 ..< 49_152, contentType: 2)
        XCTAssertEqual(DiskWriteAccounting.shared.bytesWritten("mediaBox.video") - before, 49_152, "only the 16,384 new bytes are written")

        // What is read back is still the resource's bytes.
        let read = self.expectation(description: "read")
        var result: Data?
        let disposable = self.mediaBox.resourceData(resource, size: Int64(data.count), in: 0 ..< 49_152, mode: .partial).start(next: { value, _ in
            result = value
            read.fulfill()
        })
        self.wait(for: [read], timeout: 10.0)
        disposable.dispose()
        XCTAssertEqual(result, data.subdata(in: 0 ..< 49_152))
    }

    /// A fetcher that serves one part: `data` as given, its `range` the bytes to use, placed at `resourceOffset`.
    private func installPartFetcher(resourceOffset: Int64, data: Data, range: Range<Int64>) {
        self.mediaBox.fetchResource = { _, ranges, _ in
            return ranges
            |> castError(MediaResourceDataFetchError.self)
            |> take(1)
            |> mapToSignal { _ -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError> in
                return Signal { subscriber in
                    subscriber.putNext(.dataPart(resourceOffset: resourceOffset, data: data, range: range, complete: false))
                    return EmptyDisposable
                }
            }
        }
    }

    /// A part that straddles the stored edge, from a data buffer whose range does not start at 0: the listed bytes are
    /// kept, the new ones are written from the right place of the buffer. The second fetch carries other bytes, so the
    /// read-back tells a skipped range from an overwritten one.
    func testAPartStraddlingTheStoredEdgeWritesOnlyTheNewBytesFromTheRightOffset() throws {
        let first = self.payload(100_000)
        let other = Data(first.map { $0 ^ 0xFF })
        let resource = TestResource("video-straddle", size: Int64(first.count))
        let before = DiskWriteAccounting.shared.bytesWritten("mediaBox.video")
        self.installPartFetcher(resourceOffset: 0, data: first.subdata(in: 0 ..< 24_000), range: 0 ..< 24_000)
        self.fetchRange(resource, 0 ..< 24_000, contentType: 2)
        XCTAssertEqual(DiskWriteAccounting.shared.bytesWritten("mediaBox.video") - before, 24_000)

        // The part covers 20,000 ..< 36,000 of the resource and sits at 4,000 ..< 20,000 of its buffer (the buffer's first
        // 4,000 bytes are not part of it). The map lists 0 ..< 24,000.
        var buffer = Data(count: 4_000)
        buffer.append(other.subdata(in: 20_000 ..< 36_000))
        self.installPartFetcher(resourceOffset: 20_000, data: buffer, range: 4_000 ..< 20_000)
        self.fetchRange(resource, 24_000 ..< 36_000, contentType: 2)
        XCTAssertEqual(DiskWriteAccounting.shared.bytesWritten("mediaBox.video") - before, 36_000, "only the 12,000 new bytes are written")

        let read = self.expectation(description: "read")
        var result: Data?
        let disposable = self.mediaBox.resourceData(resource, size: Int64(first.count), in: 0 ..< 36_000, mode: .partial).start(next: { value, _ in
            result = value
            read.fulfill()
        })
        self.wait(for: [read], timeout: 10.0)
        disposable.dispose()
        var expected = first.subdata(in: 0 ..< 24_000)
        expected.append(other.subdata(in: 24_000 ..< 36_000))
        XCTAssertEqual(result, expected, "the listed 20,000 ..< 24,000 must keep the first fetch's bytes and 24,000 ..< 36,000 come from the second")
    }

    func testDownloadedBytesAreCountedOnceUnderTheirMediaType() {
        let data = self.payload(100_000)
        self.installFetcher(data: data, partSize: 16 * 1024)
        let resource = TestResource("video-1", size: Int64(data.count))

        let videoBefore = DiskWriteAccounting.shared.bytesWritten("mediaBox.video")
        let stickerBefore = DiskWriteAccounting.shared.bytesWritten("mediaBox.sticker")
        self.fetchRange(resource, 0 ..< 40_000, contentType: 2)

        // The fetcher's parts cover 0 ..< 49,152 (three whole parts).
        XCTAssertEqual(DiskWriteAccounting.shared.bytesWritten("mediaBox.video") - videoBefore, 49_152)
        XCTAssertEqual(DiskWriteAccounting.shared.bytesWritten("mediaBox.sticker") - stickerBefore, 0)

        let sticker = TestResource("sticker-1", size: 1000)
        self.installFetcher(data: self.payload(1000), partSize: 16 * 1024)
        self.fetchRange(sticker, 0 ..< 1000, contentType: 6)
        XCTAssertEqual(DiskWriteAccounting.shared.bytesWritten("mediaBox.sticker") - stickerBefore, 1000)
    }

    func testStoredRangesAndCachedRepresentationsAreCounted() {
        let id = MediaResourceId("stored-1")
        let untypedBefore = DiskWriteAccounting.shared.bytesWritten("mediaBox.untyped")
        let representationBefore = DiskWriteAccounting.shared.bytesWritten(DiskWriteCategory.mediaBoxCachedRepresentation)

        let status = self.mediaBox.resourceStatus(id, resourceSize: 10_000).start(next: { _ in })
        self.mediaBox.storeResourceData(id, range: 0 ..< 4000, data: self.payload(4000))
        self.mediaBox.dataQueue.sync {}
        status.dispose()
        XCTAssertEqual(DiskWriteAccounting.shared.bytesWritten("mediaBox.untyped") - untypedBefore, 4000)

        let stored = self.expectation(description: "stored")
        self.mediaBox.storeCachedResourceRepresentation("stored-1", representationId: "thumb", keepDuration: .general, data: self.payload(300), completion: { _ in
            stored.fulfill()
        })
        self.wait(for: [stored], timeout: 10.0)
        XCTAssertEqual(DiskWriteAccounting.shared.bytesWritten(DiskWriteCategory.mediaBoxCachedRepresentation) - representationBefore, 300)
    }

    func testAResourceThatIsOnlyLookedAtWritesNoFiles() {
        let id = MediaResourceId("looked-at")
        let paths = self.mediaBox.storePathsForId(id)
        let mapBefore = DiskWriteAccounting.shared.snapshot().writes[DiskWriteCategory.mediaBoxMap] ?? 0

        let reported = self.expectation(description: "status")
        reported.assertForOverFulfill = false
        let status = self.mediaBox.resourceStatus(id, resourceSize: 10_000).start(next: { _ in
            reported.fulfill()
        })
        self.wait(for: [reported], timeout: 10.0)
        self.mediaBox.dataQueue.sync {}

        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.partial + ".meta"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.partial))
        status.dispose()
        self.mediaBox.dataQueue.sync {}
        self.mediaBox.dataQueue.sync {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.partial + ".meta"))
        XCTAssertEqual(DiskWriteAccounting.shared.snapshot().writes[DiskWriteCategory.mediaBoxMap] ?? 0, mapBefore)
    }

    func testAPartialResourceStillGetsItsMapOnceItHasData() throws {
        let id = MediaResourceId("partial-with-data")
        let paths = self.mediaBox.storePathsForId(id)
        // The store opens the file context, writes and releases it; the context closes on the data queue.
        self.mediaBox.storeResourceData(id, range: 0 ..< 1000, data: self.payload(1000))
        self.mediaBox.dataQueue.sync {}
        self.mediaBox.dataQueue.sync {}

        // The context closed with an unsaved write, so the map reached the disk then.
        let map = try MediaBoxFileMap.read(manager: MediaBoxFileManager(queue: nil), path: paths.partial + ".meta")
        XCTAssertEqual(map.ranges.ranges.map { $0 }, [0 ..< 1000])
        XCTAssertTrue(self.mediaBox.internal_resourceDataIsCached(id: id, size: 10_000, in: 0 ..< 1000))
    }
}
