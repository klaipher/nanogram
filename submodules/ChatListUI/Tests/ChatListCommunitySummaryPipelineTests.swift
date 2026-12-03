import Foundation
import XCTest
import Postbox
import SwiftSignalKit
import TelegramCore
@testable import ChatListUI

/// The chat list's collapsed communities (P6 done again, 2026-12-03): `chatListNodeViewUpdatesWithCommunitySummaries`
/// against the composition it replaced (`mapToSignal` of every list update to `communityChatListItemSummaries(postbox:
/// communityIds:)`, which made three views again per update), on a real Postbox with TelegramCore's seed. After every
/// scripted change, once the Postbox queue has run what it queued, both send the same list (rows, each community row's
/// message, author and unread count); a change of the list and a summary in one transaction goes out once, never as the
/// new list with the old summary first.
///
/// Written, not run by the agent (ChatListUI tests run only under Bazel). The same comparison with fixture types ran in
/// Postbox's `LinkedChatsSummaryPairingTests` (another process's writes included, which this file leaves out).
final class ChatListCommunitySummaryPipelineTests: XCTestCase {
    // Set in setUp, cleared in tearDown (one test class instance per test).
    // swiftlint:disable:next implicitly_unwrapped_optional
    private var postbox: Postbox!
    // swiftlint:disable:next implicitly_unwrapped_optional
    private var directory: URL!
    private var disposables: [Disposable] = []
    private let accountPeerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1))

    override func setUpWithError() throws {
        initializeAccountManagement()
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("chat-list-community-pipeline-" + UUID().uuidString)
        let encryption = ValueBoxEncryptionParameters(forceEncryptionIfNoSet: false, key: try XCTUnwrap(.init(data: Data(count: 32))), salt: try XCTUnwrap(.init(data: Data(count: 16))))
        let opened = try self.value(openPostbox(basePath: self.directory.path, seedConfiguration: telegramPostboxSeedConfiguration, encryptionParameters: encryption, timestampForAbsoluteTimeBasedOperations: 1_800_000_000, isMainProcess: true, isTemporary: false, isReadOnly: false, useCopy: false, useCaches: true, removeDatabaseOnError: false)
            |> filter { result in
                if case .upgrading = result {
                    return false
                }
                return true
            })
        guard case let .postbox(postbox) = opened else {
            throw NSError(domain: "ChatListCommunitySummaryPipelineTests", code: 1)
        }
        self.postbox = postbox
    }

    override func tearDownWithError() throws {
        for disposable in self.disposables {
            disposable.dispose()
        }
        self.disposables = []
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

    private func write(_ f: @escaping (Transaction) -> Void, file: StaticString = #filePath, line: UInt = #line) throws {
        let _ = try self.value(self.postbox.transaction { transaction -> Void in
            f(transaction)
        }, file: file, line: line)
    }

    /// Waits until the Postbox queue has run what it queued, and what that queued, a few hops deep (the old composition
    /// needs three).
    private func settle() {
        for _ in 0 ..< 6 {
            Postbox.sharedQueue.sync {}
        }
    }

    // MARK: - Peers

    private func communityId(_ i: Int) -> PeerId {
        return PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(Int64(clamping: 8000 + i)))
    }

    private func linkedId(_ i: Int) -> PeerId {
        return PeerId(namespace: Namespaces.Peer.CloudGroup, id: PeerId.Id._internalFromInt64Value(Int64(clamping: 8100 + i)))
    }

    private func rootId(_ i: Int) -> PeerId {
        return PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(Int64(clamping: 8200 + i)))
    }

    private func community(_ i: Int) -> TelegramCommunity {
        return TelegramCommunity(id: self.communityId(i), accessHash: nil, title: "Community \(i)", photo: [], creationDate: 0, participationStatus: .member, flags: [], collapsedInDialogs: true, adminRights: nil, defaultBannedRights: nil)
    }

    private func group(_ i: Int) -> TelegramGroup {
        return TelegramGroup(id: self.linkedId(i), title: "Group \(i)", photo: [], participantCount: 1, role: .member, membership: .Member, flags: [], defaultBannedRights: nil, migrationReference: nil, creationDate: 0, version: 0)
    }

    private func user(_ i: Int, name: String) -> TelegramUser {
        return TelegramUser(id: self.rootId(i), accessHash: nil, firstName: name, lastName: nil, username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
    }

    private func links(_ links: [PeerId]) -> CachedCommunityData {
        return CachedCommunityData(about: nil, photo: nil, linkedPeers: links.map { CachedCommunityData.CommunityLinkedPeer(peerId: $0, visible: true) }, adminsCount: nil, pendingRequests: nil, peerStatusSettings: nil)
    }

    private func message(_ peerId: PeerId, id: Int32, timestamp: Int32, author: PeerId?, text: String) -> StoreMessage {
        return StoreMessage(id: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: timestamp, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: author, text: text, attributes: [], media: [])
    }

    private func setUnread(_ transaction: Transaction, _ peerId: PeerId, _ count: Int32) {
        transaction.resetIncomingReadStates([peerId: [Namespaces.Message.Cloud: .idBased(maxIncomingReadId: 1, maxOutgoingReadId: 0, maxKnownId: 1, count: count, markedUnread: false)]])
    }

    /// Two collapsed communities (0 links chats 0 and 1, 1 links chats 2 and 3, not in the list), three root chats with
    /// a message each; the seed's hole at the top of the list removed.
    private func seed() throws {
        try self.write { transaction in
            if let hole = self.postbox.seedConfiguration.initializeChatListWithHole.topLevel {
                transaction.replaceChatListHole(groupId: .root, index: hole.index, hole: nil)
            }
            var peers: [Peer] = [self.community(0), self.community(1)]
            peers.append(contentsOf: (0 ..< 4).map { self.group($0) })
            peers.append(contentsOf: (0 ..< 3).map { self.user($0, name: "User \($0)") })
            transaction.updatePeersInternal(peers, update: { _, updated in updated })
            transaction.updatePeerCachedData(peerIds: [self.communityId(0)], update: { _, _ in self.links([self.linkedId(0), self.linkedId(1)]) })
            transaction.updatePeerCachedData(peerIds: [self.communityId(1)], update: { _, _ in self.links([self.linkedId(2), self.linkedId(3)]) })
            for i in 0 ..< 2 {
                transaction.updatePeerChatListInclusion(self.communityId(i), inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: Int32(clamping: 100_000 + i)))
            }
            for i in 0 ..< 3 {
                transaction.updatePeerChatListInclusion(self.rootId(i), inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
                let _ = transaction.addMessages([self.message(self.rootId(i), id: 1, timestamp: Int32(clamping: 100_010 + i), author: self.rootId(i), text: "root \(i)")], location: .Random)
            }
            let _ = transaction.addMessages([
                self.message(self.linkedId(0), id: 1, timestamp: 100_020, author: self.rootId(0), text: "L0"),
                self.message(self.linkedId(2), id: 1, timestamp: 100_021, author: self.rootId(1), text: "L2")
            ], location: .Random)
        }
    }

    // MARK: - The two compositions

    /// What a test compares of an update: each row's id, message, its author and unread count; the type; a scroll position.
    private struct Digest: Equatable, CustomStringConvertible {
        var rows: [String]
        var type: ViewUpdateType
        var hasScrollPosition: Bool

        var description: String {
            return "\(self.type) \(self.rows)"
        }
    }

    private func digest(_ update: ChatListNodeViewUpdate) -> Digest {
        let rows = update.list.items.map { item -> String in
            let message = item.messages.first
            return "\(item.id) \(message?.text ?? "-") by \(message?.author?.debugDisplayTitle ?? "-") unread \(item.readCounters?.count ?? 0)"
        }
        return Digest(rows: rows, type: update.type, hasScrollPosition: update.scrollPosition != nil)
    }

    private func listUpdates() -> Signal<ChatListNodeViewUpdate, NoError> {
        let accountPeerId = self.accountPeerId
        return self.postbox.tailChatListView(groupId: .root, count: 20, summaryComponents: ChatListEntrySummaryComponents())
        |> map { view, type -> ChatListNodeViewUpdate in
            return ChatListNodeViewUpdate(list: EngineChatList(view, accountPeerId: accountPeerId), type: type, scrollPosition: nil)
        }
    }

    /// ChatListNodeLocation before 2026-12-03: three views made again for every update.
    private func oldComposition(_ updates: Signal<ChatListNodeViewUpdate, NoError>) -> Signal<ChatListNodeViewUpdate, NoError> {
        guard let postbox = self.postbox else {
            return .never()
        }
        return updates
        |> mapToSignal { update -> Signal<ChatListNodeViewUpdate, NoError> in
            let base = chatListNodeViewUpdateBase(update)
            if base.communityIds.isEmpty {
                return .single(base.update)
            }
            var isFirst = true
            return communityChatListItemSummaries(postbox: postbox, communityIds: base.communityIds)
            |> map { summaries -> ChatListNodeViewUpdate in
                let result = chatListNodeViewUpdate(base: base, summaries: summaries, isFirst: isFirst)
                isFirst = false
                return result
            }
        }
    }

    private final class Recorder {
        private let lock = NSLock()
        private var recorded: [Digest] = []

        func record(_ digest: Digest) {
            self.lock.lock()
            self.recorded.append(digest)
            self.lock.unlock()
        }

        var values: [Digest] {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.recorded
        }
    }

    private func observe(_ signal: Signal<ChatListNodeViewUpdate, NoError>) -> Recorder {
        let recorder = Recorder()
        self.disposables.append(signal.start(next: { [weak self] update in
            guard let self else {
                return
            }
            recorder.record(self.digest(update))
        }))
        return recorder
    }

    private func start() -> (old: Recorder, new: Recorder) {
        let old = self.observe(self.oldComposition(self.listUpdates()))
        let new = self.observe(chatListNodeViewUpdatesWithCommunitySummaries(postbox: self.postbox, updates: self.listUpdates()))
        self.settle()
        return (old, new)
    }

    private func assertSame(_ recorders: (old: Recorder, new: Recorder), _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(recorders.new.values.last, message, file: file, line: line)
        XCTAssertEqual(recorders.new.values.last?.rows, recorders.old.values.last?.rows, message, file: file, line: line)
    }

    // MARK: - Tests

    func testTheStartShowsTheSameRows() throws {
        try self.seed()
        let recorders = self.start()
        self.assertSame(recorders, "start")
        XCTAssertTrue(recorders.new.values.last?.rows.contains(where: { $0.contains("L0") }) ?? false, "community 0 shows its linked chat's message")
    }

    /// A getDifference batch: a root chat and a linked chat get messages in one transaction. One output each, with both.
    func testAListAndASummaryChangedInOneTransactionGoOutOnce() throws {
        try self.seed()
        let recorders = self.start()
        let newCount = recorders.new.values.count
        let oldCount = recorders.old.values.count
        try self.write { transaction in
            let _ = transaction.addMessages([
                self.message(self.rootId(0), id: 2, timestamp: 100_100, author: self.rootId(0), text: "root again"),
                self.message(self.linkedId(1), id: 1, timestamp: 100_101, author: self.rootId(2), text: "L1")
            ], location: .Random)
            self.setUnread(transaction, self.linkedId(1), 3)
        }
        self.settle()
        self.assertSame(recorders, "after the batch")
        XCTAssertEqual(recorders.new.values.count - newCount, 1, "\(recorders.new.values.dropFirst(newCount))")
        XCTAssertEqual(recorders.old.values.count - oldCount, 1)
        XCTAssertTrue(recorders.new.values.last?.rows.contains(where: { $0.contains("L1 by User 2 unread 3") }) ?? false)
    }

    /// The list changes with a community's links in one transaction: the new links' message goes out with the list.
    func testLinksChangedWithTheList() throws {
        try self.seed()
        let recorders = self.start()
        try self.write { transaction in
            transaction.updatePeerCachedData(peerIds: [self.communityId(0)], update: { _, _ in self.links([self.linkedId(0), self.linkedId(2)]) })
            let _ = transaction.addMessages([self.message(self.rootId(1), id: 2, timestamp: 100_200, author: self.rootId(1), text: "root again")], location: .Random)
        }
        self.settle()
        self.assertSame(recorders, "after the links changed")
    }

    /// The list changes with a rename of the author of a community's message: both show the new name.
    func testARenameWithTheListShowsTheNewName() throws {
        try self.seed()
        let recorders = self.start()
        try self.write { transaction in
            transaction.updatePeersInternal([self.user(0, name: "Renamed")], update: { _, updated in updated })
            let _ = transaction.addMessages([self.message(self.rootId(1), id: 2, timestamp: 100_300, author: self.rootId(1), text: "root again")], location: .Random)
        }
        self.settle()
        self.assertSame(recorders, "after the rename")
        XCTAssertTrue(recorders.new.values.last?.rows.contains(where: { $0.contains("L0 by Renamed") }) ?? false)
    }

    /// A read in a linked chat changes no row: both send the new count with the same list, as `.Generic`.
    func testAReadInALinkedChatAlone() throws {
        try self.seed()
        let recorders = self.start()
        try self.write { transaction in
            self.setUnread(transaction, self.linkedId(2), 4)
        }
        self.settle()
        self.assertSame(recorders, "after the read")
        XCTAssertEqual(recorders.new.values.last?.type, .Generic)
        XCTAssertTrue(recorders.new.values.last?.rows.contains(where: { $0.contains("L2 by User 1 unread 4") }) ?? false)
    }

    /// Random sessions: messages in root and linked chats, reads, links, renames with a list change, a community
    /// expanded and collapsed again.
    func testRandomSessionsMatchTheOldComposition() throws {
        try self.seed()
        let recorders = self.start()
        var random = PipelineSplitMix(seed: 23)
        var nextId: [PeerId: Int32] = [:]
        for step in 0 ..< 60 {
            let kind = random.int(6)
            let a = random.int(4)
            let b = random.int(3)
            let c = random.int(5)
            try self.write { transaction in
                func nextMessageId(_ peerId: PeerId) -> Int32 {
                    let id = (nextId[peerId] ?? 1) + 1
                    nextId[peerId] = id
                    return id
                }
                let timestamp = Int32(clamping: 101_000 + step * 10)
                switch kind {
                case 0:
                    let _ = transaction.addMessages([self.message(self.rootId(b), id: nextMessageId(self.rootId(b)), timestamp: timestamp, author: self.rootId(b), text: "r\(step)")], location: .Random)
                case 1:
                    let _ = transaction.addMessages([self.message(self.linkedId(a), id: nextMessageId(self.linkedId(a)), timestamp: timestamp, author: self.rootId(b), text: "l\(step)")], location: .Random)
                case 2:
                    self.setUnread(transaction, self.linkedId(a), Int32(clamping: c))
                case 3:
                    transaction.updatePeerCachedData(peerIds: [self.communityId(b % 2)], update: { _, _ in self.links((0 ..< 4).filter { ($0 + c) % 3 != 0 }.map { self.linkedId($0) }) })
                case 4:
                    transaction.updatePeersInternal([self.user(b, name: "User \(step)")], update: { _, updated in updated })
                    let _ = transaction.addMessages([self.message(self.rootId(b), id: nextMessageId(self.rootId(b)), timestamp: timestamp, author: self.rootId(b), text: "r\(step)")], location: .Random)
                default:
                    let collapsed = c != 0
                    transaction.updatePeersInternal([TelegramCommunity(id: self.communityId(b % 2), accessHash: nil, title: "Community \(b % 2)", photo: [], creationDate: 0, participationStatus: .member, flags: [], collapsedInDialogs: collapsed, adminRights: nil, defaultBannedRights: nil)], update: { _, updated in updated })
                }
            }
            self.settle()
            self.assertSame(recorders, "step \(step), kind \(kind)")
        }
    }
}

/// Deterministic generator, so a failing step can be replayed.
private struct PipelineSplitMix {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func int(_ upperBound: Int) -> Int {
        self.state &+= 0x9E3779B97F4A7C15
        var z = self.state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        return Int(truncatingIfNeeded: z % UInt64(truncatingIfNeeded: max(upperBound, 1)))
    }
}
