import XCTest
import Postbox
@testable import TelegramCore

/// Owner decision 2026-12-02: open polls are refreshed (`messages.getPollResults`, every 30 s) only while a screen shows
/// them, not for every poll in the loaded window of every history view. `PollRefreshRegistrations` counts who holds a
/// poll; `refreshablePollMessages` is the one test of which polls are refreshed at all, for views and screens alike.
final class PollRefreshRegistrationsTests: XCTestCase {
    private let peerId = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(77))

    private func id(_ value: Int32) -> MessageId {
        return MessageId(peerId: self.peerId, namespace: Namespaces.Message.Cloud, id: value)
    }

    private func poll(isClosed: Bool = false, namespace: MediaId.Namespace = Namespaces.Media.CloudPoll) -> TelegramMediaPoll {
        return TelegramMediaPoll(pollId: MediaId(namespace: namespace, id: 1), publicity: .anonymous, kind: .poll(multipleAnswers: false), text: "q", textEntities: [], options: [], correctAnswers: nil, results: TelegramMediaPollResults(voters: nil, totalVoters: nil, recentVoters: [], solution: nil, hasUnseenVotes: false, canViewStats: false), isClosed: isClosed, deadlineTimeout: nil, deadlineDate: nil, pollHash: 0)
    }

    private func message(_ id: MessageId, media: [Media]) -> Message {
        return Message(stableId: UInt32(bitPattern: id.id), stableVersion: 0, id: id, globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 100, flags: [.Incoming], tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: nil, text: "", attributes: [], media: media, peers: SimpleDictionary(), associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
    }

    func testAPollStartsWithItsFirstHolderAndStopsWithItsLast() {
        var registrations = PollRefreshRegistrations()
        let first = registrations.update(registrant: 1, messageIds: [self.id(1)])
        XCTAssertEqual(first.added, [self.id(1)])
        XCTAssertEqual(first.removed, [])

        let second = registrations.update(registrant: -2, messageIds: [self.id(1)])
        XCTAssertEqual(second.added, [], "a second holder started a second refresh")

        let firstLeaves = registrations.update(registrant: 1, messageIds: [])
        XCTAssertEqual(firstLeaves.removed, [], "the refresh stopped while another holder still has the poll")
        XCTAssertEqual(registrations.registeredMessageIds, [self.id(1)])

        let lastLeaves = registrations.update(registrant: -2, messageIds: [])
        XCTAssertEqual(lastLeaves.removed, [self.id(1)])
        XCTAssertTrue(registrations.registeredMessageIds.isEmpty)
        XCTAssertTrue(registrations.registrantIds.isEmpty)
    }

    func testAScrollReplacesTheShownPolls() {
        var registrations = PollRefreshRegistrations()
        let _ = registrations.update(registrant: -2, messageIds: [self.id(1), self.id(2)])
        let scrolled = registrations.update(registrant: -2, messageIds: [self.id(2), self.id(3)])
        XCTAssertEqual(scrolled.added, [self.id(3)])
        XCTAssertEqual(scrolled.removed, [self.id(1)])
        XCTAssertEqual(registrations.registeredMessageIds, [self.id(2), self.id(3)])
    }

    func testRepeatingTheSameReportChangesNothing() {
        var registrations = PollRefreshRegistrations()
        let _ = registrations.update(registrant: -2, messageIds: [self.id(1)])
        let again = registrations.update(registrant: -2, messageIds: [self.id(1)])
        XCTAssertEqual(again.added, [])
        XCTAssertEqual(again.removed, [])
    }

    func testRemovingAllButSomeRegistrantsDropsOnlyTheirPolls() {
        var registrations = PollRefreshRegistrations()
        let _ = registrations.update(registrant: 1, messageIds: [self.id(1), self.id(2)])
        let _ = registrations.update(registrant: 2, messageIds: [self.id(3)])
        let _ = registrations.update(registrant: -2, messageIds: [self.id(2)])
        let removed = registrations.removeAllRegistrants(except: [-2])
        XCTAssertEqual(Set(removed), [self.id(1), self.id(3)])
        XCTAssertEqual(registrations.registeredMessageIds, [self.id(2)])
        XCTAssertEqual(registrations.registrantIds, [-2])
    }

    func testOnlyOpenCloudPollsAreRefreshed() {
        let open = self.message(self.id(1), media: [self.poll()])
        let closed = self.message(self.id(2), media: [self.poll(isClosed: true)])
        let localPoll = self.message(self.id(3), media: [self.poll(namespace: Namespaces.Media.LocalPoll)])
        let text = self.message(self.id(4), media: [])
        let unsent = self.message(MessageId(peerId: self.peerId, namespace: Namespaces.Message.Local, id: 5), media: [self.poll()])
        let (ids, messages) = refreshablePollMessages([open, closed, localPoll, text, unsent])
        XCTAssertEqual(ids, [self.id(1)])
        XCTAssertEqual(Set(messages.keys), [self.id(1)])
    }
}
