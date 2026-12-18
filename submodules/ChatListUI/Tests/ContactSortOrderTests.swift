import XCTest
import Postbox
import TelegramCore
@testable import ChatListUI

final class ContactSortOrderTests: XCTestCase {
    private func entry(_ id: Int64, _ status: EnginePeer.Presence.Status, _ last: Int32 = 0) -> ChatListNodeEntrySortIndex {
        return .contact(id: PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(id)), presence: EnginePeer.Presence(status: status, lastActivity: last))
    }

    func testRecentPresenceFirstAndStableOrderOnTies() {
        let online = self.entry(3, .present(until: 300))
        let old = self.entry(1, .longTimeAgo)
        XCTAssertLessThan(online, old)
        XCTAssertFalse(old < online)
        let a = self.entry(1, .recently(isHidden: false), 12)
        let b = self.entry(2, .recently(isHidden: true), 13)
        XCTAssertLessThan(a, b)
        XCTAssertFalse(b < a)
    }
}
