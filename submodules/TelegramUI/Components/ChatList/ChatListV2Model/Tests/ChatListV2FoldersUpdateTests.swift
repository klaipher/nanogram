import XCTest
@testable import ChatListV2Model

/// How a folders update is applied (CL-32, owner decision 2026-12-03): an update that changes only the tabs' unread counts
/// (a message or a read in a folder's chat) applies at once; it re-rendered the whole screen with a 0.2 s animation.
final class ChatListV2FoldersUpdateTests: XCTestCase {
    /// A tab as the screen gets it (`ChatListFilterTabEntry`), its unread count included.
    private enum Tab {
        case all(unreadCount: Int)
        case filter(id: Int32, title: String, unread: Int)

        /// What the screen compares (`ChatListV2FolderState.shape`): `ChatListV2FolderTabShape` has no place for a count.
        var shape: ChatListV2FolderTabShape<String> {
            switch self {
            case .all:
                return .all
            case let .filter(id, title, _):
                return .filter(id: id, title: title)
            }
        }
    }

    private func shape(order: [ChatListV2FolderId] = [.all, .filter(1), .filter(2)], filters: [Int32: String] = [1: "contacts", 2: "groups"], tabs: [Tab], limit: Int32? = 10) -> ChatListV2FoldersShape<String, String> {
        return ChatListV2FoldersShape(order: order, filters: filters, tabs: tabs.map(\.shape), limit: limit)
    }

    private var folders: ChatListV2FoldersShape<String, String> {
        return self.shape(tabs: [.all(unreadCount: 3), .filter(id: 1, title: "Work", unread: 1), .filter(id: 2, title: "Friends", unread: 2)])
    }

    func testTheFirstFoldersApplyAtOnce() {
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: nil, shape: self.folders), .immediate)
    }

    func testACountOnlyChangeAppliesAtOnce() {
        // A message in Work and a read in Friends: every count differs, the shapes do not.
        let counted = self.shape(tabs: [.all(unreadCount: 4), .filter(id: 1, title: "Work", unread: 2), .filter(id: 2, title: "Friends", unread: 0)])
        XCTAssertEqual(counted, self.folders)
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: self.folders, shape: counted), .immediate)
    }

    func testAChangeOfTheFoldersThemselvesIsAnimated() {
        let added = self.shape(order: [.all, .filter(1), .filter(2), .filter(3)], filters: [1: "contacts", 2: "groups", 3: "channels"], tabs: [.all(unreadCount: 3), .filter(id: 1, title: "Work", unread: 1), .filter(id: 2, title: "Friends", unread: 2), .filter(id: 3, title: "News", unread: 0)])
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: self.folders, shape: added), .animated)
        let removed = self.shape(order: [.all, .filter(1)], filters: [1: "contacts"], tabs: [.all(unreadCount: 3), .filter(id: 1, title: "Work", unread: 1)])
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: self.folders, shape: removed), .animated)
        let renamed = self.shape(tabs: [.all(unreadCount: 3), .filter(id: 1, title: "Office", unread: 1), .filter(id: 2, title: "Friends", unread: 2)])
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: self.folders, shape: renamed), .animated)
        let moved = self.shape(order: [.all, .filter(2), .filter(1)], tabs: [.all(unreadCount: 3), .filter(id: 2, title: "Friends", unread: 2), .filter(id: 1, title: "Work", unread: 1)])
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: self.folders, shape: moved), .animated)
        let refiltered = self.shape(filters: [1: "contacts", 2: "groups and channels"], tabs: [.all(unreadCount: 3), .filter(id: 1, title: "Work", unread: 1), .filter(id: 2, title: "Friends", unread: 2)])
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: self.folders, shape: refiltered), .animated)
        let premium = self.shape(tabs: [.all(unreadCount: 3), .filter(id: 1, title: "Work", unread: 1), .filter(id: 2, title: "Friends", unread: 2)], limit: nil)
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: self.folders, shape: premium), .animated)
    }
}
