import XCTest
@testable import SwiftTL

final class ManyProgressTests: XCTestCase {
    func testAnEmptySuccessCannotSpin() {
        var input: Substring = "abc"
        let parser = Many(atMost: 2) { Always<Substring, Int>(1) }
        XCTAssertThrowsError(try parser.parse(&input))
        XCTAssertEqual(input, "abc")
    }

    func testRepeatedCharactersAndMultibyteCharactersAdvance() throws {
        var input: Substring = "іі🌙!"
        let parser = Many(atMost: 3) { First<Substring>() }
        XCTAssertEqual(try parser.parse(&input), Array("іі🌙"))
        XCTAssertEqual(input, "!")
    }

    func testOnlyTheSeparatorAdvances() throws {
        var input: Substring = ",,"
        let parser = Many(atMost: 3) {
            Always<Substring, Int>(1)
        } separator: {
            First<Substring>()
        }
        XCTAssertEqual(try parser.parse(&input), [1, 1, 1])
        XCTAssertTrue(input.isEmpty)
    }
}
