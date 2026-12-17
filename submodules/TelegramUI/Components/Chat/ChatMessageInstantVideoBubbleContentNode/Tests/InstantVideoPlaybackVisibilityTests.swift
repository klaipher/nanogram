import XCTest
import UIKit
import Display
@testable import ChatMessageInstantVideoBubbleContentNode

final class InstantVideoPlaybackVisibilityTests: XCTestCase {
    func testNotVisibleDoesNotPlay() {
        XCTAssertFalse(InstantVideoPlaybackVisibility.mayPlay(.none))
    }

    func testMessageVisibleButVideoScrolledOutDoesNotPlay() {
        XCTAssertFalse(InstantVideoPlaybackVisibility.mayPlay(.visible(0.4, CGRect())))
    }

    func testAnyVisiblePartOfTheVideoPlays() {
        XCTAssertTrue(InstantVideoPlaybackVisibility.mayPlay(.visible(1.0, CGRect(x: 0.0, y: 0.0, width: 240.0, height: 1.0))))
        XCTAssertTrue(InstantVideoPlaybackVisibility.mayPlay(.visible(1.0, .infinite)))
    }
}
