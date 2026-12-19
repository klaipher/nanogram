import TelegramCore
import XCTest

final class TelegramCoreFlagTransferTests: XCTestCase {
    private func transfer<T: Sendable>(_ value: T) -> T { value }

    func testIndependentPermissionsAndChannelFlags() {
        let rights: TelegramChatAdminRightsFlags = [.canEditMessages, .canDeleteMessages]
        var copy = transfer(rights)
        copy.remove(.canEditMessages)
        XCTAssertTrue(rights.contains(.canEditMessages))
        XCTAssertEqual(copy, .canDeleteMessages)
        XCTAssertEqual(transfer(TelegramChatBannedRightsFlags.banSendMedia).rawValue, 4)
        XCTAssertEqual(transfer(TelegramChannelFlags.isForum), .isForum)
    }
}
