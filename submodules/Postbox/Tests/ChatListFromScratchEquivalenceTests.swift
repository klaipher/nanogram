import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// Random transactions against what the tables hold, read from scratch after each one (every table cache dropped, then
/// new views): read states and marks, peers (renames, a channel whose associated peer is a user, which a list leaves
/// out), notification settings, contacts, cached data, preferences, drafts, hidden chats, pins, moves between the main
/// list and the archive, chat list holes (some naming a test chat, which may be hidden), folders with fewer matches than
/// their window, and windows larger than the list.
///
/// - The chat list rows are written only when they change (`ChatListRowWriteTestHooks`): two databases, one writing every
///   row as before, must give the same lists and index rows after every transaction.
/// - `PostboxViewKey.chatListTailCounts`, kept live, must count what a tail view made from scratch shows, and name the
///   hole for the hole managers that the tail view names.
///
/// About one transaction in three runs in another process over the same database (`PostboxFixture.openAnotherProcess`, an
/// extension's writes), which the app notices at the start of its next transaction.
final class ChatListFromScratchEquivalenceTests: XCTestCase {
    private var fixtures: [PostboxFixture] = []
    private let namespace = PostboxFixture.messageNamespace
    private let archive = PeerGroupId(rawValue: 1)
    private let peerCount = 30

    override func setUp() {
        super.setUp()
        let _ = FixtureNotificationSettings.register
    }

    override func tearDown() {
        ChatListRowWriteTestHooks.writeUnchangedRows = false
        for fixture in self.fixtures {
            fixture.close()
        }
        self.fixtures = []
        super.tearDown()
    }

    private func makeFixture() -> PostboxFixture {
        let fixture = PostboxFixture(name: "ChatListFromScratchEquivalenceTests")
        self.fixtures.append(fixture)
        return fixture
    }

    private func closeFixtures() {
        for fixture in self.fixtures {
            fixture.close()
        }
        self.fixtures = []
    }

    // MARK: - Peers

    /// Every seventh chat is a channel (namespace 2); while its associated peer is a user (every other rename), a chat
    /// list view leaves it out.
    private func peerId(_ i: Int) -> PeerId {
        if i % 7 == 6 {
            return PeerId(namespace: PeerId.Namespace._internalFromInt32Value(2), id: PeerId.Id._internalFromInt64Value(Int64(7000 + i)))
        }
        return MessageHistoryTableFixture.peerId(Int64(7000 + i))
    }

    private func peer(_ i: Int, version: Int) -> FixturePeer {
        let id = self.peerId(i)
        let title = "c\(i)-\(version)" + (version % 4 == 3 ? "x" : "")
        if id.namespace._internalGetInt32Value() == 2 {
            return FixturePeer(id: id, title: title, associatedPeerId: version % 2 == 0 ? MessageHistoryTableFixture.peerId(Int64(7900 + i)) : nil)
        }
        return FixturePeer(id: id, title: title)
    }

    /// A folder with fewer matches than its window: chats whose title has no "x" that are unread, contacts, or one
    /// title in three; a muted chat only while unread.
    private func sparseFolder(pinned: [PeerId] = [], archive: Bool) -> ChatListFilterPredicate {
        return ChatListFilterPredicate(includePeerIds: [], excludePeerIds: [], pinnedPeerIds: pinned, messageCounterKind: nil, includeAdditionalPeerGroupIds: archive ? [self.archive] : [], include: { peer, isRemovedFromTotalUnreadCount, isUnread, isContact, _ in
            let title = (peer as? FixturePeer)?.title ?? ""
            if title.hasSuffix("x") {
                return false
            }
            if isRemovedFromTotalUnreadCount && !isUnread {
                return false
            }
            return isUnread || isContact || title.count % 3 == 0
        })
    }

    /// Unread chats only, as the chat list's "Show Unread" mode.
    private func unreadFolder() -> ChatListFilterPredicate {
        return ChatListFilterPredicate(includePeerIds: [], excludePeerIds: [], pinnedPeerIds: [], messageCounterKind: nil, includeAdditionalPeerGroupIds: [], include: { _, _, isUnread, _, _ in
            return isUnread
        })
    }

