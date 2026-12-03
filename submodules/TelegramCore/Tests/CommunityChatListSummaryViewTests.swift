import Foundation
import XCTest
import Postbox
import SwiftSignalKit
@testable import TelegramCore

/// `communityChatListItemSummaries(view:communityIds:)` (the chat list's collapsed communities, from one
/// `.linkedChatsSummary` view) must give what `communityChatListItemSummaries(postbox:communityIds:)` gives when its views
/// are made at the same moment: a peer view per community, then a top chat message view and an unread counts view over
/// the linked chats. Random stores of a real Postbox with TelegramCore's seed: collapsed and expanded communities, one
/// without cached data, chats linked to two communities, a community that names itself, a forum (its counter comes from
/// its topics), drafts that move a chat's list timestamp, authors renamed, links changed.
///
/// Written 2026-12-03 (P6 done again); not run by the agent (TelegramCore tests run only under Bazel). The Postbox side,
/// with fixture types, ran: `LinkedChatsSummaryViewTests`, `LinkedChatsSummaryPairingTests`.
final class CommunityChatListSummaryViewTests: XCTestCase {
    // Set in setUp, cleared in tearDown (one test class instance per test).
    // swiftlint:disable:next implicitly_unwrapped_optional
    private var postbox: Postbox!
    // swiftlint:disable:next implicitly_unwrapped_optional
    private var directory: URL!

    override func setUpWithError() throws {
        initializeAccountManagement()
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("community-summary-view-" + UUID().uuidString)
        let encryption = ValueBoxEncryptionParameters(forceEncryptionIfNoSet: false, key: try XCTUnwrap(.init(data: Data(count: 32))), salt: try XCTUnwrap(.init(data: Data(count: 16))))
        let opened = try self.value(openPostbox(basePath: self.directory.path, seedConfiguration: telegramPostboxSeedConfiguration, encryptionParameters: encryption, timestampForAbsoluteTimeBasedOperations: 1_800_000_000, isMainProcess: true, isTemporary: false, isReadOnly: false, useCopy: false, useCaches: true, removeDatabaseOnError: false)
            |> filter { result in
                if case .upgrading = result {
                    return false
                }
                return true
            })
        guard case let .postbox(postbox) = opened else {
            throw NSError(domain: "CommunityChatListSummaryViewTests", code: 1)
        }
        self.postbox = postbox
    }

    override func tearDownWithError() throws {
        if let postbox = self.postbox {
            let _ = try self.value(postbox.transaction { _ in })
            let _ = try self.value(postbox.mediaBox.storageBox.all())
            let _ = try self.value(postbox.mediaBox.cacheStorageBox.all())
            postbox.mediaBox.dataQueue.sync {}
        }
        self.postbox = nil
        Postbox.sharedQueue.sync {}
        if let directory = self.directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func value<T>(_ signal: Signal<T, NoError>, file: StaticString = #filePath, line: UInt = #line) throws -> T {
        let completed = expectation(description: "signal completed")
        let result = Atomic<T?>(value: nil)
        let disposable = (signal |> take(1)).start(next: { value in
            let _ = result.swap(value)
        }, completed: {
            completed.fulfill()
        })
        defer {
            disposable.dispose()
        }
        wait(for: [completed], timeout: 15)
        return try XCTUnwrap(result.with { $0 }, file: file, line: line)
    }

    // MARK: - Peers

    private func communityId(_ i: Int) -> PeerId {
        return PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(Int64(clamping: 9000 + i)))
    }

    private func linkedId(_ i: Int) -> PeerId {
        return PeerId(namespace: Namespaces.Peer.CloudGroup, id: PeerId.Id._internalFromInt64Value(Int64(clamping: 9100 + i)))
    }

