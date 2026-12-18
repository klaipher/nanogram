import UIKit
import XCTest
@testable import ComponentFlow

final class ShapeImageReuseTests: XCTestCase {
    func testTintAndStrokeChangesReplaceThePlate() {
        let size = CGSize(width: 100, height: 30)
        let first = RoundedRectangle(color: .blue, cornerRadius: 6)
        let view = first.makeView()
        _ = view.update(component: first, availableSize: size, transition: .immediate)
        let old = view.image
        _ = view.update(component: RoundedRectangle(color: .red, cornerRadius: 6, stroke: 2), availableSize: size, transition: .immediate)
        XCTAssertNotNil(view.image)
        XCTAssertFalse(view.image === old)
        _ = view.update(component: RoundedRectangle(colors: [], cornerRadius: 6), availableSize: size, transition: .immediate)
        XCTAssertNil(view.image)
    }

    func testGradientReusesOnlyMatchingGeometry() {
        let component = RoundedRectangle(colors: [.red, .blue], cornerRadius: 6)
        let view = component.makeView()
        let size = CGSize(width: 100, height: 30)
        _ = view.update(component: component, availableSize: size, transition: .immediate)
        let first = view.image
        XCTAssertNotNil(first)
        _ = view.update(component: component, availableSize: size, transition: .immediate)
        XCTAssertTrue(first === view.image)
        let resized = CGSize(width: 132, height: 30)
        _ = view.update(component: component, availableSize: resized, transition: .immediate)
        XCTAssertEqual(view.image?.size, resized)
        XCTAssertFalse(first === view.image)
    }
}
