import UIKit
import XCTest
@testable import ComponentFlow

final class ShapeImageReuseTests: XCTestCase {
    @MainActor
    func testCircleStartsEmptyAndReusesTheRenderedImage() throws {
        let circle = Circle(fillColor: .blue, size: CGSize(width: 40, height: 40))
        let view = circle.makeView()
        XCTAssertEqual(view.frame, .zero)
        let size = CGSize(width: 24, height: 24)
        XCTAssertEqual(view.update(component: circle, availableSize: size, transition: .immediate), size)
        let image = try XCTUnwrap(view.image)
        XCTAssertEqual(image.size, size)
        _ = view.update(component: circle, availableSize: size, transition: .immediate)
        XCTAssertTrue(view.image === image)
    }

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
