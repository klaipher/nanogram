import Foundation
import XCTest
import SwiftSignalKit
import AnimationCache
@testable import DCTAnimationCacheImpl

final class DCTFirstFrameCancellationTests: XCTestCase {
    private let size = CGSize(width: 32, height: 32)
    private let directory = DCTAnimationCacheTestSupport.makeTempDirectory()

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: self.directory)
        try? FileManager.default.removeItem(atPath: self.directory + "-temp")
        super.tearDown()
    }

    func testDisposedQueueBacklogNeverStartsFetchOrDeliversPlaceholder() {
        let cache = DCTAnimationCacheTestSupport.makeCache(basePath: self.directory)
        let queue = Queue()
        let fetches = Atomic<Int>(value: 0)
        let deliveries = Atomic<Int>(value: 0)
        queue.queue.suspend()
        for i in 0 ..< 32 {
            let disposable = cache.getFirstFrame(queue: queue, sourceId: "dropped-\(i)", size: self.size, fetch: { _ in
                let _ = fetches.modify { $0 + 1 }
                return EmptyDisposable
            }, completion: { _ in
                let _ = deliveries.modify { $0 + 1 }
            })
            disposable.dispose()
        }
        let active = cache.getFirstFrame(queue: queue, sourceId: "live", size: self.size, fetch: { _ in
            let _ = fetches.modify { $0 + 1 }
            return EmptyDisposable
        }, completion: { _ in
            let _ = deliveries.modify { $0 + 1 }
        })
        queue.queue.resume()
        queue.sync {}
        active.dispose()
        XCTAssertEqual(fetches.with { $0 }, 1)
        XCTAssertEqual(deliveries.with { $0 }, 1)
    }

    func testCancellingStartedPreviewStopsWriterAndReleasesUnfinishedFile() throws {
        let cache = DCTAnimationCacheTestSupport.makeCache(basePath: self.directory)
        let queue = Queue()
        let writer = Atomic<AnimationCacheItemWriter?>(value: nil)
        let cancellations = Atomic<Int>(value: 0)
        let disposable = cache.getFirstFrame(queue: queue, sourceId: "started", size: self.size, fetch: { options in
            let _ = writer.swap(options.writer)
            return ActionDisposable {
                let _ = cancellations.modify { $0 + 1 }
            }
        }, completion: { _ in })
        queue.sync {}
        XCTAssertEqual(writer.with { $0?.isCancelled }, false)
        let temp = self.directory + "-temp"
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temp).count, 1)
        disposable.dispose()
        disposable.dispose()
        XCTAssertEqual(cancellations.with { $0 }, 1)
        XCTAssertEqual(writer.with { $0?.isCancelled }, true)
        let _ = writer.swap(nil)
        queue.sync {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temp), [])
    }

    func testDisposeFromIntermediateCallbackPreventsFetch() {
        let cache = DCTAnimationCacheTestSupport.makeCache(basePath: self.directory)
        let queue = Queue()
        let request = MetaDisposable()
        let intermediate = Atomic<Int>(value: 0)
        let fetches = Atomic<Int>(value: 0)
        queue.queue.suspend()
        request.set(cache.getFirstFrame(queue: queue, sourceId: "cancel-at-miss", size: self.size, fetch: { _ in
            let _ = fetches.modify { $0 + 1 }
            return EmptyDisposable
        }, completion: { result in
            if !result.isFinal {
                let _ = intermediate.modify { $0 + 1 }
                request.dispose()
            }
        }))
        queue.queue.resume()
        queue.sync {}
        XCTAssertEqual(intermediate.with { $0 }, 1)
        XCTAssertEqual(fetches.with { $0 }, 0)
    }

    func testDisposalDuringFetchIsVisibleBeforeFetchReturns() {
        let cache = DCTAnimationCacheTestSupport.makeCache(basePath: self.directory)
        let queue = Queue()
        let request = MetaDisposable()
        let stopped = Atomic<Bool>(value: false)
        let disposals = Atomic<Int>(value: 0)
        let finals = Atomic<Int>(value: 0)
        queue.queue.suspend()
        request.set(cache.getFirstFrame(queue: queue, sourceId: "dispose-during-fetch", size: self.size, fetch: { options in
            request.dispose()
            let _ = stopped.swap(options.writer.isCancelled)
            options.writer.finish()
            return ActionDisposable {
                let _ = disposals.modify { $0 + 1 }
            }
        }, completion: { result in
            if result.isFinal {
                let _ = finals.modify { $0 + 1 }
            }
        }))
        queue.queue.resume()
        queue.sync {}
        XCTAssertTrue(stopped.with { $0 })
        XCTAssertEqual(disposals.with { $0 }, 1)
        XCTAssertEqual(finals.with { $0 }, 0)
    }

    func testLiveFailedPreviewStillReportsFinalFailure() {
        let cache = DCTAnimationCacheTestSupport.makeCache(basePath: self.directory)
        let queue = Queue()
        let failed = Atomic<Int>(value: 0)
        let request = cache.getFirstFrame(queue: queue, sourceId: "empty", size: self.size, fetch: { options in
            options.writer.finish()
            return EmptyDisposable
        }, completion: { result in
            if result.isFinal && result.item == nil {
                let _ = failed.modify { $0 + 1 }
            }
        })
        queue.sync {}
        request.dispose()
        XCTAssertEqual(failed.with { $0 }, 1)
    }
}
