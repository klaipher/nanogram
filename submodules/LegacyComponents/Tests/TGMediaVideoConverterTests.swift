import AVFoundation
import LegacyComponents
import SSignalKit
import XCTest

private final class PendingVideoSource: NSObject, AVAssetResourceLoaderDelegate {
    let started = XCTestExpectation(description: "AVFoundation requested the asset")
    private var pending: [AVAssetResourceLoadingRequest] = []
    private var released = false

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if self.released {
            request.finishLoading(with: CocoaError(.fileReadCorruptFile))
        } else {
            if self.pending.isEmpty {
                self.started.fulfill()
            }
            self.pending.append(request)
        }
        return true
    }

    func failRequests() {
        self.released = true
        for request in self.pending where !request.isFinished && !request.isCancelled {
            request.finishLoading(with: CocoaError(.fileReadCorruptFile))
        }
        self.pending.removeAll()
    }
}

final class TGMediaVideoConverterTests: XCTestCase {
    func testEmptyCompositionFailsWithoutRemovingExistingOutput() throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        let original = Data("existing".utf8)
        try original.write(to: output)
        defer { try? FileManager.default.removeItem(at: output) }

        let failed = expectation(description: "missing video track")
        failed.assertForOverFulfill = true
        let signal = try XCTUnwrap(TGMediaVideoConverter.convert(AVMutableComposition(), adjustments: nil, path: output.path, watcher: nil, entityRenderer: nil))
        let disposable = signal.start(next: { _ in
            XCTFail("unexpected result")
        }, error: { error in
            XCTAssertNotNil(error)
            XCTAssertFalse(Thread.isMainThread)
            failed.fulfill()
        }, completed: {
            XCTFail("unexpected completion")
        })
        defer { disposable?.dispose() }
        wait(for: [failed], timeout: 5)
        XCTAssertEqual(try Data(contentsOf: output), original)
    }

    func testCancelledLoadDoesNotPublishAnErrorOrCreateOutput() throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        let source = PendingVideoSource()
        let url = try XCTUnwrap(URL(string: "nanogram-converter-test://local/\(UUID().uuidString).mov"))
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(source, queue: .main)
        defer {
            source.failRequests()
            asset.resourceLoader.setDelegate(nil, queue: nil)
        }
        let unexpected = expectation(description: "cancelled subscriber")
        unexpected.isInverted = true
        let signal = try XCTUnwrap(TGMediaVideoConverter.convert(asset, adjustments: nil, path: output.path, watcher: nil, entityRenderer: nil))
        let disposable = signal.start(next: { _ in unexpected.fulfill() }, error: { _ in unexpected.fulfill() }, completed: { unexpected.fulfill() })
        let active = expectation(description: "the active subscriber receives the load error")
        let other = signal.start(next: { _ in XCTFail("unexpected result") }, error: { error in
            XCTAssertNotNil(error)
            active.fulfill()
        }, completed: { XCTFail("unexpected completion") })
        defer { other?.dispose() }
        wait(for: [source.started], timeout: 5)
        disposable?.dispose()
        source.failRequests()
        wait(for: [active], timeout: 5)
        wait(for: [unexpected], timeout: 0.2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }
}
