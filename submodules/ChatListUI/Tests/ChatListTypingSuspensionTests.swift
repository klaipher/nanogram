import XCTest
import UIKit
import AsyncDisplayKit
import Display
@testable import ChatListUI

/// A row's typing dots stop only in a list that reports its rows' visibility (`ChatListNodeInteraction.reportsRowVisibility`,
/// set by `ChatListNode` and chat list v2's pages). A row laid out outside a list (the Settings theme, accent colour and text
/// size previews) is never told its visibility, so its dots must run: they stayed frozen there while the typing line
/// started suspended (2026-12-02 review of d42796009).
final class ChatListTypingSuspensionTests: XCTestCase {
    func testANewRowsTypingLineRuns() {
        let node = ChatListItemNode()
        XCTAssertFalse(node.inputActivitiesNode.isAnimationSuspended)
    }

    /// Without a list that reports visibility behind it (here no item at all), a visibility change leaves the dots running.
    func testARowOutsideAReportingListIgnoresVisibility() {
        let node = ChatListItemNode()
        node.visibility = .visible(1.0, CGRect(x: 0.0, y: 0.0, width: 100.0, height: 76.0))
        node.visibility = .none
        XCTAssertFalse(node.inputActivitiesNode.isAnimationSuspended)
    }
}
