import XCTest
import UIKit
import Postbox
import SwiftSignalKit
import TelegramCore
@testable import UniversalMediaPlayer

/// A chat video's first frame and a gallery scrub preview each make a `UniversalSoftwareVideoSource` that does not
/// fetch the file header itself. Device snapshots showed several of their threads parked in the first header read of
/// videos nobody was downloading. The source now starts its thread only once the first bytes are on disk.
final class UniversalSoftwareVideoSourceStartTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("UniversalSoftwareVideoSourceStartTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }

    private func mediaBox(in directory: URL) -> MediaBox {
        let mediaBox = MediaBox(basePath: directory.path, isMainProcess: true)
        self.addTeardownBlock {
            mediaBox.dataQueue.sync {}
            for storageBox in [mediaBox.storageBox, mediaBox.cacheStorageBox] {
                let semaphore = DispatchSemaphore(value: 0)
                let disposable = storageBox.get(ids: []).start(completed: {
                    semaphore.signal()
                })
                let _ = semaphore.wait(timeout: .now() + 10.0)
                disposable.dispose()
            }
        }
        return mediaBox
    }

    func testCachedFirstFrameWithoutUsableSizeCompletesWithoutData() throws {
        let mediaBox = self.mediaBox(in: try self.temporaryDirectory())
        for size in [nil, Int64(0), Int64(-1)] {
            let resource = LocalFileMediaResource(fileId: 4, size: size)
            let done = expectation(description: "no size available for first frame")
            let request = UniversalSoftwareVideoSource.cachedFirstFrame(mediaBox: mediaBox, resource: resource).start(next: { _ in
                XCTFail("An unavailable frame must not populate the cache")
            }, completed: {
                done.fulfill()
            })
            wait(for: [done], timeout: 5)
            request.dispose()
        }
    }

    func testCachedFirstFrameOfCompleteVideoEmitsJPEGAndDone() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: try MediaTestSupport.resourcePath("h264_709", "mp4")))
        let mediaBox = self.mediaBox(in: try self.temporaryDirectory())
        let resource = LocalFileMediaResource(fileId: 5, size: Int64(data.count))
        mediaBox.storeResourceData(resource.id, data: data, synchronous: true)
        let done = expectation(description: "frame encoded")
        let events = Atomic<[String]>(value: [])
        let request = UniversalSoftwareVideoSource.cachedFirstFrame(mediaBox: mediaBox, resource: resource).start(next: { result in
            switch result {
            case let .data(bytes):
                XCTAssertEqual(Array(bytes.prefix(2)), [0xff, 0xd8])
                let _ = events.modify { $0 + ["jpeg"] }
            case .done:
                let _ = events.modify { $0 + ["done"] }
            default:
                XCTFail("Unexpected cache result")
            }
        }, completed: {
            done.fulfill()
        })
        wait(for: [done], timeout: 10)
        request.dispose()
        XCTAssertEqual(events.with { $0 }, ["jpeg", "done"])
    }

    func testNoThreadStartsWhileTheFileHasNoBytes() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: try MediaTestSupport.resourcePath("h264_709", "mp4")))
        let mediaBox = self.mediaBox(in: try self.temporaryDirectory())
        let resource = LocalFileMediaResource(fileId: 1, size: Int64(data.count))

        let source = UniversalSoftwareVideoSource(mediaBox: mediaBox, source: .direct(resource: resource, size: Int64(data.count)))
        let taken = self.expectation(description: "the first frame is taken")
        let image = Atomic<UIImage?>(value: nil)
        let disposable = source.takeFrame(at: 0.0).start(next: { result in
            if case let .image(value) = result {
                let _ = image.swap(value)
                taken.fulfill()
            }
        })

        // The availability check runs on the media box's data queue.
        mediaBox.dataQueue.sync {}
        XCTAssertFalse(source.hasStartedThread, "no decoding thread waits for bytes nobody is fetching")

        // The bytes arrive as a fetch delivers them, through the file context that notifies range subscribers.
        // (`storeResourceData(_:data:)` writes the complete file past the context: a waiting subscriber, the gate's or
        // upstream's first header read alike, is not told.)
        mediaBox.storeResourceData(resource.id, range: 0 ..< Int64(data.count), data: data)
        self.wait(for: [taken], timeout: 10.0)
        XCTAssertTrue(source.hasStartedThread)
        XCTAssertNotNil(image.with({ $0 }), "the frame comes once the bytes arrive")
        disposable.dispose()
    }

    func testSourceReleasedBeforeTheBytesArriveStartsNothing() throws {
        let mediaBox = self.mediaBox(in: try self.temporaryDirectory())
        let resource = LocalFileMediaResource(fileId: 2, size: 4096)

        var source: UniversalSoftwareVideoSource? = UniversalSoftwareVideoSource(mediaBox: mediaBox, source: .direct(resource: resource, size: 4096))
        let weakSource = { [weak source] in source }
        mediaBox.dataQueue.sync {}
        XCTAssertEqual(source?.hasStartedThread, false)
        source = nil
        XCTAssertNil(weakSource(), "the availability wait does not keep the source alive")

        // Bytes that arrive after the owner went start no thread and do not crash.
        mediaBox.storeResourceData(resource.id, data: Data(count: 4096), synchronous: true)
        mediaBox.dataQueue.sync {}
    }

    func testCompleteFileStartsAtOnce() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: try MediaTestSupport.resourcePath("h264_709", "mp4")))
        let mediaBox = self.mediaBox(in: try self.temporaryDirectory())
        let resource = LocalFileMediaResource(fileId: 3, size: Int64(data.count))
        mediaBox.storeResourceData(resource.id, data: data, synchronous: true)

        let source = UniversalSoftwareVideoSource(mediaBox: mediaBox, source: .direct(resource: resource, size: Int64(data.count)))
        let ready = self.expectation(description: "the source is ready")
        let disposable = (source.ready |> filter { $0 } |> take(1)).start(next: { _ in
            ready.fulfill()
        })
        self.wait(for: [ready], timeout: 10.0)
        XCTAssertTrue(source.hasStartedThread)
        disposable.dispose()
    }
}
