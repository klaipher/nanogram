import XCTest
@testable import Postbox

final class MessageCounterKeySortKeyTests: XCTestCase {
    private func key(_ peer: Int64, _ thread: Int64?, _ kind: MessageCounterKind) -> MessageCounterKey {
        return MessageCounterKey(peerId: MessageHistoryTableFixture.peerId(peer), threadId: thread, kind: kind)
    }

    private func ordered(_ keys: [MessageCounterKey]) -> [MessageCounterKey] {
        return keys.sorted(by: { $0.sortKey < $1.sortKey })
    }

    func testOrderIsDeterministicWhateverTheInputOrder() {
        let keys = [key(10, nil, .reaction), key(9, nil, .mention), key(10, 5, .mention), key(10, nil, .mention), key(10, 0, .mention), key(2, 3, .pollVote)]
        let expected = ordered(keys)
        for _ in 0 ..< 20 {
            XCTAssertEqual(ordered(keys.shuffled()), expected)
        }
    }

    func testNumbersOrderNumericallyNotAsText() {
        XCTAssertEqual(ordered([key(10, nil, .mention), key(9, nil, .mention)]).map { $0.peerId.id._internalGetInt64Value() }, [9, 10])
    }

    func testAChatSortsBeforeItsThreadsAndThreadZeroIsNotNil() {
        let result = ordered([key(1, 0, .mention), key(1, nil, .reaction), key(1, nil, .mention)])
        XCTAssertEqual(result.map { $0.threadId == nil }, [true, true, false])
        XCTAssertEqual(result.map { $0.kind }, [.mention, .reaction, .mention])
    }
}
