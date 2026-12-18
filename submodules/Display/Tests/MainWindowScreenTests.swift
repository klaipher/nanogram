import XCTest
import UIKit
@testable import Display

final class MainWindowScreenTests: XCTestCase {
    func testMissingWindowUsesOnlyExplicitHostGeometry() {
        let size = CGSize(width: 320, height: 240)
        let geometry = WindowDisplayGeometry(screen: nil, hostBounds: CGRect(origin: .zero, size: size), scale: 2)
        XCTAssertEqual(geometry.bounds.size, size)
        XCTAssertEqual(geometry.nativeSize, CGSize(width: 640, height: 480))
        XCTAssertEqual(geometry.maximumFramesPerSecond, 60)
        XCTAssertEqual(WindowDisplayGeometry.empty.bounds, .zero)
    }

    func testDisplayMetricsFollowOnlyTheRegisteredWindow() {
        let state = DisplayScaleSnapshot()
        let old = NSObject()
        let new = NSObject()
        let cover = WindowDisplayGeometry(screen: nil, hostBounds: CGRect(x: 0, y: 0, width: 466, height: 678), scale: 3)
        let inside = WindowDisplayGeometry(screen: nil, hostBounds: CGRect(x: 0, y: 0, width: 951, height: 669), scale: 2)
        state.register(old, scale: 3, geometry: cover)
        state.update(old, scale: 2, geometry: inside)
        XCTAssertEqual(state.geometry, inside)
        state.register(new, scale: 3, geometry: cover)
        state.clear(old)
        state.update(old, scale: 2, geometry: inside)
        XCTAssertEqual(state.geometry, cover)
        state.clear(new)
        XCTAssertEqual(state.geometry, .empty)
    }
}
