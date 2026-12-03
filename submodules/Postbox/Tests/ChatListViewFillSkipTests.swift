import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// Notification settings that only say whether the chat is muted.
final class FixtureNotificationSettings: PeerNotificationSettings {
    static let register: Void = {
        declareEncodable(FixtureNotificationSettings.self, f: { FixtureNotificationSettings(decoder: $0) })
    }()

    let isMuted: Bool

    init(isMuted: Bool) {
        self.isMuted = isMuted
    }

    init(decoder: PostboxDecoder) {
        self.isMuted = decoder.decodeBoolForKey("m", orElse: false)
    }

    func encode(_ encoder: PostboxEncoder) {
        encoder.encodeBool(self.isMuted, forKey: "m")
    }

    func isRemovedFromTotalUnreadCount(default: Bool) -> Bool {
        return self.isMuted
    }

    var behavior: PeerNotificationSettingsBehavior {
        return .none
    }

    func isEqual(to other: PeerNotificationSettings) -> Bool {
        return (other as? FixtureNotificationSettings)?.isMuted == self.isMuted
    }
}

/// Deterministic generator, so a failing seed can be replayed.
struct FixtureRandom {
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

    mutating func bool() -> Bool {
        return self.next() & 1 == 1
    }
}

/// A secret chat: it takes its notification settings and contact status from its user, as
/// TelegramCore's does (`notificationSettingsPeerId`).
final class FixtureSecretChat: Peer {
    static let register: Void = {
        declareEncodable(FixtureSecretChat.self, f: { FixtureSecretChat(decoder: $0) })
    }()

    let id: PeerId
    let userId: PeerId

    init(id: PeerId, userId: PeerId) {
        self.id = id
        self.userId = userId
    }

    init(decoder: PostboxDecoder) {
        self.id = PeerId(decoder.decodeInt64ForKey("i", orElse: 0))
        self.userId = PeerId(decoder.decodeInt64ForKey("u", orElse: 0))
    }

    func encode(_ encoder: PostboxEncoder) {
        encoder.encodeInt64(self.id.toInt64(), forKey: "i")
        encoder.encodeInt64(self.userId.toInt64(), forKey: "u")
    }

    var indexName: PeerIndexNameRepresentation { return .title(title: "secret", addressNames: []) }
    var associatedPeerId: PeerId? { return self.userId }
    var associatedPeerOverridesIdentity: Bool { return true }
    var notificationSettingsPeerId: PeerId? { return self.userId }
    var associatedMediaIds: [MediaId]? { return nil }
    var timeoutAttribute: UInt32? { return nil }

    func isEqual(_ other: Peer) -> Bool {
        guard let other = other as? FixtureSecretChat else { return false }
        return other.id == self.id && other.userId == self.userId
    }
}

/// A chat list space used to re-query the table on every transaction (`if true ||
/// hadRemovals`). It now keeps its window exactly: a half that holds every chat of its side
/// (exhausted) is not queried, a chat that comes in beyond it goes in directly, and a folder
/// decides again only for the chats a transaction names. These tests run views in the old
/// refill-every-time mode next to views in the new mode over random transactions and require
/// identical output after each one, and the same rows as a view opened then.
final class ChatListViewFillSkipTests: XCTestCase {
    private var fixture: PostboxFixture!
    private let namespace = PostboxFixture.messageNamespace
    private let archive = PeerGroupId(rawValue: 1)

    override func setUp() {
        super.setUp()
        let _ = FixtureNotificationSettings.register
        let _ = FixtureSecretChat.register
        self.fixture = PostboxFixture(name: "ChatListViewFillSkipTests", seedConfiguration: ChatListViewFillSkipTests.seedConfiguration())
    }

