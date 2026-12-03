import Foundation
import UIKit
import XCTest
import Display
@testable import ReactionButtonListComponent

// A reaction counter is measured one character at a time with TextKit, twice per button (the compact and the full
// count) whenever a row with reactions is laid out afresh. The bounds of short components are now kept per font.
final class ReactionCounterComponentBoundsTests: XCTestCase {
    func testCachedBoundsEqualAFreshMeasure() {
        let cache = ReactionCounterComponentBounds()
        let font = Font.medium(11.0)
        for string in ["0", "1", "7", "9", "K", "M", ".", ","] {
            let first = cache.bounds(of: string, font: font)
            let second = cache.bounds(of: string, font: font)
            XCTAssertEqual(first, ReactionCounterComponentBounds.measure(string, font: font), string)
            XCTAssertEqual(second, first, string)
        }
        XCTAssertEqual(cache.countForTesting, 8)
    }

    func testAnotherFontIsMeasuredAgain() {
        let cache = ReactionCounterComponentBounds()
        let medium = cache.bounds(of: "8", font: Font.medium(11.0))
        let bold = cache.bounds(of: "8", font: Font.bold(17.0))
        XCTAssertEqual(bold, ReactionCounterComponentBounds.measure("8", font: Font.bold(17.0)))
        XCTAssertNotEqual(medium, bold)
        XCTAssertEqual(cache.countForTesting, 2)
    }

    func testLongComponentsAreNotKept() {
        let cache = ReactionCounterComponentBounds()
        let font = Font.medium(11.0)
        let title = "A tag title"
        XCTAssertEqual(cache.bounds(of: title, font: font), ReactionCounterComponentBounds.measure(title, font: font))
        XCTAssertEqual(cache.countForTesting, 0)
    }
}
