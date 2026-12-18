import AVFoundation
import SwiftSignalKit
import XCTest
@testable import UniversalMediaPlayer

final class MediaPlayerNodeDeliveryTests: XCTestCase {
    @MainActor
    func testLateFrameSourceCanResumeAfterStateArrivesFirst() async throws {
        let node = MediaPlayerNode()
        for _ in 0 ..< 100 where node.videoLayer == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let layer = try XCTUnwrap(node.videoLayer)
        let clock = try CMTimebase(sourceClock: CMClockGetHostTimeClock())
        node.setCanPlaybackWithoutHierarchy(true)
        node.state = (clock, true, 0.0, 1.0)
        XCTAssertFalse(node.polling)

        let requested = expectation(description: "Requested a frame from the new source")
        node.takeFrameAndQueue = (Queue.mainQueue(), {
            requested.fulfill()
            return .finished
        })
        await fulfillment(of: [requested], timeout: 1.0)
        XCTAssertTrue(layer.controlTimebase === clock)
        for _ in 0 ..< 100 where node.polling {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(node.polling)
        node.reset()
        XCTAssertTrue(layer.controlTimebase === clock)
    }
}

extension MediaPlayerNodeDeliveryTests {
    @MainActor
    func testDetachingFrameSourceClearsPendingWakeup() {
        let node = MediaPlayerNode()
        node.takeFrameAndQueue = (Queue.mainQueue(), { .finished })
        node.timer = SwiftSignalKit.Timer(timeout: 1.0, repeat: true, completion: {}, queue: Queue.mainQueue())
        node.takeFrameAndQueue = nil
        XCTAssertNil(node.timer)
    }
}
