import XCTest
@testable import ChatListV2Model

/// How a folders update is applied (CL-32, owner decision 2026-12-03): an update that changes only the tabs' unread counts
/// (a message or a read in a folder's chat) applies at once; it re-rendered the whole screen with a 0.2 s animation.
final class ChatListV2FoldersUpdateTests: XCTestCase {
    /// A folder as the screen shows it, its count left out of what is compared (the screen's `ChatListV2FolderState.shape`).
    private struct Tab: Equatable {
        let id: Int32
        let title: String
    }

    private struct Shape: Equatable {
        let order: [Int32]
        let tabs: [Tab]
        let limit: Int32?
    }

    private let folders = Shape(order: [0, 1, 2], tabs: [Tab(id: 1, title: "Work"), Tab(id: 2, title: "Friends")], limit: 10)

    func testTheFirstFoldersApplyAtOnce() {
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: nil, shape: self.folders), .immediate)
    }

    func testACountOnlyChangeAppliesAtOnce() {
        // The shapes leave the counts out: a new unread count gives the same shape.
        let same = Shape(order: [0, 1, 2], tabs: [Tab(id: 1, title: "Work"), Tab(id: 2, title: "Friends")], limit: 10)
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: self.folders, shape: same), .immediate)
    }

    func testAChangeOfTheFoldersThemselvesIsAnimated() {
        let added = Shape(order: [0, 1, 2, 3], tabs: [Tab(id: 1, title: "Work"), Tab(id: 2, title: "Friends"), Tab(id: 3, title: "News")], limit: 10)
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: self.folders, shape: added), .animated)
        let removed = Shape(order: [0, 1], tabs: [Tab(id: 1, title: "Work")], limit: 10)
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: self.folders, shape: removed), .animated)
        let renamed = Shape(order: [0, 1, 2], tabs: [Tab(id: 1, title: "Office"), Tab(id: 2, title: "Friends")], limit: 10)
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: self.folders, shape: renamed), .animated)
        let moved = Shape(order: [0, 2, 1], tabs: [Tab(id: 2, title: "Friends"), Tab(id: 1, title: "Work")], limit: 10)
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: self.folders, shape: moved), .animated)
        let premium = Shape(order: [0, 1, 2], tabs: [Tab(id: 1, title: "Work"), Tab(id: 2, title: "Friends")], limit: nil)
        XCTAssertEqual(chatListV2FoldersUpdateAnimation(previousShape: self.folders, shape: premium), .animated)
    }
}
