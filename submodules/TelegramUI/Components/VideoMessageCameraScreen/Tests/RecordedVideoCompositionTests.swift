import AVFoundation
import XCTest
@testable import VideoMessageCameraScreen

final class RecordedVideoCompositionTests: XCTestCase {
    func testNoReadableSegmentsStillCompletes() async throws {
        let composition = try await recordedVideoComposition(paths: ["/missing-segment.mp4"])
        XCTAssertEqual(composition.duration, .zero)
    }

    func testCancellationStopsBeforeTheFirstSegment() async throws {
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            _ = try await recordedVideoComposition(paths: ["/missing-segment.mp4"])
        }
        task.cancel()
        do {
            try await task.value
            XCTFail("Cancelled composition was published")
        } catch is CancellationError {}
    }
}
