import ShareItemsImpl
import XCTest

final class ShareLocationQueryTests: XCTestCase {
    func testQueryPreservesTheOriginalEscapingRules() {
        XCTAssertEqual(TGShareLocationQueryValue("a+b=%2F?x&y#~"), "a%2Bb%3D%2F%3Fx%26y%23%7E")
        XCTAssertEqual(TGShareLocationQueryValue("Київ 1"), "%D0%9A%D0%B8%D1%97%D0%B2%201")
        XCTAssertEqual(TGShareLocationQueryValue("A-Z_9.0"), "A-Z_9.0")
    }

    func testQueryDecodesAtMostOnceAndKeepsMalformedInput() {
        XCTAssertEqual(TGShareLocationQueryValue("a%252Fb"), "a%252Fb")
        XCTAssertEqual(TGShareLocationQueryValue("%zz%20"), "%25zz%2520")
        XCTAssertEqual(TGShareLocationQueryValue("100%"), "100%25")
        XCTAssertEqual(TGShareLocationQueryValue("a%a9b"), "a%25a9b")
        XCTAssertEqual(TGShareLocationQueryValue("a%C2%A9b"), "a%C2%A9b")
    }
}
