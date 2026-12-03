import XCTest
import CoreGraphics
import TelegramCore
@testable import NewsFeedSupport

/// For you's window on screen (Nanogram, owner decision 2026-12-02, B1).
final class NewsForYouWindowTests: XCTestCase {
    private let channel = EnginePeer.Id(namespace: Namespaces.Peer.CloudChannel, id: EnginePeer.Id.Id._internalFromInt64Value(1))

    private func entry(_ id: Int32) -> EngineFeedEntry {
        return EngineFeedEntry(position: EngineFeedPosition(date: id, peerId: self.channel, id: id), messageIds: [EngineMessage.Id(peerId: self.channel, namespace: Namespaces.Message.Cloud, id: id)], groupingKey: nil)
    }

    /// A block above or below the window is the feed's: none is added on top of the window.
    func testABlockOutsideTheWindowAddsNoneOnTop() {
        let first = self.entry(2)
        XCTAssertEqual(newsForYouItemsShowingInterests([.post(first)], hasBlockOutside: true), [.post(first)])
        XCTAssertEqual(newsForYouItemsShowingInterests([.post(first)], hasBlockOutside: false), [.interests, .post(first)])
    }

    func testPostKeysAboveSkipTheInterestsBlock() {
        let first = self.entry(2)
        let second = self.entry(1)
        XCTAssertEqual(newsForYouPostKeysAbove([.post(first), .interests, .post(second)]), [newsPostIdentity(first), newsPostIdentity(second)])
    }

    /// A post waiting above the window counts as above the screen for the pill, and the window's first row on screen is
    /// not the feed's top, so the pill's posts stay unseen.
    func testThePillCountsAPostWaitingAboveTheWindow() {
        let above = newsPostIdentity(self.entry(10))
        let shown = newsPostIdentity(self.entry(1))
        let viewport = CGRect(x: 0.0, y: 0.0, width: 100.0, height: 500.0)
        let rows: [(index: Int, frame: CGRect)] = [(index: 0, frame: CGRect(x: 0.0, y: 0.0, width: 100.0, height: 100.0))]
        let combined = newsForYouRowsWithItemsAbove(keysAbove: [above], identities: [shown], rows: rows)
        XCTAssertEqual(combined.identities, [above, shown])
        XCTAssertEqual(combined.rows.map(\.index), [1])

        var newPosts = NewsForYouNewPosts()
        newPosts.add([above])
        newPosts.noteVisible(identities: combined.identities, rows: combined.rows, viewport: viewport)
        XCTAssertEqual(newPosts.unseen, [above])
        XCTAssertEqual(newPosts.countAbove(identities: combined.identities, rows: combined.rows, viewport: viewport), 1)

        // Without posts above, the window's first row on screen is the feed's top: everything is seen.
        var atTop = NewsForYouNewPosts()
        atTop.add([shown])
        let plain = newsForYouRowsWithItemsAbove(keysAbove: [], identities: [shown], rows: rows)
        atTop.noteVisible(identities: plain.identities, rows: plain.rows, viewport: viewport)
        XCTAssertTrue(atTop.unseen.isEmpty)
    }

    func testTheReadingPositionIsTheTopmostRowOnScreen() {
        let viewport = CGRect(x: 0.0, y: 100.0, width: 100.0, height: 400.0)
        let rows: [(index: Int, frame: CGRect)] = [
            (index: 3, frame: CGRect(x: 0.0, y: 150.0, width: 100.0, height: 100.0)),
            (index: 1, frame: CGRect(x: 0.0, y: -50.0, width: 100.0, height: 100.0)),
            (index: 2, frame: CGRect(x: 0.0, y: 50.0, width: 100.0, height: 100.0)),
            (index: 9, frame: CGRect(x: 0.0, y: 600.0, width: 100.0, height: 100.0))
        ]
        // Row 1 ends above the viewport; row 2 is cut by its top edge and counts.
        XCTAssertEqual(newsTopmostVisibleRowIndex(rows: rows, viewport: viewport), 2)
        XCTAssertNil(newsTopmostVisibleRowIndex(rows: [], viewport: viewport))
    }
}
