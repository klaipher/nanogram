import XCTest
import UIKit
@testable import PeerInfoScreen

final class PeerInfoAnimationVisibilityTests: XCTestCase {
    private let visible = CGRect(x: 0.0, y: 100.0, width: 390.0, height: 700.0)

    func testRowInsideTheVisibleBoundsAnimates() {
        XCTAssertTrue(PeerInfoAnimationVisibility.rowMayAnimate(rowFrame: CGRect(x: 0.0, y: 300.0, width: 390.0, height: 60.0), visibleBounds: self.visible))
    }

    func testRowPartlyVisibleAnimates() {
        XCTAssertTrue(PeerInfoAnimationVisibility.rowMayAnimate(rowFrame: CGRect(x: 0.0, y: 780.0, width: 390.0, height: 60.0), visibleBounds: self.visible))
        XCTAssertTrue(PeerInfoAnimationVisibility.rowMayAnimate(rowFrame: CGRect(x: 0.0, y: 60.0, width: 390.0, height: 60.0), visibleBounds: self.visible))
    }

    func testRowScrolledOffAboveOrBelowDoesNotAnimate() {
        XCTAssertFalse(PeerInfoAnimationVisibility.rowMayAnimate(rowFrame: CGRect(x: 0.0, y: 20.0, width: 390.0, height: 60.0), visibleBounds: self.visible))
        XCTAssertFalse(PeerInfoAnimationVisibility.rowMayAnimate(rowFrame: CGRect(x: 0.0, y: 900.0, width: 390.0, height: 60.0), visibleBounds: self.visible))
    }

    func testRowThatIsNotLoadedDoesNotAnimate() {
        XCTAssertFalse(PeerInfoAnimationVisibility.rowMayAnimate(rowFrame: .zero, visibleBounds: CGRect(x: 0.0, y: 100.0, width: 390.0, height: 700.0)))
    }

    // CGRect.zero intersects bounds that include the origin (a list scrolled to the top).
    func testRowThatIsNotLoadedDoesNotAnimateWithBoundsAtTheOrigin() {
        XCTAssertFalse(PeerInfoAnimationVisibility.rowMayAnimate(rowFrame: .zero, visibleBounds: CGRect(x: 0.0, y: 0.0, width: 390.0, height: 700.0)))
    }
}
