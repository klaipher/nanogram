import XCTest
import ChatListV2Model

/// Owner decision 2026-12-02: custom emoji in the rows' message previews, the rows' folder tags and the folder tabs play
/// two loops, as emoji statuses do, then stop; a looping one kept the emoji renderer's 30 Hz tick running while the list
/// sat idle.
final class ChatListV2CustomEmojiTests: XCTestCase {
    func test_customEmoji_playTwoLoops() {
        XCTAssertEqual(ChatListV2CustomEmoji.loopCount, 2)
    }
}
