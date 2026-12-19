import XCTest
@testable import TelegramCore

final class ChatListFilterTransferTests: XCTestCase {
    func testCategoryTransferKeepsAPIBits() {
        func transfer<T: Sendable>(_ value: T) -> T { value }
        for raw in Int32(0)...31 {
            let categories = transfer(ChatListFilterPeerCategories(apiFlags: raw))
            XCTAssertEqual(categories.apiFlags, raw)
            XCTAssertEqual(categories.rawValue, raw)
        }
        var copy = transfer(ChatListFilterPeerCategories.all)
        copy.remove(.contacts)
        XCTAssertTrue(ChatListFilterPeerCategories.all.contains(.contacts))
        XCTAssertFalse(copy.contains(.contacts))
    }
}
