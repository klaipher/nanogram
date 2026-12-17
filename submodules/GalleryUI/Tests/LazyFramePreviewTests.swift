import XCTest
import SwiftSignalKit
import UniversalMediaPlayer
@testable import GalleryUI

final class LazyFramePreviewTests: XCTestCase {
    private final class CountingPreview: FramePreview {
        var generatedFrames: Signal<FramePreviewResult, NoError> {
            return .complete()
        }
        func generateFrame(at timestamp: Double) {}
        func cancelPendingFrames() {}
    }

    func testNothingIsCreatedUntilFirstUse() {
        var created = 0
        let lazy = LazyFramePreview(create: {
            created += 1
            return CountingPreview()
        })
        XCTAssertEqual(created, 0)
        XCTAssertNil(lazy.current)
        _ = lazy.obtain()
        XCTAssertEqual(created, 1)
    }

    func testObtainReusesTheSamePreview() {
        var created = 0
        let lazy = LazyFramePreview(create: {
            created += 1
            return CountingPreview()
        })
        let first = lazy.obtain()
        let second = lazy.obtain()
        XCTAssertTrue(first as AnyObject === second as AnyObject)
        XCTAssertEqual(created, 1)
    }

    func testDropReleasesAndNextUseRecreates() {
        var created = 0
        let lazy = LazyFramePreview(create: {
            created += 1
            return CountingPreview()
        })
        _ = lazy.obtain()
        lazy.drop()
        XCTAssertNil(lazy.current)
        _ = lazy.obtain()
        XCTAssertEqual(created, 2)
    }
}
