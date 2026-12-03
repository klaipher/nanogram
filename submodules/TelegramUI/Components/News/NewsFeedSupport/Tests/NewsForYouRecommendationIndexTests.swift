import XCTest
import TelegramCore
@testable import NewsFeedSupport

/// `newsForYouRecommendationIndex` (Nanogram): the read metrics' recommendation lookup answers as the scan from the top
/// it replaces did.
final class NewsForYouRecommendationIndexTests: XCTestCase {
    private let channel = EnginePeer.Id(namespace: Namespaces.Peer.CloudChannel, id: EnginePeer.Id.Id._internalFromInt64Value(1))

    private func messageId(_ id: Int32) -> EngineMessage.Id {
        return EngineMessage.Id(peerId: self.channel, namespace: Namespaces.Message.Cloud, id: id)
    }

    private func post(_ ids: [Int32], recommendations: [EngineFeedRecommendation]?) -> EngineForYouItem {
        let messageIds = ids.map { self.messageId($0) }
        return .post(EngineFeedEntry(position: EngineFeedPosition(date: 100, peerId: self.channel, id: ids.max() ?? 0), messageIds: messageIds, groupingKey: nil, recommendations: recommendations))
    }

    /// What the binding answered before: the first matching recommendation, scanning the items from the top.
    private func scanned(_ items: [EngineForYouItem], _ messageId: EngineMessage.Id) -> EngineFeedRecommendation? {
        for item in items {
            if case let .post(entry) = item, let recommendation = entry.recommendations?.first(where: { $0.messageId == messageId }) {
                return recommendation
            }
        }
        return nil
    }

    func testEachMessageFindsItsRecommendation() {
        let first = EngineFeedRecommendation(messageId: self.messageId(1), id: 7, rank: 1)
        let albumA = EngineFeedRecommendation(messageId: self.messageId(2), id: 7, rank: 2)
        let albumB = EngineFeedRecommendation(messageId: self.messageId(3), id: 7, rank: 2)
        let items: [EngineForYouItem] = [self.post([1], recommendations: [first]), .interests, self.post([2, 3], recommendations: [albumA, albumB]), self.post([4], recommendations: nil)]
        let index = newsForYouRecommendationIndex(items)
        XCTAssertEqual(index[self.messageId(1)], first)
        XCTAssertEqual(index[self.messageId(2)], albumA)
        XCTAssertEqual(index[self.messageId(3)], albumB)
        XCTAssertNil(index[self.messageId(4)])
        XCTAssertNil(index[self.messageId(5)])
    }

    // A message listed twice keeps the first one from the top, as the scan returned it.
    func testTheFirstOneFromTheTopWins() {
        let newer = EngineFeedRecommendation(messageId: self.messageId(1), id: 9, rank: 1)
        let older = EngineFeedRecommendation(messageId: self.messageId(1), id: 7, rank: 5)
        let items: [EngineForYouItem] = [self.post([1], recommendations: [newer]), self.post([1], recommendations: [older])]
        let index = newsForYouRecommendationIndex(items)
        XCTAssertEqual(index[self.messageId(1)], newer)
        XCTAssertEqual(index[self.messageId(1)], self.scanned(items, self.messageId(1)))
    }

    func testAnEmptyFeedHasNone() {
        XCTAssertTrue(newsForYouRecommendationIndex([]).isEmpty)
        XCTAssertTrue(newsForYouRecommendationIndex([.interests]).isEmpty)
    }
}
