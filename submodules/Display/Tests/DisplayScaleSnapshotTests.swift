import Foundation
import XCTest
@testable import Display

final class DisplayScaleSnapshotTests: XCTestCase {
    func testUnspecifiedAndInvalidTraitsUseTheRendererScale() {
        for invalid in [CGFloat.zero, -.infinity, .infinity, .nan, -1] {
            XCTAssertEqual(DisplayScaleSnapshot.resolve(invalid, fallback: 2.5), 2.5)
        }
        XCTAssertEqual(DisplayScaleSnapshot.resolve(3, fallback: 2), 3)
    }

    func testWindowOwnsTheSnapshotUntilReplacedOrReleased() {
        let first = NSObject()
        let second = NSObject()
        let snapshot = DisplayScaleSnapshot()
        XCTAssertNil(snapshot.current)
        snapshot.register(first, scale: 2)
        XCTAssertEqual(snapshot.current, 2)
        snapshot.update(first, scale: 3)
        XCTAssertEqual(snapshot.current, 3)
        snapshot.register(second, scale: 1.5)
        snapshot.update(first, scale: 1)
        snapshot.clear(first)
        XCTAssertEqual(snapshot.current, 1.5)
        snapshot.clear(second)
        XCTAssertNil(snapshot.current)
    }

    func testInvalidTraitCannotCreateZeroPixelDivision() {
        let window = NSObject()
        let snapshot = DisplayScaleSnapshot()
        snapshot.register(window, scale: 2)
        snapshot.update(window, scale: 0)
        XCTAssertNil(snapshot.current)
        snapshot.update(window, scale: 3)
        XCTAssertEqual(snapshot.current, 3)
    }
}
