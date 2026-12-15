import XCTest
import UIKit
import Display
@testable import ChatMessageInteractiveMediaNode

final class MediaPlaybackVisibilityTests: XCTestCase {
    func testNotVisibleDoesNotPlay() {
        XCTAssertFalse(MediaPlaybackVisibility.mayPlay(.none))
    }

    func testMessageVisibleButMediaScrolledOutDoesNotPlay() {
        XCTAssertFalse(MediaPlaybackVisibility.mayPlay(.visible(0.4, CGRect())))
    }

    func testAnyVisiblePartOfTheMediaPlays() {
        XCTAssertTrue(MediaPlaybackVisibility.mayPlay(.visible(1.0, CGRect(x: 0.0, y: 0.0, width: 300.0, height: 1.0))))
        XCTAssertTrue(MediaPlaybackVisibility.mayPlay(.visible(1.0, CGRect(x: 0.0, y: 10.0, width: 10000.0, height: 200.0))))
    }

    func testPreviewsWithAnInfiniteRectPlay() {
        XCTAssertTrue(MediaPlaybackVisibility.mayPlay(.visible(1.0, .infinite)))
    }
}