    // MARK: - Operations

    private enum Operation {
        case message(peer: Int, after: Int32)
        case delete(peer: Int)
        /// An edit of the chat's newest message; `movedBack` moves it to an older timestamp.
        case edit(peer: Int, movedBack: Int32?)
        case rename(peer: Int)
        case readState(peer: Int, unread: Bool)
        case read(peer: Int)
        case markUnread(peer: Int, value: Bool)
        case mute(peer: Int, value: Bool)
        case contacts([Int])
        case cachedData(peer: Int, other: Int)
        case toggleHidden(peer: Int)
        /// A draft: a newer timestamp moves the chat, an older one or none keeps it.
        case draft(peer: Int, overrideOffset: Int32?, byte: UInt8)
        case pin([Int])
        case move(peer: Int, toArchive: Bool, notIncluded: Bool)
        /// A chat list hole below the newest message; `remove` takes the last one added away instead. With `peer`, the
        /// hole's index names that chat, as a real hole names the chat at its edge, which may be hidden (CL-78).
        case hole(archive: Bool, before: Int32, remove: Bool, peer: Int?)
        case preferences(key: Int, byte: UInt8)
        case itemCache(byte: UInt8)
    }

    private static func randomOperation(_ random: inout FixtureRandom, peerCount: Int) -> Operation {
        let i = random.int(peerCount)
        switch random.int(20) {
        case 0, 1, 2:
            return .message(peer: i, after: Int32(truncatingIfNeeded: 1 + random.int(30)))
        case 3:
            return .delete(peer: i)
        case 4:
            return .edit(peer: i, movedBack: random.int(3) == 0 ? Int32(truncatingIfNeeded: random.int(400)) : nil)
        case 5:
            return .rename(peer: i)
        case 6:
            return .readState(peer: i, unread: random.bool())
        case 7, 8:
            return .read(peer: i)
        case 9:
            return .markUnread(peer: i, value: random.bool())
        case 10:
            return .mute(peer: i, value: random.bool())
        case 11:
            return .contacts((0 ..< random.int(6)).map { _ in random.int(peerCount) })
        case 12:
            return .cachedData(peer: i, other: random.int(peerCount))
        case 13:
            return .toggleHidden(peer: i)
        case 14:
            return .draft(peer: i, overrideOffset: random.bool() ? Int32(truncatingIfNeeded: random.int(50) - 25) : nil, byte: UInt8(truncatingIfNeeded: random.next()))
        case 15:
            return .pin((0 ..< random.int(4)).map { _ in random.int(peerCount) })
        case 16:
            return .move(peer: i, toArchive: random.bool(), notIncluded: random.int(5) == 0)
        case 17:
            // The same draws as before, so the other operations of a seed stay what they were.
            let archive = random.int(3) == 0
            let before = Int32(truncatingIfNeeded: random.int(300))
            let remove = random.int(3) == 0
            return .hole(archive: archive, before: before, remove: remove, peer: before % 2 == 0 ? i : nil)
        case 18:
            return .preferences(key: random.int(3), byte: UInt8(truncatingIfNeeded: random.next()))
        default:
            return .itemCache(byte: UInt8(truncatingIfNeeded: random.next()))
        }
    }

    private static func randomOperations(_ random: inout FixtureRandom, peerCount: Int) -> [Operation] {
        var operations: [Operation] = []
        for _ in 0 ..< 1 + random.int(2) {
            operations.append(ChatListFromScratchEquivalenceTests.randomOperation(&random, peerCount: peerCount))
        }
        return operations
    }

    /// Whether a transaction runs in another process: about one in three, drawn from a generator of its own so the
    /// operations of a seed stay what they were. Hidden chats are the app's own (held in memory, not in the database), so
    /// a transaction that hides or shows one runs in the app.
    private static func runsInAnotherProcess(_ operations: [Operation], _ random: inout FixtureRandom) -> Bool {
        let draw = random.int(3) == 0
        for operation in operations {
            if case .toggleHidden = operation {
                return false
            }
        }
        return draw
    }