    override func tearDown() {
        ChatListViewTestHooks.alwaysRefillSpaces = false
        self.fixture.close()
        self.fixture = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func peerId(_ i: Int) -> PeerId {
        return MessageHistoryTableFixture.peerId(Int64(5000 + i))
    }

    private func message(peerId: PeerId, id: Int32, timestamp: Int32, text: String = "") -> StoreMessage {
        return MessageHistoryTableFixture.storeMessage(id: MessageId(peerId: peerId, namespace: self.namespace, id: id), timestamp: timestamp, text: text, flags: [.Incoming])
    }

    /// A folder whose result depends on every input the predicate is given.
    private func folderPredicate(pinned: [PeerId] = [], include: Set<PeerId> = [], exclude: Set<PeerId> = [], archive: Bool) -> ChatListFilterPredicate {
        return ChatListFilterPredicate(includePeerIds: include, excludePeerIds: exclude, pinnedPeerIds: pinned, messageCounterKind: nil, includeAdditionalPeerGroupIds: archive ? [self.archive] : [], include: { peer, isRemovedFromTotalUnreadCount, isUnread, isContact, _ in
            let title = (peer as? FixturePeer)?.title ?? ""
            if title.hasSuffix("x") {
                return false
            }
            if isRemovedFromTotalUnreadCount && !isUnread {
                return false
            }
            if isContact {
                return true
            }
            return isUnread || title.count % 3 == 0
        })
    }

    /// Chats with something unread, a counted mention included, in the main list and the archive (the chat list's
    /// "Show Unread" mode).
    private func unreadPredicate(pinned: [PeerId]) -> ChatListFilterPredicate {
        return ChatListFilterPredicate(includePeerIds: [], excludePeerIds: [], pinnedPeerIds: pinned, messageCounterKind: .mention, includeAdditionalPeerGroupIds: [self.archive], include: { _, _, isUnread, _, hasMention in
            return isUnread || hasMention == true
        })
    }

    /// The contacts' chats that are not muted.
    private func contactsPredicate() -> ChatListFilterPredicate {
        return ChatListFilterPredicate(includePeerIds: [], excludePeerIds: [], pinnedPeerIds: [], messageCounterKind: nil, includeAdditionalPeerGroupIds: [], include: { _, isRemovedFromTotalUnreadCount, _, isContact, _ in
            return isContact && !isRemovedFromTotalUnreadCount
        })
    }

    /// The account's global notification settings live in this preferences entry: a first byte of 1 mutes every chat
    /// without settings of its own.
    private static let globalSettingsKey = ValueBoxKey("g")

    private static func seedConfiguration() -> SeedConfiguration {
        return MessageHistoryTableFixture.makeSeedConfiguration(globalNotificationSettings: { transaction in
            guard let entry = transaction.getPreferencesEntry(key: ChatListViewFillSkipTests.globalSettingsKey), entry.data.first == 1 else {
                return nil
            }
            return PostboxGlobalNotificationSettings(defaultIncludePeer: { _ in false })
        })
    }

    /// A view opened in both modes, and how to open it again.
    private struct ViewPair {
        let name: String
        let make: () -> Signal<(ChatListView, ViewUpdateType), NoError>
        let legacy: PostboxFixture.Recorder<ChatListView>
        let current: PostboxFixture.Recorder<ChatListView>
    }

    private func observePair(_ name: String, _ make: @escaping () -> Signal<(ChatListView, ViewUpdateType), NoError>) -> ViewPair {
        ChatListViewTestHooks.alwaysRefillSpaces = true
        let legacy = self.fixture.observe(make() |> map { $0.0 })
        legacy.waitForValues(count: 1)
        ChatListViewTestHooks.alwaysRefillSpaces = false
        let current = self.fixture.observe(make() |> map { $0.0 })
        current.waitForValues(count: 1)
        return ViewPair(name: name, make: make, legacy: legacy, current: current)
    }

    /// The first value of a view opened now and closed again: the view built from scratch.
    private func freshView(_ make: () -> Signal<(ChatListView, ViewUpdateType), NoError>, file: StaticString = #file, line: UInt = #line) -> ChatListView? {
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var first: ChatListView?
        let disposable = make().start(next: { view, _ in
            lock.lock()
            if first == nil {
                first = view
                semaphore.signal()
            }
            lock.unlock()
        })
        if semaphore.wait(timeout: .now() + 10.0) == .timedOut {
            XCTFail("a fresh view gave no value", file: file, line: line)
        }
        disposable.dispose()
        lock.lock()
        defer { lock.unlock() }
        return first
    }

    private func describe(_ view: ChatListView?) -> String {
        guard let view = view else {
            return "nil"
        }
        let entries = view.entries.map { entry -> String in
            switch entry {
            case let .MessageEntry(data):
                return "\(data.index.messageIndex.id.peerId.id._internalGetInt64Value())@\(data.index.messageIndex.timestamp)\(data.index.pinningIndex.map { "p\($0)" } ?? "")"
            case let .HoleEntry(hole):
                return "hole@\(hole.index.timestamp)"
            }
        }
        return "[\(entries.joined(separator: ", "))] earlier: \(String(describing: view.earlierIndex)) later: \(String(describing: view.laterIndex))"
    }

    /// The rows a view shows, in order, and where its window ends: everything a fill decides.
    private struct Rows: Equatable {
        let indices: [ChatListIndex]
        let holes: [Bool]
        let earlierIndex: ChatListIndex?
        let laterIndex: ChatListIndex?

        init(_ view: ChatListView?) {
            self.indices = view?.entries.map(\.index) ?? []
            self.holes = view?.entries.map { entry in
                if case .HoleEntry = entry {
                    return true
                }
                return false
            } ?? []
            self.earlierIndex = view?.earlierIndex
            self.laterIndex = view?.laterIndex
        }
    }

    /// Each live view in the new mode shows what the old mode shows, row for row, and the rows a fresh view of the
    /// same place shows.
    private func assertSame(_ pairs: [ViewPair], step: String, file: StaticString = #file, line: UInt = #line) -> Bool {
        var same = true
        for pair in pairs {
            let legacy = pair.legacy.values.last
            let current = pair.current.values.last
            if legacy?.entries != current?.entries || legacy?.earlierIndex != current?.earlierIndex || legacy?.laterIndex != current?.laterIndex {
                XCTFail("\(pair.name) differs after \(step)\nold: \(self.describe(legacy))\nnew: \(self.describe(current))", file: file, line: line)
                same = false
            }
            let fresh = self.freshView(pair.make, file: file, line: line)
            if Rows(fresh) != Rows(current) {
                XCTFail("\(pair.name) differs from a fresh view after \(step)\nfresh: \(self.describe(fresh))\nlive: \(self.describe(current))", file: file, line: line)
                same = false
            }
        }
        return same
    }

    // MARK: - Equivalence

    func testRandomTransactionsGiveTheSameViewsAsRefillingEveryTime() {
        for seed: UInt64 in [1, 2, 3, 4, 5, 6] {
            if !self.runRandomTransactions(seed: seed, count: 250) {
                break
            }
            self.fixture.close()
            self.fixture = PostboxFixture(name: "ChatListViewFillSkipTests", seedConfiguration: ChatListViewFillSkipTests.seedConfiguration())
        }
    }

    /// Returns false after the first mismatch so one bad seed reports once.
    private func runRandomTransactions(seed: UInt64, count: Int) -> Bool {
        var random = FixtureRandom(seed: seed)
        let peerCount = 36
        var nextMessageId: [PeerId: Int32] = [:]
        var messageIds: [PeerId: [Int32]] = [:]
        var timestamp: Int32 = 10_000
        var titleVersion: [PeerId: Int] = [:]

        func title(_ peerId: PeerId, _ version: Int) -> String {
            return "c\(peerId.id._internalGetInt64Value() % 100)-\(version)" + (version % 4 == 3 ? "x" : "")
        }

        // Seed: chats in the main list and the archive, some with several messages.
        self.fixture.transaction { transaction in
            var peers: [Peer] = []
            for i in 0 ..< peerCount {
                let peerId = self.peerId(i)
                titleVersion[peerId] = i % 5
                peers.append(FixturePeer(id: peerId, title: title(peerId, i % 5), isForum: i % 9 == 8))
            }
            transaction.updatePeersInternal(peers, update: { _, updated in updated })
            for i in 0 ..< peerCount {
                let peerId = self.peerId(i)
                transaction.updatePeerChatListInclusion(peerId, inclusion: .ifHasMessagesOrOneOf(groupId: i % 6 == 5 ? self.archive : .root, pinningIndex: nil, minTimestamp: nil))
                var stored: [StoreMessage] = []
                for _ in 0 ..< 1 + i % 3 {
                    let id = (nextMessageId[peerId] ?? 0) + 1
                    nextMessageId[peerId] = id
                    messageIds[peerId, default: []].append(id)
                    timestamp += Int32(truncatingIfNeeded: 1 + random.int(20))
                    stored.append(self.message(peerId: peerId, id: id, timestamp: timestamp))
                }
                let _ = transaction.addMessages(stored, location: .Random)
                if i % 4 == 0 {
                    transaction.resetIncomingReadStates([peerId: [self.namespace: .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 10, count: 2, markedUnread: false)]])
                }
            }
            transaction.setPinnedItemIds(groupId: .root, itemIds: [.peer(self.peerId(1)), .peer(self.peerId(7))])
            transaction.replaceContactPeerIds(Set([self.peerId(2), self.peerId(3), self.peerId(11)]))
        }

        let middle = ChatListIndex(pinningIndex: nil, messageIndex: MessageIndex(id: MessageId(peerId: self.peerId(0), namespace: self.namespace, id: 1), timestamp: Int32(clamping: Int64(timestamp) - 300)))
        let summary = ChatListEntrySummaryComponents(counterKinds: [.mention])
        let smallCount = 4 + Int(seed % 8)
        guard let postbox = self.fixture.postbox else {
            XCTFail("no postbox")
            return false
        }
        let pairs: [ViewPair] = [
            self.observePair("main list", { postbox.tailChatListView(groupId: .root, count: 8, summaryComponents: summary) }),
            self.observePair("main list, middle", { postbox.aroundChatListView(groupId: .root, index: middle, count: 6, summaryComponents: summary) }),
            self.observePair("archive", { postbox.tailChatListView(groupId: self.archive, count: 8, summaryComponents: summary) }),
            self.observePair("folder", { postbox.tailChatListView(groupId: .root, filterPredicate: self.folderPredicate(pinned: [self.peerId(4), self.peerId(1)], archive: true), count: 6, summaryComponents: summary) }),
            self.observePair("large folder", { postbox.tailChatListView(groupId: .root, filterPredicate: self.folderPredicate(include: [self.peerId(5)], exclude: [self.peerId(6)], archive: false), count: 40, summaryComponents: summary) }),
            self.observePair("folder, middle", { postbox.aroundChatListView(groupId: .root, filterPredicate: self.folderPredicate(archive: true), index: middle, count: 5, summaryComponents: summary) }),
            // Folders that match fewer chats than they ask for, so neither half of the window is ever full.
            self.observePair("unread folder", { postbox.tailChatListView(groupId: .root, filterPredicate: self.unreadPredicate(pinned: [self.peerId(9)]), count: 50, summaryComponents: summary) }),
            self.observePair("contacts folder", { postbox.tailChatListView(groupId: .root, filterPredicate: self.contactsPredicate(), count: 50, summaryComponents: summary) }),
            self.observePair("unread folder, middle", { postbox.aroundChatListView(groupId: .root, filterPredicate: self.unreadPredicate(pinned: []), index: middle, count: 7, summaryComponents: summary) }),
            // Windows about as large as what they match, so they fill up and run short again; a
            // size per seed, since how many chats they match drifts.
            self.observePair("unread folder, small", { postbox.tailChatListView(groupId: .root, filterPredicate: self.unreadPredicate(pinned: []), count: smallCount, summaryComponents: summary) }),
            self.observePair("archive, small", { postbox.tailChatListView(groupId: self.archive, count: smallCount, summaryComponents: summary) }),
        ]
        if !self.assertSame(pairs, step: "seed \(seed) start") {
            return false
        }

        var hidden: [PeerId: Int] = [:]
        for step in 0 ..< count {
            var described: [String] = []
            self.fixture.transaction { transaction in
                for _ in 0 ..< 1 + random.int(2) {
                    let peerId = self.peerId(random.int(peerCount))
                    switch random.int(22) {
                    case 0, 1:
                        let id = (nextMessageId[peerId] ?? 0) + 1
                        nextMessageId[peerId] = id
                        messageIds[peerId, default: []].append(id)
                        timestamp += Int32(truncatingIfNeeded: 1 + random.int(30))
                        let _ = transaction.addMessages([self.message(peerId: peerId, id: id, timestamp: timestamp)], location: .Random)
                        described.append("message \(peerId.id)")
                    case 2:
                        if let id = messageIds[peerId]?.popLast() {
                            transaction.deleteMessages([MessageId(peerId: peerId, namespace: self.namespace, id: id)], forEachMedia: nil)
                            described.append("delete \(peerId.id)")
                        }
                    case 3:
                        // An edit keeps the chat's index: removed and inserted in place.
                        if let id = messageIds[peerId]?.last {
                            let text = "edit \(random.next())"
                            transaction.updateMessage(MessageId(peerId: peerId, namespace: self.namespace, id: id), update: { current in
                                return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: current.timestamp, flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags, localTags: current.localTags, forwardInfo: nil, authorId: nil, text: text, attributes: [], media: []))
                            })
                            described.append("edit \(peerId.id)")
                        }
                    case 4:
                        let version = (titleVersion[peerId] ?? 0) + 1
                        titleVersion[peerId] = version
                        transaction.updatePeersInternal([FixturePeer(id: peerId, title: title(peerId, version), isForum: peerId.id._internalGetInt64Value() % 9 == 8)], update: { _, updated in updated })
                        described.append("rename \(peerId.id)")
                    case 5:
                        let unread = random.bool()
                        transaction.resetIncomingReadStates([peerId: [self.namespace: .idBased(maxIncomingReadId: unread ? 0 : 10, maxOutgoingReadId: 0, maxKnownId: 10, count: unread ? 3 : 0, markedUnread: false)]])
                        described.append("read state \(peerId.id) \(unread)")
                    case 6:
                        transaction.applyMarkUnread(peerId: peerId, namespace: self.namespace, value: random.bool(), interactive: false)
                        described.append("mark unread \(peerId.id)")
                    case 7:
                        transaction.updateCurrentPeerNotificationSettings([peerId: FixtureNotificationSettings(isMuted: random.bool())])
                        described.append("mute \(peerId.id)")
                    case 8:
                        var contacts = Set<PeerId>()
                        for _ in 0 ..< random.int(6) {
                            contacts.insert(self.peerId(random.int(peerCount)))
                        }
                        transaction.replaceContactPeerIds(contacts)
                        described.append("contacts")
                    case 9:
                        transaction.updatePeerCachedData(peerIds: [peerId], update: { _, _ in FixtureCachedPeerData(peerIds: [self.peerId(random.int(peerCount))]) })
                        described.append("cached data \(peerId.id)")
                    case 10:
                        if let index = hidden.removeValue(forKey: peerId) {
                            transaction.removeChatHidden(peerId: peerId, index: index)
                            described.append("unhide \(peerId.id)")
                        } else {
                            hidden[peerId] = transaction.addChatHidden(peerId: peerId)
                            described.append("hide \(peerId.id)")
                        }
                    case 11:
                        // A draft: a newer override timestamp moves the chat, a text-only one does not.
                        let override: Int32? = random.bool() ? Int32(clamping: Int64(timestamp) + Int64(random.int(50))) : nil
                        transaction.setPeerChatInterfaceState(peerId, state: StoredPeerChatInterfaceState(overrideChatTimestamp: override, historyScrollMessageIndex: nil, associatedMessageIds: [], data: Data([UInt8(truncatingIfNeeded: random.next())])))
                        described.append("draft \(peerId.id)")
                    case 12:
                        var pinned: [PinnedItemId] = []
                        for _ in 0 ..< random.int(4) {
                            let item = PinnedItemId.peer(self.peerId(random.int(peerCount)))
                            if !pinned.contains(item) {
                                pinned.append(item)
                            }
                        }
                        transaction.setPinnedItemIds(groupId: .root, itemIds: pinned)
                        described.append("pin \(pinned.count)")
                    case 13:
                        // A chat archived, unarchived or taken out of the list; every other time
                        // one of the folders' pinned chats (1, 4, 9). Their space takes chats from
                        // every group, so a move reaches it as a removal from one group and an
                        // insert into the other, at the same row, in the groups' dictionary order.
                        let moved = random.bool() ? [self.peerId(1), self.peerId(4), self.peerId(9)][random.int(3)] : peerId
                        let groupId: PeerGroupId = random.bool() ? self.archive : .root
                        transaction.updatePeerChatListInclusion(moved, inclusion: random.int(5) == 0 ? .notIncluded : .ifHasMessagesOrOneOf(groupId: groupId, pinningIndex: nil, minTimestamp: nil))
                        described.append("move \(moved.id) \(groupId.rawValue)")
                    case 14:
                        transaction.putItemCacheEntry(id: ItemCacheEntryId(collectionId: 1, key: ValueBoxKey(length: 8)), entry: CodableEntry(data: Data([UInt8(truncatingIfNeeded: random.next())])))
                        described.append("item cache")
                    case 15:
                        transaction.setPreferencesEntry(key: ValueBoxKey("p\(random.int(3))"), value: PreferencesEntry(data: Data([UInt8(truncatingIfNeeded: random.next())])))
                        described.append("preferences")
                    case 16:
                        // A mention counted or read: the unread folder's counter test.
                        let count = Int32(truncatingIfNeeded: random.int(2))
                        transaction.resetMessageCounter(MessageCounterKey(peerId: peerId, threadId: nil, kind: .mention), holeUpperBound: nextMessageId[peerId] ?? 1, count: count, confirmed: true, answerMessageIds: [])
                        described.append("mentions \(peerId.id) \(count)")
                    case 17:
                        // Every chat without settings of its own muted or unmuted, as TelegramCore writes it.
                        let muted = random.bool()
                        transaction.setPreferencesEntry(key: ChatListViewFillSkipTests.globalSettingsKey, value: PreferencesEntry(data: Data([muted ? 1 : 0])))
                        transaction.globalNotificationSettingsUpdated()
                        described.append("global settings \(muted)")
                    case 18:
                        // A hole in the main list or the archive, somewhere among the chats.
                        let groupId: PeerGroupId = random.bool() ? self.archive : .root
                        let holeTimestamp = Int32(clamping: 10_000 + random.int(Int(timestamp) - 10_000 + 1))
                        transaction.addChatListHole(groupId: groupId, hole: ChatListHole(index: MessageIndex(id: MessageId(peerId: self.peerId(0), namespace: self.namespace, id: Int32(truncatingIfNeeded: 1 + random.int(1000))), timestamp: holeTimestamp)))
                        described.append("hole \(groupId.rawValue) @\(holeTimestamp)")
                    case 19:
                        let groupId: PeerGroupId = random.bool() ? self.archive : .root
                        let holes = transaction.allChatListHoles(groupId: groupId)
                        if !holes.isEmpty {
                            let hole = holes[random.int(holes.count)]
                            transaction.replaceChatListHole(groupId: groupId, index: hole.index, hole: nil)
                            described.append("hole filled \(groupId.rawValue) @\(hole.index.timestamp)")
                        }
                    default:
                        transaction.applyIncomingReadMaxId(MessageId(peerId: peerId, namespace: self.namespace, id: nextMessageId[peerId] ?? 1))
                        described.append("read \(peerId.id)")
                    }
                }
            }
            // A barrier: views have been replayed when an empty transaction completes.
            self.fixture.transaction { _ in }
            if !self.assertSame(pairs, step: "seed \(seed) step \(step): \(described.joined(separator: "; "))") {
                return false
            }
        }
        return true
    }

    // MARK: - The skip itself

    /// Chats 0 (oldest) to `chats - 1`. The folder below matches one chat in ten among the
    /// newer half only, so a fill below its oldest row scans the older half to the end.
    private func seedLargeList(chats: Int) {
        self.fixture.transaction { transaction in
            var peers: [Peer] = []
            for i in 0 ..< chats {
                let matches = i >= chats / 2 && i % 10 == 5
                peers.append(FixturePeer(id: self.peerId(i), title: "c\(i)" + (matches ? "" : "x")))
            }
            transaction.updatePeersInternal(peers, update: { _, updated in updated })
            for i in 0 ..< chats {
                let peerId = self.peerId(i)
                transaction.updatePeerChatListInclusion(peerId, inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
                let _ = transaction.addMessages([self.message(peerId: peerId, id: 1, timestamp: Int32(clamping: 1000 + i))], location: .Random)
            }
        }
    }

    /// A folder that matches few chats never fills its 50 rows.
    private func sparseFolder() -> ChatListFilterPredicate {
        return ChatListFilterPredicate(includePeerIds: [], excludePeerIds: [], pinnedPeerIds: [], messageCounterKind: nil, includeAdditionalPeerGroupIds: [], include: { peer, _, _, _, _ in
            return !((peer as? FixturePeer)?.title ?? "").hasSuffix("x")
        })
    }

    func testAnUnrelatedTransactionDoesNotQueryAnExhaustedFolder() {
        self.seedLargeList(chats: 200)
        let recorder = self.fixture.observe(self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: self.sparseFolder(), count: 50, summaryComponents: ChatListEntrySummaryComponents()) |> map { $0.0 })
        XCTAssertEqual(recorder.waitForValues(count: 1).last?.entries.count, 10)

        var queries = ChatListViewFillCounters.queries
        self.fixture.transaction { transaction in
            transaction.putItemCacheEntry(id: ItemCacheEntryId(collectionId: 1, key: ValueBoxKey(length: 8)), entry: CodableEntry(data: Data([1])))
        }
        XCTAssertEqual(ChatListViewFillCounters.queries, queries, "nothing the folder reads changed")

        // A message edit removes and re-inserts the chat at the same index.
        self.fixture.transaction { transaction in
            transaction.updateMessage(MessageId(peerId: self.peerId(30), namespace: self.namespace, id: 1), update: { current in
                return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: current.timestamp, flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags, localTags: current.localTags, forwardInfo: nil, authorId: nil, text: "edited", attributes: [], media: []))
            })
        }
        XCTAssertEqual(ChatListViewFillCounters.queries, queries, "an edit keeps the chat where it was")

        // A rename is an input of the filter: the folder decides again for the renamed chat
        // alone, and the chat, now matching and older than every row, goes in below them.
        queries = ChatListViewFillCounters.queries
        self.fixture.transaction { transaction in
            transaction.updatePeersInternal([FixturePeer(id: self.peerId(31), title: "c31")], update: { _, updated in updated })
        }
        XCTAssertEqual(ChatListViewFillCounters.queries, queries, "a rename re-checks the renamed chat")
        XCTAssertEqual(recorder.waitForValues(count: 2).last.flatMap { self.peers($0).first }, 31)
    }

    /// The matching chats of `seedLargeList`, oldest first.
    private func sparseFolderChats(chats: Int) -> [Int] {
        return (0 ..< chats).filter { $0 >= chats / 2 && $0 % 10 == 5 }
    }

    private func observeSparseFolder(count: Int = 50) -> PostboxFixture.Recorder<ChatListView> {
        let recorder = self.fixture.observe(self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: self.sparseFolder(), count: count, summaryComponents: ChatListEntrySummaryComponents()) |> map { $0.0 })
        recorder.waitForValues(count: 1)
        return recorder
    }

    private func peers(_ view: ChatListView?) -> [Int64] {
        return (view?.entries ?? []).compactMap { entry -> Int64? in
            if case let .MessageEntry(data) = entry {
                return data.index.messageIndex.id.peerId.id._internalGetInt64Value() - 5000
            }
            return nil
        }
    }

    // MARK: - A folder of few chats (P1)

    /// A folder that matches fewer chats than it shows answers a read, a new message and a change of what its filter
    /// reads with the chats concerned alone. Before, each of these reset the window's exhausted flags and the fill
    /// scanned every chat of the group below the folder's oldest row, once per read and per message.
    func testASparseFolderAnswersReadsMessagesAndFilterChangesWithoutAQuery() {
        self.seedLargeList(chats: 200)
        let recorder = self.observeSparseFolder()
        XCTAssertEqual(self.peers(recorder.values.last), self.sparseFolderChats(chats: 200).map(Int64.init))

        let queries = ChatListViewFillCounters.queries
        var nextId: Int32 = 2
        var timestamp: Int64 = 5000
        func step(_ f: @escaping (Transaction) -> Void) {
            self.fixture.transaction(f)
        }
        // A read mark and a new message in a chat of the folder, then in a chat outside it.
        for i in [175, 15] {
            step { transaction in
                transaction.resetIncomingReadStates([self.peerId(i): [self.namespace: .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 10, count: 2, markedUnread: false)]])
            }
            step { transaction in
                transaction.applyIncomingReadMaxId(MessageId(peerId: self.peerId(i), namespace: self.namespace, id: 1))
            }
            step { transaction in
                timestamp += 1
                let _ = transaction.addMessages([self.message(peerId: self.peerId(i), id: nextId, timestamp: Int32(clamping: timestamp))], location: .Random)
            }
            nextId += 1
        }
        // What the filter reads, changed for one chat at a time: its peer, its cached data, its notification settings.
        step { transaction in
            transaction.updatePeersInternal([FixturePeer(id: self.peerId(20), title: "c20 renamed x")], update: { _, updated in updated })
        }
        step { transaction in
            transaction.updatePeerCachedData(peerIds: [self.peerId(125)], update: { _, _ in FixtureCachedPeerData(peerIds: [self.peerId(1)]) })
        }
        step { transaction in
            transaction.updateCurrentPeerNotificationSettings([self.peerId(185): FixtureNotificationSettings(isMuted: true)])
        }
        XCTAssertEqual(ChatListViewFillCounters.queries, queries, "no query below the folder's oldest row")

        // The chat that moved is at the top (the end: a view's entries go from the oldest), as a fresh view has it.
        let fresh = self.freshView({ self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: self.sparseFolder(), count: 50, summaryComponents: ChatListEntrySummaryComponents()) })
        XCTAssertEqual(Rows(recorder.values.last), Rows(fresh))
        XCTAssertEqual(self.peers(recorder.values.last).last, 175)
    }

    /// A rename that makes a chat match puts it in the folder where it belongs, between the folder's rows or below the
    /// oldest one, and one that makes a chat stop matching takes it out. Before, a rename reached the folder's rows only
    /// through a refill below its oldest row.
    func testARenameMovesAChatInAndOutOfTheFolder() {
        self.seedLargeList(chats: 200)
        let recorder = self.observeSparseFolder()
        var expected = Set(self.sparseFolderChats(chats: 200).map(Int64.init))

        // Between the folder's rows, below its oldest one, and out of it.
        for (i, title) in [(171, "c171"), (3, "c3"), (185, "c185x")] {
            let values = recorder.values.count
            self.fixture.transaction { transaction in
                transaction.updatePeersInternal([FixturePeer(id: self.peerId(i), title: title)], update: { _, updated in updated })
            }
            if title.hasSuffix("x") {
                expected.remove(Int64(i))
            } else {
                expected.insert(Int64(i))
            }
            XCTAssertEqual(Set(self.peers(recorder.waitForValues(count: values + 1).last)), expected, "after renaming \(i)")
        }
        let fresh = self.freshView({ self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: self.sparseFolder(), count: 50, summaryComponents: ChatListEntrySummaryComponents()) })
        XCTAssertEqual(Rows(recorder.values.last), Rows(fresh))
    }

    /// A folder of contacts follows the contact list: a chat that becomes a contact's comes in, one that stops being one
    /// goes. Before, the folder's rows were left as they were until the folder was opened again.
    func testAContactsFolderFollowsTheContactList() {
        self.seedLargeList(chats: 40)
        let predicate = ChatListFilterPredicate(includePeerIds: [], excludePeerIds: [], pinnedPeerIds: [], messageCounterKind: nil, includeAdditionalPeerGroupIds: [], include: { _, _, _, isContact, _ in
            return isContact
        })
        self.fixture.transaction { transaction in
            transaction.replaceContactPeerIds(Set([self.peerId(10), self.peerId(30)]))
        }
        let make = { self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: predicate, count: 50, summaryComponents: ChatListEntrySummaryComponents()) }
        let recorder = self.fixture.observe(make() |> map { $0.0 })
        XCTAssertEqual(self.peers(recorder.waitForValues(count: 1).last), [10, 30])

        self.fixture.transaction { transaction in
            transaction.replaceContactPeerIds(Set([self.peerId(20), self.peerId(30)]))
        }
        self.fixture.transaction { _ in }
        XCTAssertEqual(self.peers(recorder.values.last), [20, 30])
        XCTAssertEqual(Rows(recorder.values.last), Rows(self.freshView(make)))
    }

    /// A hidden chat stays out of the list when its row changes (a read, a message). Before, the row's re-insert put
    /// it back.
    func testAHiddenChatStaysOutWhenItsRowChanges() {
        self.seedLargeList(chats: 10)
        for filtered in [false, true] {
            let make = { self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: filtered ? ChatListFilterPredicate(includePeerIds: [], excludePeerIds: [], pinnedPeerIds: [], messageCounterKind: nil, includeAdditionalPeerGroupIds: [], include: { _, _, _, _, _ in true }) : nil, count: 50, summaryComponents: ChatListEntrySummaryComponents()) }
            let recorder = self.fixture.observe(make() |> map { $0.0 })
            recorder.waitForValues(count: 1)
            var index = 0
            self.fixture.transaction { transaction in
                index = transaction.addChatHidden(peerId: self.peerId(4))
            }
            self.fixture.transaction { transaction in
                transaction.resetIncomingReadStates([self.peerId(4): [self.namespace: .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 10, count: filtered ? 3 : 2, markedUnread: false)]])
            }
            self.fixture.transaction { _ in }
            XCTAssertFalse(self.peers(recorder.values.last).contains(4), filtered ? "folder" : "main list")
            XCTAssertEqual(Rows(recorder.values.last), Rows(self.freshView(make)))
            self.fixture.transaction { transaction in
                transaction.removeChatHidden(peerId: self.peerId(4), index: index)
            }
        }
    }

    /// A hole whose index names a hidden chat stays in the list, whether the view was open when
    /// the hole came or opens after it. Before, a fill took the hole for the hidden chat and
    /// dropped it, while an open view kept it.
    func testAHoleAtAHiddenChatStaysInTheList() {
        self.seedLargeList(chats: 10)
        let make = { self.fixture.postbox.tailChatListView(groupId: .root, count: 50, summaryComponents: ChatListEntrySummaryComponents()) }
        let open = self.fixture.observe(make() |> map { $0.0 })
        open.waitForValues(count: 1)
        self.fixture.transaction { transaction in
            let _ = transaction.addChatHidden(peerId: self.peerId(4))
            transaction.addChatListHole(groupId: .root, hole: ChatListHole(index: MessageIndex(id: MessageId(peerId: self.peerId(4), namespace: self.namespace, id: 100), timestamp: 1004)))
        }
        self.fixture.transaction { _ in }
        func startsWithTheHole(_ view: ChatListView?) -> Bool {
            if case let .HoleEntry(hole)? = view?.entries.first {
                return hole.index.timestamp == 1004
            }
            return false
        }
        XCTAssertTrue(startsWithTheHole(open.values.last), "the open view")
        XCTAssertTrue(startsWithTheHole(self.freshView(make)), "a view opened now")
    }

    /// A folder that tests a counter shows an archived chat whose mention is counted, when nothing of the archive was in
    /// the folder before. Before, a counter change did not count as a change of the folder's inputs, so the archive's
    /// empty, exhausted window was not filled again.
    func testACountedMentionBringsAnArchivedChatIntoAnEmptyFolderSpace() {
        self.seedLargeList(chats: 10)
        let archived = self.peerId(3)
        self.fixture.transaction { transaction in
            transaction.updatePeerChatListInclusion(archived, inclusion: .ifHasMessagesOrOneOf(groupId: self.archive, pinningIndex: nil, minTimestamp: nil))
        }
        let predicate = ChatListFilterPredicate(includePeerIds: [], excludePeerIds: [], pinnedPeerIds: [], messageCounterKind: .mention, includeAdditionalPeerGroupIds: [self.archive], include: { _, _, isUnread, _, hasMention in
            return isUnread || hasMention == true
        })
        let make = { self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: predicate, count: 50, summaryComponents: ChatListEntrySummaryComponents()) }
        let recorder = self.fixture.observe(make() |> map { $0.0 })
        XCTAssertEqual(self.peers(recorder.waitForValues(count: 1).last), [])

        self.fixture.transaction { transaction in
            transaction.resetMessageCounter(MessageCounterKey(peerId: archived, threadId: nil, kind: .mention), holeUpperBound: 1, count: 1, confirmed: true, answerMessageIds: [])
        }
        self.fixture.transaction { _ in }
        XCTAssertEqual(self.peers(recorder.values.last), [3])
    }

    /// A half that held every chat of its side, filled up since and then left one out (it
    /// dropped its farthest row for a nearer chat, or refused a chat beyond its farthest row)
    /// loads that chat again when a row leaves. The chats come and go by renames, which the
    /// folder answers without a query; the folder starts with chat 15 alone.
    func testAHalfThatFilledUpLoadsWhatItLeftOutWhenARowLeaves() {
        // The rows at or below the anchor (the newest chats), and the rows above an anchor
        // below every chat (the oldest ones).
        let lower: () -> Signal<(ChatListView, ViewUpdateType), NoError> = { self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: self.sparseFolder(), count: 3, summaryComponents: ChatListEntrySummaryComponents()) }
        let higher: () -> Signal<(ChatListView, ViewUpdateType), NoError> = { self.fixture.postbox.aroundChatListView(groupId: .root, filterPredicate: self.sparseFolder(), index: ChatListIndex.absoluteLowerBound, count: 3, summaryComponents: ChatListEntrySummaryComponents()) }
        // A positive chat comes in, a negative one leaves; the chats held at the end.
        let scenarios: [(name: String, make: () -> Signal<(ChatListView, ViewUpdateType), NoError>, renames: [Int], held: [Int64])] = [
            ("lower half drops its farthest row", lower, [12, 18, 17, -17], [12, 15, 18]),
            ("lower half refuses a chat", lower, [12, 18, 11, -15], [11, 12, 18]),
            ("higher half drops its farthest row", higher, [18, 12, 13, -13], [12, 15, 18]),
            ("higher half refuses a chat", higher, [12, 18, 19, -15], [12, 18, 19]),
        ]
        // The chats a half holds: the rows shown and the one past them (a full half's farthest
        // row is the view's earlier or later index, not a row).
        func held(_ view: ChatListView?) -> [Int64] {
            let earlier = view?.earlierIndex.map { [$0.messageIndex.id.peerId.id._internalGetInt64Value() - 5000] } ?? []
            let later = view?.laterIndex.map { [$0.messageIndex.id.peerId.id._internalGetInt64Value() - 5000] } ?? []
            return earlier + self.peers(view) + later
        }
        for scenario in scenarios {
            self.fixture.close()
            self.fixture = PostboxFixture(name: "ChatListViewFillSkipTests", seedConfiguration: ChatListViewFillSkipTests.seedConfiguration())
            self.seedLargeList(chats: 20)
            let recorder = self.fixture.observe(scenario.make() |> map { $0.0 })
            XCTAssertEqual(held(recorder.waitForValues(count: 1).last), [15], scenario.name)
            for rename in scenario.renames {
                self.fixture.transaction { transaction in
                    let i = abs(rename)
                    transaction.updatePeersInternal([FixturePeer(id: self.peerId(i), title: "c\(i)" + (rename > 0 ? "" : "x"))], update: { _, updated in updated })
                }
            }
            self.fixture.transaction { _ in }
            XCTAssertEqual(held(recorder.values.last), scenario.held, scenario.name)
            XCTAssertEqual(Rows(recorder.values.last), Rows(self.freshView(scenario.make)), scenario.name)
        }
    }

    /// Chats 0 (oldest) to `chats - 1`, all matching `sparseFolder`.
    private func seedMatchingList(chats: Int) {
        self.fixture.transaction { transaction in
            transaction.updatePeersInternal((0 ..< chats).map { FixturePeer(id: self.peerId($0), title: "c\($0)") }, update: { _, updated in updated })
            for i in 0 ..< chats {
                transaction.updatePeerChatListInclusion(self.peerId(i), inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
                let _ = transaction.addMessages([self.message(peerId: self.peerId(i), id: 1, timestamp: Int32(clamping: 1000 + i))], location: .Random)
            }
        }
    }

    /// The pinned chats a folder shows (the main list's, as ordinary rows, and the folder's
    /// own) are loaded all at once, and a half that could not take them all loads the ones it
    /// left out when one of its rows leaves.
    func testAFolderLoadsThePinnedChatsItLeftOutWhenOneLeaves() {
        let folder = { (pinned: [PeerId]) -> () -> Signal<(ChatListView, ViewUpdateType), NoError> in
            return { self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: ChatListFilterPredicate(includePeerIds: [], excludePeerIds: [], pinnedPeerIds: pinned, messageCounterKind: nil, includeAdditionalPeerGroupIds: [], include: { peer, _, _, _, _ in
                return !((peer as? FixturePeer)?.title ?? "").hasSuffix("x")
            }), count: 3, summaryComponents: ChatListEntrySummaryComponents()) }
        }
        // Four chats pinned in the main list, newer than the rest: the folder holds three.
        self.seedMatchingList(chats: 12)
        self.fixture.transaction { transaction in
            transaction.setPinnedItemIds(groupId: .root, itemIds: (8 ..< 12).map { .peer(self.peerId($0)) })
        }
        let mainListPinned = folder([])
        let first = self.fixture.observe(mainListPinned() |> map { $0.0 })
        first.waitForValues(count: 1)
        self.fixture.transaction { transaction in
            transaction.updatePeersInternal([FixturePeer(id: self.peerId(11), title: "c11x")], update: { _, updated in updated })
        }
        self.fixture.transaction { _ in }
        XCTAssertEqual(Rows(first.values.last), Rows(self.freshView(mainListPinned)), "the main list's pinned chats")
        XCTAssertEqual(first.values.last?.earlierIndex?.messageIndex.id.peerId, self.peerId(8))

        // Four chats the folder pins itself.
        self.fixture.close()
        self.fixture = PostboxFixture(name: "ChatListViewFillSkipTests", seedConfiguration: ChatListViewFillSkipTests.seedConfiguration())
        self.seedMatchingList(chats: 12)
        let folderPinned = folder((8 ..< 12).map { self.peerId($0) })
        let second = self.fixture.observe(folderPinned() |> map { $0.0 })
        let before = Rows(second.waitForValues(count: 1).last)
        self.fixture.transaction { transaction in
            transaction.updatePeerChatListInclusion(self.peerId(8), inclusion: .notIncluded)
        }
        self.fixture.transaction { _ in }
        XCTAssertEqual(Rows(second.values.last), Rows(self.freshView(folderPinned)), "the folder's own pinned chats")
        XCTAssertEqual(Rows(second.values.last).indices.count + (second.values.last?.earlierIndex == nil ? 0 : 1), before.indices.count + (before.earlierIndex == nil ? 0 : 1), "still three")
    }

    /// A secret chat's filter result reads its user's notification settings: muting the user
    /// takes the secret chat out of a folder of unmuted chats, unmuting brings it back.
    func testMutingASecretChatsUserMovesTheSecretChat() {
        self.seedMatchingList(chats: 5)
        let user = self.peerId(2)
        let secretChat = self.peerId(50)
        self.fixture.transaction { transaction in
            transaction.updatePeersInternal([FixtureSecretChat(id: secretChat, userId: user)], update: { _, updated in updated })
            transaction.updatePeerChatListInclusion(secretChat, inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
            let _ = transaction.addMessages([self.message(peerId: secretChat, id: 1, timestamp: 900)], location: .Random)
        }
        let make = { self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: ChatListFilterPredicate(includePeerIds: [], excludePeerIds: [], pinnedPeerIds: [], messageCounterKind: nil, includeAdditionalPeerGroupIds: [], include: { _, isMuted, _, _, _ in
            return !isMuted
        }), count: 50, summaryComponents: ChatListEntrySummaryComponents()) }
        let recorder = self.fixture.observe(make() |> map { $0.0 })
        XCTAssertEqual(self.peers(recorder.waitForValues(count: 1).last), [50, 0, 1, 2, 3, 4])

        for muted in [true, false] {
            self.fixture.transaction { transaction in
                transaction.updateCurrentPeerNotificationSettings([user: FixtureNotificationSettings(isMuted: muted)])
            }
            self.fixture.transaction { _ in }
            XCTAssertEqual(self.peers(recorder.values.last), muted ? [0, 1, 3, 4] : [50, 0, 1, 2, 3, 4], muted ? "muted" : "unmuted")
            XCTAssertEqual(Rows(recorder.values.last), Rows(self.freshView(make)))
        }
    }

    // MARK: - A folder's pinned chats moved between groups

    /// A folder of every chat in the main list that pins `pinned`.
    private func pinnedFolder(_ pinned: [PeerId], count: Int) -> () -> Signal<(ChatListView, ViewUpdateType), NoError> {
        return {
            self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: ChatListFilterPredicate(includePeerIds: [], excludePeerIds: [], pinnedPeerIds: pinned, messageCounterKind: nil, includeAdditionalPeerGroupIds: [], include: { _, _, _, _, _ in true }), count: count, summaryComponents: ChatListEntrySummaryComponents())
        }
    }

    /// The text of the message the view's row of chat `peer` shows.
    private func rowText(_ view: ChatListView?, _ peer: Int) -> String? {
        for entry in view?.entries ?? [] {
            if case let .MessageEntry(data) = entry, data.index.messageIndex.id.peerId == self.peerId(peer) {
                return data.messages.first?.text
            }
        }
        return nil
    }

    /// Moves chat `peer` to each group from 1 to `groups` and back to the main list, a transaction each, and requires
    /// the live view to show the rows a fresh one shows, and `expected`, after every move. Stops at the first
    /// difference: the live view does not recover by itself.
    private func assertMovesBetweenGroupsKeep(_ recorder: PostboxFixture.Recorder<ChatListView>, _ make: () -> Signal<(ChatListView, ViewUpdateType), NoError>, peer: Int, groups: Int32, expected: [Int64], _ label: String, file: StaticString = #file, line: UInt = #line) {
        for raw: Int32 in 1 ... groups {
            for target in [PeerGroupId(rawValue: raw), PeerGroupId.root] {
                self.fixture.transaction { transaction in
                    transaction.updatePeerChatListInclusion(self.peerId(peer), inclusion: .ifHasMessagesOrOneOf(groupId: target, pinningIndex: nil, minTimestamp: nil))
                }
                self.fixture.transaction { _ in }
                let live = recorder.values.last
                let fresh = self.freshView(make, file: file, line: line)
                if Rows(live) != Rows(fresh) || self.peers(live) != expected {
                    XCTFail("\(label): chat \(peer) moved to group \(target.rawValue)\nfresh: \(self.describe(fresh))\nlive: \(self.describe(live))", file: file, line: line)
                    return
                }
            }
        }
    }

    /// A chat archived (or moved to any other group) and brought back stays a pinned chat of the folder that pins it.
    /// The table answers a move with a removal from the old group and an insert into the new one, both at the chat's
    /// index, which the folder's pinned space maps to the same row. The space used to replay them in the order of the
    /// transaction's groups, a dictionary: an insert that came first landed on the row it held (the existing-index
    /// assertion in a debug build) and the removal then took that row out, so a release build lost the folder's only
    /// pinned chat on about every other move, until the chat's next message.
    func testAFoldersOnlyPinnedChatStaysWhenItMovesBetweenGroups() {
        self.seedMatchingList(chats: 6)
        let make = self.pinnedFolder([self.peerId(3)], count: 10)
        let recorder = self.fixture.observe(make() |> map { $0.0 })
        XCTAssertEqual(self.peers(recorder.waitForValues(count: 1).last), [0, 1, 2, 4, 5, 3])

        self.assertMovesBetweenGroupsKeep(recorder, make, peer: 3, groups: 12, expected: [0, 1, 2, 4, 5, 3], "the only pinned chat")

        // Archived, the pinned chat's row still follows an edit and a new message.
        self.fixture.transaction { transaction in
            transaction.updatePeerChatListInclusion(self.peerId(3), inclusion: .ifHasMessagesOrOneOf(groupId: self.archive, pinningIndex: nil, minTimestamp: nil))
        }
        self.fixture.transaction { transaction in
            transaction.updateMessage(MessageId(peerId: self.peerId(3), namespace: self.namespace, id: 1), update: { current in
                return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: current.timestamp, flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags, localTags: current.localTags, forwardInfo: nil, authorId: nil, text: "edited", attributes: [], media: []))
            })
        }
        self.fixture.transaction { _ in }
        XCTAssertEqual(self.rowText(recorder.values.last, 3), "edited")
        XCTAssertEqual(Rows(recorder.values.last), Rows(self.freshView(make)))
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([self.message(peerId: self.peerId(3), id: 2, timestamp: 2000, text: "new")], location: .Random)
        }
        self.fixture.transaction { _ in }
        XCTAssertEqual(self.rowText(recorder.values.last, 3), "new")
        XCTAssertEqual(Rows(recorder.values.last), Rows(self.freshView(make)))
        XCTAssertEqual(self.peers(recorder.values.last), [0, 1, 2, 4, 5, 3])
    }

    /// Every pinned chat of a folder stays when it moves between groups: the lowest of them, one above it (which the
    /// old code lost too: its refill loaded only below the lowest row), and, in a window too small for them all, one
    /// it shows and one it leaves out.
    func testAFoldersPinnedChatsStayWhenEitherMovesBetweenGroups() {
        self.seedMatchingList(chats: 6)
        // Pinned chats come first (the end of a view's entries, which go from the oldest), in the folder's order. A
        // window of three shows two rows and gives the third, chat 1, as its earlier index.
        let cases: [(pinned: [Int], count: Int, expected: [Int64])] = [
            ([3, 5], 10, [0, 1, 2, 4, 5, 3]),
            ([3, 5, 1, 0], 3, [5, 3]),
        ]
        for (pinned, count, expected) in cases {
            let make = self.pinnedFolder(pinned.map { self.peerId($0) }, count: count)
            let recorder = self.fixture.observe(make() |> map { $0.0 })
            XCTAssertEqual(self.peers(recorder.waitForValues(count: 1).last), expected)
            for peer in pinned {
                self.assertMovesBetweenGroupsKeep(recorder, make, peer: peer, groups: 8, expected: expected, "pinned \(pinned), \(count) rows")
            }
        }
    }

    // MARK: - A view only when the window changed (P2)

    /// A change to a chat below a full window (a read, a draft, an edit) leaves the window as it was and sends no view.
    /// Before, every re-insert of a matching chat counted as an update, and the same view went out again.
    func testAChangeBelowAFullWindowSendsNoView() {
        self.seedLargeList(chats: 60)
        let main = self.fixture.observe(self.fixture.postbox.tailChatListView(groupId: .root, count: 20, summaryComponents: ChatListEntrySummaryComponents()) |> map { $0.0 })
        main.waitForValues(count: 1)
        let folder = self.fixture.observe(self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: ChatListFilterPredicate(includePeerIds: [], excludePeerIds: [], pinnedPeerIds: [], messageCounterKind: nil, includeAdditionalPeerGroupIds: [], include: { _, _, _, _, _ in true }), count: 20, summaryComponents: ChatListEntrySummaryComponents()) |> map { $0.0 })
        folder.waitForValues(count: 1)
        let mainValues = main.values.count
        let folderValues = folder.values.count

        self.fixture.transaction { transaction in
            transaction.resetIncomingReadStates([self.peerId(2): [self.namespace: .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 10, count: 2, markedUnread: false)]])
        }
        self.fixture.transaction { transaction in
            transaction.setPeerChatInterfaceState(self.peerId(3), state: StoredPeerChatInterfaceState(overrideChatTimestamp: nil, historyScrollMessageIndex: nil, associatedMessageIds: [], data: Data([1])))
        }
        self.fixture.transaction { transaction in
            transaction.updateMessage(MessageId(peerId: self.peerId(4), namespace: self.namespace, id: 1), update: { current in
                return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: current.timestamp, flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags, localTags: current.localTags, forwardInfo: nil, authorId: nil, text: "edited", attributes: [], media: []))
            })
        }
        self.fixture.transaction { _ in }
        XCTAssertEqual(main.values.count, mainValues, "main list")
        XCTAssertEqual(folder.values.count, folderValues, "folder")

        // The same read in a chat the window shows is a new view.
        self.fixture.transaction { transaction in
            transaction.resetIncomingReadStates([self.peerId(55): [self.namespace: .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 10, count: 2, markedUnread: false)]])
        }
        XCTAssertEqual(main.waitForValues(count: mainValues + 1).count, mainValues + 1)
        XCTAssertEqual(folder.waitForValues(count: folderValues + 1).count, folderValues + 1)
    }

    /// A chat that comes into a window that is not full, below its oldest row, is shown: the view that has it goes out
    /// although no row the window held changed. Before, only a fill reached such a chat, and what a fill loaded never
    /// counted as an update, so the view went out only with the next change.
    func testAChatThatComesInBelowTheOldestRowIsShown() {
        self.seedLargeList(chats: 200)
        let recorder = self.observeSparseFolder()
        let values = recorder.values.count
        // An old chat, below every row of the folder, now matches.
        self.fixture.transaction { transaction in
            transaction.updatePeersInternal([FixturePeer(id: self.peerId(1), title: "c1")], update: { _, updated in updated })
        }
        XCTAssertEqual(self.peers(recorder.waitForValues(count: values + 1).last).first, 1)
    }

    /// What a fill loads is a change of the window: the view that has it goes out although nothing else changed (the
    /// fill-result emission in `replay`, `if self.fillSpace(...) { hasUpdates = true }`). The case above reaches the chat
    /// through `insert`, which puts it in directly below an exhausted half; here the space refills every time
    /// (`ChatListViewTestHooks.alwaysRefillSpaces`, read when the view is made), so `insert` leaves the chat to the fill
    /// and only the fill brings it in (CL-70: dropping that emission passed every targeted test).
    func testWhatAFillLoadsIsSentAsAView() {
        self.seedLargeList(chats: 200)
        ChatListViewTestHooks.alwaysRefillSpaces = true
        let recorder = self.observeSparseFolder()
        ChatListViewTestHooks.alwaysRefillSpaces = false
        let values = recorder.values.count
        XCTAssertFalse(self.peers(recorder.values.last).contains(1))
        // An old chat, below every row of the folder, now matches.
        self.fixture.transaction { transaction in
            transaction.updatePeersInternal([FixturePeer(id: self.peerId(1), title: "c1")], update: { _, updated in updated })
        }
        XCTAssertEqual(self.peers(recorder.waitForValues(count: values + 1).last).first, 1)
    }

    // MARK: - No rebuild without a fill (P3)

    /// A transaction that leaves a view's windows as they were (nothing to load, nothing inserted) does not rebuild
    /// them. Before, every transaction rebuilt every space's arrays and peer index.
    func testATransactionWithNothingToLoadRebuildsNoWindow() {
        self.seedLargeList(chats: 200)
        let _ = self.observeSparseFolder()
        let main = self.fixture.observe(self.fixture.postbox.tailChatListView(groupId: .root, count: 20, summaryComponents: ChatListEntrySummaryComponents()) |> map { $0.0 })
        main.waitForValues(count: 1)

        let rebuilds = ChatListViewFillCounters.rebuilds
        self.fixture.transaction { transaction in
            transaction.putItemCacheEntry(id: ItemCacheEntryId(collectionId: 1, key: ValueBoxKey(length: 8)), entry: CodableEntry(data: Data([1])))
        }
        self.fixture.transaction { transaction in
            transaction.updatePeersInternal([FixturePeer(id: self.peerId(195), title: "c195 renamed")], update: { _, updated in updated })
        }
        XCTAssertEqual(ChatListViewFillCounters.rebuilds, rebuilds)
    }

    /// Benchmark (synthetic): 2000 chats, a folder with 100 of the newer ones, 200
    /// transactions that touch nothing the folder reads. Logs the time per transaction in
    /// both modes.
    func testBenchmarkUnrelatedTransactionsWithAnOpenFolder() {
        var results: [String] = []
        for legacy in [true, false] {
            // A fresh database per mode, so only one folder view is open at a time.
            if !legacy {
                self.fixture.close()
                self.fixture = PostboxFixture(name: "ChatListViewFillSkipTests", seedConfiguration: ChatListViewFillSkipTests.seedConfiguration())
            }
            self.seedLargeList(chats: 2000)
            ChatListViewTestHooks.alwaysRefillSpaces = legacy
            let recorder = self.fixture.observe(self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: self.sparseFolder(), count: 150, summaryComponents: ChatListEntrySummaryComponents()) |> map { $0.0 })
            recorder.waitForValues(count: 1)
            ChatListViewTestHooks.alwaysRefillSpaces = false
            let queries = ChatListViewFillCounters.queries
            let start = CFAbsoluteTimeGetCurrent()
            for i in 0 ..< 200 {
                self.fixture.transaction { transaction in
                    transaction.putItemCacheEntry(id: ItemCacheEntryId(collectionId: 1, key: ValueBoxKey(length: 8)), entry: CodableEntry(data: Data([UInt8(truncatingIfNeeded: i)])))
                }
            }
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            results.append("\(legacy ? "refill every time" : "exhausted flags"): \(String(format: "%.3f", elapsed * 1000.0 / 200.0)) ms per transaction, \(ChatListViewFillCounters.queries - queries) fill queries")
        }
        NSLog("BENCHMARK chat list fill: %@", results.joined(separator: "; "))
    }

    /// Benchmark (synthetic): 2000 chats, a folder of 150 rows that matches 100 of the newer
    /// ones, 300 transactions that each read a chat, make one unread or bring a message, in and
    /// out of the folder. Logs the time per transaction, the fill queries and the views sent, with
    /// the window refilled every time and as it is now.
    func testBenchmarkReadsAndMessagesWithAnOpenSparseFolder() {
        var results: [String] = []
        for legacy in [true, false] {
            if !legacy {
                self.fixture.close()
                self.fixture = PostboxFixture(name: "ChatListViewFillSkipTests", seedConfiguration: ChatListViewFillSkipTests.seedConfiguration())
            }
            self.seedLargeList(chats: 2000)
            ChatListViewTestHooks.alwaysRefillSpaces = legacy
            let recorder = self.fixture.observe(self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: self.sparseFolder(), count: 150, summaryComponents: ChatListEntrySummaryComponents()) |> map { $0.0 })
            recorder.waitForValues(count: 1)
            ChatListViewTestHooks.alwaysRefillSpaces = false
            let matching = self.sparseFolderChats(chats: 2000)
            let queries = ChatListViewFillCounters.queries
            let values = recorder.values.count
            var timestamp: Int64 = 10_000
            let start = CFAbsoluteTimeGetCurrent()
            for i in 0 ..< 300 {
                let peerId = self.peerId(i % 2 == 0 ? matching[i % matching.count] : (i * 7) % 2000)
                self.fixture.transaction { transaction in
                    switch i % 3 {
                    case 0:
                        transaction.resetIncomingReadStates([peerId: [self.namespace: .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 10, count: Int32(truncatingIfNeeded: 1 + i % 5), markedUnread: false)]])
                    case 1:
                        transaction.applyIncomingReadMaxId(MessageId(peerId: peerId, namespace: self.namespace, id: 1))
                    default:
                        timestamp += 1
                        let _ = transaction.addMessages([self.message(peerId: peerId, id: Int32(truncatingIfNeeded: 2 + i), timestamp: Int32(clamping: timestamp))], location: .Random)
                    }
                }
            }
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            results.append("\(legacy ? "refill every time" : "now"): \(String(format: "%.3f", elapsed * 1000.0 / 300.0)) ms per transaction, \(ChatListViewFillCounters.queries - queries) fill queries, \(recorder.values.count - values) views")
        }
        NSLog("BENCHMARK sparse folder reads and messages: %@", results.joined(separator: "; "))
    }

    /// Benchmark (synthetic): what deciding again for each changed chat costs. 2000 chats, a
    /// folder whose window is full and the sparse folder open, 50 transactions that each
    /// change 200 peers (as a page of server updates does). Logs the time per transaction.
    func testBenchmarkPeerBatchesWithOpenFolders() {
        self.seedLargeList(chats: 2000)
        let everything = ChatListFilterPredicate(includePeerIds: [], excludePeerIds: [], pinnedPeerIds: [], messageCounterKind: nil, includeAdditionalPeerGroupIds: [], include: { _, _, _, _, _ in true })
        let full = self.fixture.observe(self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: everything, count: 50, summaryComponents: ChatListEntrySummaryComponents()) |> map { $0.0 })
        full.waitForValues(count: 1)
        let sparse = self.fixture.observe(self.fixture.postbox.tailChatListView(groupId: .root, filterPredicate: self.sparseFolder(), count: 150, summaryComponents: ChatListEntrySummaryComponents()) |> map { $0.0 })
        sparse.waitForValues(count: 1)
        let queries = ChatListViewFillCounters.queries
        let start = CFAbsoluteTimeGetCurrent()
        for round in 0 ..< 50 {
            self.fixture.transaction { transaction in
                var peers: [Peer] = []
                for j in 0 ..< 200 {
                    let i = (round * 200 + j * 7) % 2000
                    let matches = i >= 1000 && i % 10 == 5
                    peers.append(FixturePeer(id: self.peerId(i), title: "c\(i) \(round)" + (matches ? "" : "x")))
                }
                transaction.updatePeersInternal(peers, update: { _, updated in updated })
            }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        NSLog("BENCHMARK peer batches with open folders: %@ ms per transaction, %d fill queries", String(format: "%.3f", elapsed * 1000.0 / 50.0), ChatListViewFillCounters.queries - queries)
    }
}
