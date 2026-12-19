import Postbox
import XCTest

final class PostboxFlagTransferTests: XCTestCase {
    private func transfer<T: Sendable>(_ value: T) -> T { value }

    func testCounterKindsAndMessageTagsRoundTrip() {
        XCTAssertEqual(transfer(MessageCounterKind.all), [.mention, .reaction, .pollVote])
        XCTAssertEqual(transfer(MessageTags.All).rawValue, UInt32.max)
        let flags: MessageFlags = [.Incoming, .IsForumTopic]
        var copy = transfer(flags)
        copy.remove(.Incoming)
        XCTAssertTrue(flags.contains(.Incoming))
        XCTAssertEqual(copy, .IsForumTopic)
        XCTAssertEqual(transfer(PeerOperationLogTag(value: 27)), PeerOperationLogTag(value: 27))
        XCTAssertEqual(transfer(PendingMessageActionType(rawValue: 6)).rawValue, 6)
    }
}
