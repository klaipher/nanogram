import Foundation
import XCTest
import SwiftSignalKit
import AnimationCache
import LottieAnimationCache

final class AnimationCacheWriterSchedulingTests: XCTestCase {
    private final class Writer: AnimationCacheItemWriter {
        let queue = Queue()
        var isCancelled = false
        var finishes = 0

        func add(with drawingBlock: (AnimationCacheItemDrawingSurface) -> Double?, proposedWidth: Int, proposedHeight: Int, insertKeyframe: Bool) {
            XCTFail("No frames expected in this scheduling test")
        }

        func finish() {
            XCTAssertTrue(self.queue.isCurrent())
            self.finishes += 1
        }
    }

    func testCancelledWhileQueuedSkipsDecoderAndFinishesExactlyOnce() {
        let writer = Writer()
        writer.queue.queue.suspend()
        writer.scheduleConversion {
            XCTFail("An already cancelled conversion opened a decoder")
        }
        writer.isCancelled = true
        writer.queue.queue.resume()
        writer.queue.sync {}
        XCTAssertEqual(writer.finishes, 1)
    }

    func testEarlyReturnOnWriterQueueStillFinishesExactlyOnce() {
        let writer = Writer()
        var attempts = 0
        writer.queue.sync {
            writer.scheduleConversion {
                XCTAssertTrue(writer.queue.isCurrent())
                attempts += 1
                return
            }
            XCTAssertEqual(writer.finishes, 1)
        }
        XCTAssertEqual(attempts, 1)
    }

    private enum Failure {
        case missing
    }

    func testTerminalFetchErrorClosesWriterAndReleasesPathObserver() {
        let writer = Writer()
        var released = false
        let paths = Signal<String?, NoError> { subscriber in
            subscriber.putNext(nil)
            return ActionDisposable { released = true }
        }
        let request = fetchAnimationCacheResource(paths: paths, fetch: Signal<Int, Failure>.fail(.missing), writer: writer, convert: { _ in
            XCTFail("No file was delivered")
        })
        writer.queue.sync {}
        XCTAssertEqual(writer.finishes, 1)
        XCTAssertTrue(released)
        request.dispose()
    }

    func testReadyFileWinsOverLateErrorAndDuplicateNotifications() {
        let writer = Writer()
        var converted: [String] = []
        let paths = Signal<String?, NoError> { subscriber in
            subscriber.putNext(nil)
            subscriber.putNext("ready")
            subscriber.putNext("duplicate")
            return EmptyDisposable
        }
        let request = fetchAnimationCacheResource(paths: paths, fetch: Signal<Int, Failure>.fail(.missing), writer: writer, convert: { path in
            converted.append(path)
        })
        writer.queue.sync {}
        XCTAssertEqual(converted, ["ready"])
        XCTAssertEqual(writer.finishes, 0)
        request.dispose()
    }

    func testSuccessfulFetchCanCompleteBeforePathArrives() {
        let writer = Writer()
        var observer: Subscriber<String?, NoError>?
        let paths = Signal<String?, NoError> { subscriber in
            observer = subscriber
            return EmptyDisposable
        }
        var converted: [String] = []
        let request = fetchAnimationCacheResource(paths: paths, fetch: Signal<Int, Failure>.complete(), writer: writer, convert: { path in
            converted.append(path)
        })
        observer?.putNext("file")
        request.dispose()
        observer?.putNext("ignored")
        writer.queue.sync {}
        XCTAssertEqual(converted, ["file"])
        XCTAssertEqual(writer.finishes, 0)
    }
}