    private let forumId = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(9199))

    private func userId(_ i: Int) -> PeerId {
        return PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(Int64(clamping: 9200 + i)))
    }

    private func community(_ i: Int, collapsed: Bool) -> TelegramCommunity {
        return TelegramCommunity(id: self.communityId(i), accessHash: nil, title: "Community \(i)", photo: [], creationDate: 0, participationStatus: .member, flags: [], collapsedInDialogs: collapsed, adminRights: nil, defaultBannedRights: nil)
    }

    private func group(_ i: Int) -> TelegramGroup {
        return TelegramGroup(id: self.linkedId(i), title: "Group \(i)", photo: [], participantCount: 1, role: .member, membership: .Member, flags: [], defaultBannedRights: nil, migrationReference: nil, creationDate: 0, version: 0)
    }

    private var forum: TelegramChannel {
        return TelegramChannel(id: self.forumId, accessHash: nil, title: "Forum", username: nil, photo: [], creationDate: 0, version: 0, participationStatus: .member, info: .group(TelegramChannelGroupInfo(flags: [])), flags: [.isForum], restrictionInfo: nil, adminRights: nil, bannedRights: nil, defaultBannedRights: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, emojiStatus: nil, approximateBoostLevel: nil, subscriptionUntilDate: nil, verificationIconFileId: nil, sendPaidMessageStars: nil, linkedMonoforumId: nil, linkedCommunityId: nil)
    }

    private func user(_ i: Int, name: String) -> TelegramUser {
        return TelegramUser(id: self.userId(i), accessHash: nil, firstName: name, lastName: nil, username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
    }

    private func cachedData(links: [PeerId]) -> CachedCommunityData {
        return CachedCommunityData(about: nil, photo: nil, linkedPeers: links.map { CachedCommunityData.CommunityLinkedPeer(peerId: $0, visible: true) }, adminsCount: nil, pendingRequests: nil, peerStatusSettings: nil)
    }

    private func message(_ peerId: PeerId, id: Int32, timestamp: Int32, author: PeerId?, threadId: Int64? = nil) -> StoreMessage {
        return StoreMessage(id: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: threadId, timestamp: timestamp, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: author, text: "\(peerId.id._internalGetInt64Value())/\(id)", attributes: [], media: [])
    }

    private var linkedPool: [PeerId] {
        return (0 ..< 5).map { self.linkedId($0) } + [self.forumId]
    }

    private let communityIds: [Int] = [0, 1, 2, 3]

    /// What the old views made now give, and what one view read now gives, for the same communities.
    private func assertSummariesAgree(_ ids: [PeerId], _ message: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let old = try self.value(communityChatListItemSummaries(postbox: self.postbox, communityIds: ids), file: file, line: line)
        let new = try self.value(self.postbox.transaction { transaction -> [PeerId: CommunityChatListItemSummary] in
            return communityChatListItemSummaries(view: transaction.linkedChatsSummary(peerIds: ids), communityIds: ids)
        }, file: file, line: line)
        XCTAssertEqual(new, old, message, file: file, line: line)
    }

    func testOneViewGivesWhatTheThreeViewsGave() throws {
        for seed in [UInt64(5), 17, 101] {
            var random = CommunitySummarySplitMix(seed: seed)
            var nextId: [PeerId: Int32] = [:]
            let _ = try self.value(self.postbox.transaction { transaction -> Void in
                var peers: [Peer] = [self.community(0, collapsed: true), self.community(1, collapsed: true), self.community(2, collapsed: false), self.community(3, collapsed: true), self.forum]
                peers.append(contentsOf: (0 ..< 5).map { self.group($0) })
                peers.append(contentsOf: (0 ..< 3).map { self.user($0, name: "User \($0)") })
                transaction.updatePeersInternal(peers, update: { _, updated in updated })
                // Community 3 has no cached data.
                for i in 0 ..< 3 {
                    transaction.updatePeerCachedData(peerIds: [self.communityId(i)], update: { _, _ in self.cachedData(links: [self.linkedId(i), self.linkedId(i + 1), self.forumId]) })
                }
            })
            for step in 0 ..< 60 {
                let linked = self.linkedPool[random.int(self.linkedPool.count)]
                let kind = random.int(7)
                let _ = try self.value(self.postbox.transaction { transaction -> Void in
                    switch kind {
                    case 0, 1:
                        let id = (nextId[linked] ?? 0) + 1
                        nextId[linked] = id
                        let _ = transaction.addMessages([self.message(linked, id: id, timestamp: Int32(clamping: 100_000 + step * 10 + random.int(5)), author: self.userId(random.int(3)), threadId: linked == self.forumId ? Int64(clamping: 1 + random.int(2)) : nil)], location: .Random)
                    case 2:
                        transaction.resetIncomingReadStates([linked: [Namespaces.Message.Cloud: .idBased(maxIncomingReadId: 1, maxOutgoingReadId: 0, maxKnownId: 1, count: Int32(clamping: random.int(6)), markedUnread: random.int(4) == 0)]])
                    case 3:
                        // A draft moves the chat's list timestamp, not its top message.
                        transaction.setPeerChatInterfaceState(linked, state: StoredPeerChatInterfaceState(overrideChatTimestamp: Int32(clamping: 200_000 + random.int(100)), historyScrollMessageIndex: nil, associatedMessageIds: [], data: Data([UInt8(truncatingIfNeeded: step & 0xff)])))
                    case 4:
                        let community = random.int(3)
                        var links = self.linkedPool.filter { _ in random.int(3) == 0 }
                        if random.int(4) == 0 {
                            links.append(self.communityId(community))
                        }
                        transaction.updatePeerCachedData(peerIds: [self.communityId(community)], update: { _, _ in self.cachedData(links: links) })
                    case 5:
                        transaction.updatePeersInternal([self.user(random.int(3), name: "Renamed \(step)")], update: { _, updated in updated })
                    default:
                        transaction.updatePeersInternal([self.community(random.int(4), collapsed: random.int(2) == 0)], update: { _, updated in updated })
                    }
                })
                let ids = self.communityIds.filter { _ in random.int(3) != 0 }.map { self.communityId($0) }
                if ids.isEmpty {
                    continue
                }
                // The list can name a community twice (the old code made each id unique first).
                try self.assertSummariesAgree(ids + [ids[0]], "seed \(seed), step \(step), kind \(kind)")
            }
        }
    }

    /// No community has a linked chat: every summary says so, collapsed or not (the old code's own branch).
    func testWithoutLinkedChatsNoSummaryHasThem() throws {
        let _ = try self.value(self.postbox.transaction { transaction -> Void in
            transaction.updatePeersInternal([self.community(0, collapsed: true), self.community(1, collapsed: false)], update: { _, updated in updated })
            transaction.updatePeerCachedData(peerIds: [self.communityId(0)], update: { _, _ in self.cachedData(links: [self.communityId(0)]) })
        })
        try self.assertSummariesAgree([self.communityId(0), self.communityId(1)], "no links")
        let summaries = try self.value(self.postbox.transaction { transaction -> [PeerId: CommunityChatListItemSummary] in
            return communityChatListItemSummaries(view: transaction.linkedChatsSummary(peerIds: [self.communityId(0)]), communityIds: [self.communityId(0)])
        })
        XCTAssertEqual(summaries[self.communityId(0)]?.hasLinkedPeers, false)
        XCTAssertEqual(summaries[self.communityId(0)]?.collapsedInDialogs, false)
    }

    /// A chat linked to two communities whose newest message is the other community's: each community takes the newest
    /// of its own chats.
    func testAChatLinkedToTwoCommunities() throws {
        let _ = try self.value(self.postbox.transaction { transaction -> Void in
            transaction.updatePeersInternal([self.community(0, collapsed: true), self.community(1, collapsed: true), self.group(0), self.group(1), self.group(2), self.user(0, name: "User")], update: { _, updated in updated })
            transaction.updatePeerCachedData(peerIds: [self.communityId(0)], update: { _, _ in self.cachedData(links: [self.linkedId(0), self.linkedId(1)]) })
            transaction.updatePeerCachedData(peerIds: [self.communityId(1)], update: { _, _ in self.cachedData(links: [self.linkedId(1), self.linkedId(2)]) })
            let _ = transaction.addMessages([
                self.message(self.linkedId(0), id: 1, timestamp: 100_100, author: self.userId(0)),
                self.message(self.linkedId(1), id: 1, timestamp: 100_200, author: self.userId(0)),
                self.message(self.linkedId(2), id: 1, timestamp: 100_300, author: self.userId(0))
            ], location: .Random)
        })
        let ids = [self.communityId(0), self.communityId(1)]
        try self.assertSummariesAgree(ids, "shared chat")
        let summaries = try self.value(self.postbox.transaction { transaction -> [PeerId: CommunityChatListItemSummary] in
            return communityChatListItemSummaries(view: transaction.linkedChatsSummary(peerIds: ids), communityIds: ids)
        })
        XCTAssertEqual(summaries[self.communityId(0)]?.topMessage?.id.peerId, self.linkedId(1))
        XCTAssertEqual(summaries[self.communityId(1)]?.topMessage?.id.peerId, self.linkedId(2))
    }
}

/// Deterministic generator, so a failing step can be replayed.
private struct CommunitySummarySplitMix {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        self.state &+= 0x9E3779B97F4A7C15
        var z = self.state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func int(_ upperBound: Int) -> Int {
        return Int(truncatingIfNeeded: self.next() % UInt64(truncatingIfNeeded: max(upperBound, 1)))
    }
}
