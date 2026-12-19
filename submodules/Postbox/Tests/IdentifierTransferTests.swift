import Postbox
import XCTest

final class IdentifierTransferTests: XCTestCase {
    private func transfer<T: Sendable>(_ value: T) -> T { value }

    func testHighPeerIdsKeepTheirCodingAndMessageOrder() throws {
        let peer = PeerId(namespace: ._internalFromInt32Value(2), id: ._internalFromInt64Value(5_000_000_001))
        XCTAssertEqual(PeerId(transfer(peer).toInt64()), peer)
        let id = MessageId(peerId: peer, namespace: 0, id: 42)
        let index = MessageIndex(id: id, timestamp: Int32.max)
        let data = try JSONEncoder().encode(transfer(index))
        XCTAssertEqual(try JSONDecoder().decode(MessageIndex.self, from: data), index)
        XCTAssertLessThan(transfer(index.globalPredecessor()), index)
        XCTAssertEqual(transfer(PeerGroupId.group(1)).rawValue, 1)
    }
}