    /// What one database has stored, to address its messages, holes and hidden chats.
    private struct Model {
        var nextMessageId: [PeerId: Int32] = [:]
        var messageIds: [PeerId: [Int32]] = [:]
        var timestamp: Int32 = 20_000
        var titleVersion: [Int: Int] = [:]
        var holes: [PeerGroupId: [MessageIndex]] = [:]
        var hidden: [PeerId: Int] = [:]
    }

    private func message(peerId: PeerId, id: Int32, timestamp: Int32) -> StoreMessage {
        return MessageHistoryTableFixture.storeMessage(id: MessageId(peerId: peerId, namespace: self.namespace, id: id), timestamp: timestamp, text: "", flags: [.Incoming])
    }

    private func seed(_ fixture: PostboxFixture, model: inout Model) {
        var local = model
        fixture.transaction { transaction in
            var peers: [Peer] = []
            for i in 0 ..< self.peerCount {
                local.titleVersion[i] = i % 5
                peers.append(self.peer(i, version: i % 5))
            }
            transaction.updatePeersInternal(peers, update: { _, updated in updated })
            for i in 0 ..< self.peerCount {
                let peerId = self.peerId(i)
                transaction.updatePeerChatListInclusion(peerId, inclusion: .ifHasMessagesOrOneOf(groupId: i % 5 == 4 ? self.archive : .root, pinningIndex: nil, minTimestamp: nil))
                var stored: [StoreMessage] = []
                for k in 0 ..< 1 + i % 3 {
                    let id = (local.nextMessageId[peerId] ?? 0) + 1
                    local.nextMessageId[peerId] = id
                    local.messageIds[peerId, default: []].append(id)
                    local.timestamp += Int32(truncatingIfNeeded: 3 + (i * 7 + k * 5) % 17)
                    stored.append(self.message(peerId: peerId, id: id, timestamp: local.timestamp))
                }
                let _ = transaction.addMessages(stored, location: .Random)
                if i % 4 == 0 {
                    transaction.resetIncomingReadStates([peerId: [self.namespace: .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 10, count: 2, markedUnread: false)]])
                }
            }
            transaction.setPinnedItemIds(groupId: .root, itemIds: [.peer(self.peerId(1)), .peer(self.peerId(8))])
            transaction.replaceContactPeerIds(Set([self.peerId(2), self.peerId(3), self.peerId(11)]))
        }
        model = local
    }

    /// Applies `operations` in one transaction of `process` (the app's Postbox when nil).
    private func apply(_ operations: [Operation], to fixture: PostboxFixture, model: inout Model, step: Int, in process: Postbox? = nil) {
        var local = model
        fixture.transaction(in: process ?? fixture.postbox) { transaction in
            for operation in operations {
                switch operation {
                case let .message(i, after):
                    let peerId = self.peerId(i)
                    let id = (local.nextMessageId[peerId] ?? 0) + 1
                    local.nextMessageId[peerId] = id
                    local.messageIds[peerId, default: []].append(id)
                    local.timestamp += after
                    let _ = transaction.addMessages([self.message(peerId: peerId, id: id, timestamp: local.timestamp)], location: .Random)
                case let .delete(i):
                    let peerId = self.peerId(i)
                    if let id = local.messageIds[peerId]?.popLast() {
                        transaction.deleteMessages([MessageId(peerId: peerId, namespace: self.namespace, id: id)], forEachMedia: nil)
                    }
                case let .edit(i, movedBack):
                    let peerId = self.peerId(i)
                    if let id = local.messageIds[peerId]?.last {
                        let movedTimestamp = movedBack.map { Int32(clamping: Int64(local.timestamp) - Int64($0)) }
                        transaction.updateMessage(MessageId(peerId: peerId, namespace: self.namespace, id: id), update: { current in
                            return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: movedTimestamp ?? current.timestamp, flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags, localTags: current.localTags, forwardInfo: nil, authorId: nil, text: "edit \(step)", attributes: [], media: []))
                        })
                    }
                case let .rename(i):
                    let version = (local.titleVersion[i] ?? 0) + 1
                    local.titleVersion[i] = version
                    transaction.updatePeersInternal([self.peer(i, version: version)], update: { _, updated in updated })
                case let .readState(i, unread):
                    transaction.resetIncomingReadStates([self.peerId(i): [self.namespace: .idBased(maxIncomingReadId: unread ? 0 : 10, maxOutgoingReadId: 0, maxKnownId: 10, count: unread ? 3 : 0, markedUnread: false)]])
                case let .read(i):
                    let peerId = self.peerId(i)
                    transaction.applyIncomingReadMaxId(MessageId(peerId: peerId, namespace: self.namespace, id: local.nextMessageId[peerId] ?? 1))
                case let .markUnread(i, value):
                    transaction.applyMarkUnread(peerId: self.peerId(i), namespace: self.namespace, value: value, interactive: false)
                case let .mute(i, value):
                    transaction.updateCurrentPeerNotificationSettings([self.peerId(i): FixtureNotificationSettings(isMuted: value)])
                case let .contacts(indices):
                    transaction.replaceContactPeerIds(Set(indices.map { self.peerId($0) }))
                case let .cachedData(i, other):
                    transaction.updatePeerCachedData(peerIds: [self.peerId(i)], update: { _, _ in FixtureCachedPeerData(peerIds: [self.peerId(other)]) })
                case let .toggleHidden(i):
                    let peerId = self.peerId(i)
                    if let index = local.hidden.removeValue(forKey: peerId) {
                        transaction.removeChatHidden(peerId: peerId, index: index)
                    } else {
                        local.hidden[peerId] = transaction.addChatHidden(peerId: peerId)
                    }
                case let .draft(i, overrideOffset, byte):
                    let override = overrideOffset.map { Int32(clamping: Int64(local.timestamp) + Int64($0)) }
                    transaction.setPeerChatInterfaceState(self.peerId(i), state: StoredPeerChatInterfaceState(overrideChatTimestamp: override, historyScrollMessageIndex: nil, associatedMessageIds: [], data: Data([byte])))
                case let .pin(indices):
                    var pinned: [PinnedItemId] = []
                    for i in indices {
                        let item = PinnedItemId.peer(self.peerId(i))
                        if !pinned.contains(item) {
                            pinned.append(item)
                        }
                    }
                    transaction.setPinnedItemIds(groupId: .root, itemIds: pinned)
                case let .move(i, toArchive, notIncluded):
                    transaction.updatePeerChatListInclusion(self.peerId(i), inclusion: notIncluded ? .notIncluded : .ifHasMessagesOrOneOf(groupId: toArchive ? self.archive : .root, pinningIndex: nil, minTimestamp: nil))
                case let .hole(archive, before, remove, peer):
                    let groupId: PeerGroupId = archive ? self.archive : .root
                    if remove, let index = local.holes[groupId]?.popLast() {
                        transaction.replaceChatListHole(groupId: groupId, index: index, hole: nil)
                    } else {
                        let holePeerId = peer.map { self.peerId($0) } ?? MessageHistoryTableFixture.peerId(0)
                        let index = MessageIndex(id: MessageId(peerId: holePeerId, namespace: 0, id: 1), timestamp: Int32(clamping: Int64(local.timestamp) - Int64(before)))
                        local.holes[groupId, default: []].append(index)
                        transaction.addChatListHole(groupId: groupId, hole: ChatListHole(index: index))
                    }
                case let .preferences(key, byte):
                    transaction.setPreferencesEntry(key: ValueBoxKey("p\(key)"), value: PreferencesEntry(data: Data([byte])))
                case let .itemCache(byte):
                    transaction.putItemCacheEntry(id: ItemCacheEntryId(collectionId: 1, key: ValueBoxKey(length: 8)), entry: CodableEntry(data: Data([byte])))
                }
            }
        }
        model = local
    }

    // MARK: - Reading from scratch

    private func firstValue<T>(_ signal: Signal<T, NoError>) -> T? {
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var result: T?
        let disposable = signal.start(next: { value in
            lock.lock()
            if result == nil {
                result = value
                semaphore.signal()
            }
            lock.unlock()
        })
        if semaphore.wait(timeout: .now() + 10.0) == .timedOut {
            XCTFail("no value")
        }
        disposable.dispose()
        lock.lock()
        defer { lock.unlock() }
        return result
    }

    private struct Configuration {
        let name: String
        let make: (Postbox) -> Signal<(ChatListView, ViewUpdateType), NoError>
    }

    private func configurations(middleTimestamp: Int32) -> [Configuration] {
        let middle = ChatListIndex(pinningIndex: nil, messageIndex: MessageIndex(id: MessageId(peerId: self.peerId(0), namespace: self.namespace, id: 1), timestamp: middleTimestamp))
        let summary = ChatListEntrySummaryComponents()
        return [
            Configuration(name: "main list", make: { $0.tailChatListView(groupId: .root, count: 8, summaryComponents: summary) }),
            Configuration(name: "main list, larger than the list", make: { $0.tailChatListView(groupId: .root, count: 60, summaryComponents: summary) }),
            Configuration(name: "main list, middle", make: { $0.aroundChatListView(groupId: .root, index: middle, count: 6, summaryComponents: summary) }),
            Configuration(name: "archive, larger than the archive", make: { $0.tailChatListView(groupId: self.archive, count: 20, summaryComponents: summary) }),
            Configuration(name: "sparse folder with the archive and pins", make: { $0.tailChatListView(groupId: .root, filterPredicate: self.sparseFolder(pinned: [self.peerId(4), self.peerId(1)], archive: true), count: 50, summaryComponents: summary) }),
            Configuration(name: "sparse folder, small window", make: { $0.tailChatListView(groupId: .root, filterPredicate: self.sparseFolder(archive: false), count: 5, summaryComponents: summary) }),
            Configuration(name: "sparse folder, middle", make: { $0.aroundChatListView(groupId: .root, filterPredicate: self.sparseFolder(archive: true), index: middle, count: 5, summaryComponents: summary) }),
            Configuration(name: "unread", make: { $0.tailChatListView(groupId: .root, filterPredicate: self.unreadFolder(), count: 50, summaryComponents: summary) }),
        ]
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
        return "[\(entries.joined(separator: ", "))] earlier: \(String(describing: view.earlierIndex)) later: \(String(describing: view.laterIndex)) groups: \(view.groupEntries.count)"
    }

    /// The lists, and every chat's index row, as the database holds them: caches dropped first.
    private func readFromScratch(_ fixture: PostboxFixture, configurations: [Configuration]) -> (views: [ChatListView?], indexRows: [String]) {
        fixture.postbox.clearCaches()
        let indexRows = fixture.transaction { transaction -> [String] in
            return (0 ..< self.peerCount).map { i -> String in
                let peerId = self.peerId(i)
                let index = transaction.getPeerChatListIndex(peerId)
                return "\(i): \(String(describing: transaction.getPeerChatListInclusion(peerId))) \(String(describing: index?.0)) \(String(describing: index?.1))"
            } + ["chats with a row: \(transaction.chatListGetAllPeerIds().map { $0.toInt64() }.sorted())"]
        } ?? []
        let views = configurations.map { configuration in
            return self.firstValue(configuration.make(fixture.postbox) |> map { $0.0 })
        }
        return (views, indexRows)
    }

    // MARK: - Rows written only when changed

    func testRowsWrittenOnlyWhenChangedLeaveTheSameTablesAsWritingEveryRow() {
        for seed: UInt64 in [21, 22, 23] {
            let matched = self.compareWrites(seed: seed, steps: 150)
            self.closeFixtures()
            if !matched {
                break
            }
        }
    }

    /// Returns false after the first mismatch so one bad seed reports once.
    private func compareWrites(seed: UInt64, steps: Int) -> Bool {
        var random = FixtureRandom(seed: seed)
        var processRandom = FixtureRandom(seed: seed &+ 1000)
        let everyRow = self.makeFixture()
        let changedRows = self.makeFixture()
        guard let everyRowOtherProcess = everyRow.openAnotherProcess(), let changedRowsOtherProcess = changedRows.openAnotherProcess() else {
            XCTFail("no value box")
            return false
        }
        var everyRowModel = Model()
        var changedRowsModel = Model()
        ChatListRowWriteTestHooks.writeUnchangedRows = true
        self.seed(everyRow, model: &everyRowModel)
        ChatListRowWriteTestHooks.writeUnchangedRows = false
        self.seed(changedRows, model: &changedRowsModel)
        let configurations = self.configurations(middleTimestamp: Int32(clamping: Int64(changedRowsModel.timestamp) - 200))

        var history: [String] = []
        for step in 0 ..< steps {
            let operations = ChatListFromScratchEquivalenceTests.randomOperations(&random, peerCount: self.peerCount)
            let otherProcess = ChatListFromScratchEquivalenceTests.runsInAnotherProcess(operations, &processRandom)
            history.append("\(step)\(otherProcess ? " (another process)" : ""): \(operations)")
            ChatListRowWriteTestHooks.writeUnchangedRows = true
            self.apply(operations, to: everyRow, model: &everyRowModel, step: step, in: otherProcess ? everyRowOtherProcess : nil)
            ChatListRowWriteTestHooks.writeUnchangedRows = false
            self.apply(operations, to: changedRows, model: &changedRowsModel, step: step, in: otherProcess ? changedRowsOtherProcess : nil)

            let expected = self.readFromScratch(everyRow, configurations: configurations)
            let actual = self.readFromScratch(changedRows, configurations: configurations)
            if expected.indexRows != actual.indexRows {
                XCTFail("seed \(seed) step \(step): index rows differ\nevery row:    \(expected.indexRows)\nchanged rows: \(actual.indexRows)\nsteps: \(history.suffix(20).joined(separator: " | "))")
                return false
            }
            for (configuration, (lhs, rhs)) in zip(configurations, zip(expected.views, actual.views)) {
                if lhs?.entries != rhs?.entries || lhs?.earlierIndex != rhs?.earlierIndex || lhs?.laterIndex != rhs?.laterIndex || lhs?.groupEntries != rhs?.groupEntries {
                    XCTFail("seed \(seed) step \(step): \(configuration.name) differs\nevery row:    \(self.describe(lhs))\nchanged rows: \(self.describe(rhs))\nsteps: \(history.suffix(20).joined(separator: " | "))")
                    return false
                }
            }
        }
        return true
    }

    // MARK: - Tail counts

    func testTailCountsEqualWhatATailViewMadeFromScratchShows() {
        for seed: UInt64 in [31, 32, 33, 34] {
            let matched = self.compareTailCounts(seed: seed, steps: 200)
            self.closeFixtures()
            if !matched {
                break
            }
        }
    }

    /// Returns false after the first mismatch so one bad seed reports once.
    private func compareTailCounts(seed: UInt64, steps: Int) -> Bool {
        var random = FixtureRandom(seed: seed)
        var processRandom = FixtureRandom(seed: seed &+ 1000)
        let fixture = self.makeFixture()
        guard let otherProcess = fixture.openAnotherProcess() else {
            XCTFail("no value box")
            return false
        }
        var model = Model()
        self.seed(fixture, model: &model)

        // The two screens' windows (10 and 11 rows of the main list), the archive, and windows smaller and larger than
        // the list.
        let windows: [(PeerGroupId, Int)] = [(.root, 10), (.root, 11), (self.archive, 10), (.root, 3), (.root, 1), (.root, 40)]
        let live = windows.map { groupId, count -> PostboxFixture.Recorder<ChatListTailCountsView> in
            let recorder = fixture.observe(.chatListTailCounts(groupId: groupId, count: count), as: ChatListTailCountsView.self)
            recorder.waitForValues(count: 1)
            return recorder
        }

        func check(_ step: String) -> Bool {
            // The app's next transaction, which notices another process's write.
            fixture.transaction { _ in }
            for ((groupId, count), recorder) in zip(windows, live) {
                guard let counts = recorder.values.last else {
                    XCTFail("no counts")
                    return false
                }
                let view = self.firstValue(fixture.postbox.tailChatListView(groupId: groupId, count: count, summaryComponents: ChatListEntrySummaryComponents()) |> map { $0.0 })
                let entries = view?.entries.count ?? -1
                let chats = view?.entries.filter { entry in
                    if case .MessageEntry = entry {
                        return true
                    } else {
                        return false
                    }
                }.count ?? -1
                if counts.entries != entries || counts.chats != chats {
                    XCTFail("seed \(seed) \(step): \(groupId.rawValue)/\(count) counts \(counts.entries) entries, \(counts.chats) chats; the view shows \(entries), \(chats): \(self.describe(view))")
                    return false
                }
            }
            return true
        }

        if !check("start") {
            return false
        }
        var history: [String] = []
        for step in 0 ..< steps {
            let operations = ChatListFromScratchEquivalenceTests.randomOperations(&random, peerCount: self.peerCount)
            let inOtherProcess = ChatListFromScratchEquivalenceTests.runsInAnotherProcess(operations, &processRandom)
            history.append("\(step)\(inOtherProcess ? " (another process)" : ""): \(operations)")
            self.apply(operations, to: fixture, model: &model, step: step, in: inOtherProcess ? otherProcess : nil)
            if !check("step \(step)\nsteps: \(history.suffix(20).joined(separator: " | "))") {
                return false
            }
        }
        return true
    }
    /// The hole a counts view names for the hole managers (`Postbox.chatListHolesView`) is the one a tail view of the
    /// same window names: each is opened alone after every random transaction.
    func testTailCountsNameTheHoleATailViewNames() {
        for seed: UInt64 in [41, 42] {
            let matched = self.compareTrackedHoles(seed: seed, steps: 100)
            self.closeFixtures()
            if !matched {
                break
            }
        }
    }

    private func compareTrackedHoles(seed: UInt64, steps: Int) -> Bool {
        var random = FixtureRandom(seed: seed)
        let fixture = self.makeFixture()
        var model = Model()
        self.seed(fixture, model: &model)
        let holes = fixture.observe(fixture.postbox.chatListHolesView() |> map { view in
            return view.entries
        })
        holes.waitForValues(count: 1)
        let windows: [(PeerGroupId, Int)] = [(.root, 10), (.root, 11), (self.archive, 10), (.root, 3)]

        /// The holes named while only `signal` is open.
        func namedHoles<T>(_ signal: Signal<T, NoError>) -> Set<ChatListHolesEntry> {
            let disposable = signal.start()
            fixture.transaction { _ in }
            let named = holes.values.last ?? []
            disposable.dispose()
            fixture.transaction { _ in }
            return named
        }

        var history: [String] = []
        for step in 0 ..< steps {
            let operations = ChatListFromScratchEquivalenceTests.randomOperations(&random, peerCount: self.peerCount)
            history.append("\(step): \(operations)")
            self.apply(operations, to: fixture, model: &model, step: step)
            for (groupId, count) in windows {
                let byCounts = namedHoles(fixture.postbox.combinedView(keys: [.chatListTailCounts(groupId: groupId, count: count)]))
                let byView = namedHoles(fixture.postbox.tailChatListView(groupId: groupId, count: count, summaryComponents: ChatListEntrySummaryComponents()))
                if byCounts != byView {
                    XCTFail("seed \(seed) step \(step): \(groupId.rawValue)/\(count) names \(byCounts), the view \(byView)\nsteps: \(history.suffix(20).joined(separator: " | "))")
                    return false
                }
            }
        }
        if holes.values.last?.isEmpty == false {
            XCTFail("a hole is still named with nothing open")
            return false
        }
        return true
    }
}
