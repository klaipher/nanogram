import Foundation
import XCTest
import Postbox
import SwiftSignalKit
@testable import TelegramCore

/// `TelegramEngine.Messages.chatListTailCounts` replaces a tail chat list kept open only to be counted (the contacts
/// below a short chat list: `chatList(group:count: 10).items.count >= 5`; the downloads row: a tail view of 11 with at
/// least 10 entries). Its numbers must be what those lists gave: `chats` an `EngineChatList`'s `items.count`, `rows` the
/// view's `entries.count`, after every random change of a real Postbox (holes, pins, moves, read marks included).
final class ChatListTailCountsTests: XCTestCase {
    // Set in setUp, cleared in tearDown (one test class instance per test).
    // swiftlint:disable:next implicitly_unwrapped_optional
    private var postbox: Postbox!
    // swiftlint:disable:next implicitly_unwrapped_optional
    private var directory: URL!
    private let accountPeerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1))

    override func setUpWithError() throws {
        initializeAccountManagement()
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("chat-list-tail-counts-" + UUID().uuidString)
        let encryption = ValueBoxEncryptionParameters(forceEncryptionIfNoSet: false, key: try XCTUnwrap(.init(data: Data(count: 32))), salt: try XCTUnwrap(.init(data: Data(count: 16))))
        let opened = try self.value(openPostbox(basePath: self.directory.path, seedConfiguration: telegramPostboxSeedConfiguration, encryptionParameters: encryption, timestampForAbsoluteTimeBasedOperations: 1_800_000_000, isMainProcess: true, isTemporary: false, isReadOnly: false, useCopy: false, useCaches: true, removeDatabaseOnError: false)
            |> filter { result in
                if case .upgrading = result {
                    return false
                }
                return true
            })
        guard case let .postbox(postbox) = opened else {
            throw NSError(domain: "ChatListTailCountsTests", code: 1)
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

    private func peerId(_ i: Int) -> PeerId {
        return PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(Int64(100 + i)))
    }

    private func user(_ i: Int) -> TelegramUser {
        return TelegramUser(id: self.peerId(i), accessHash: nil, firstName: "User \(i)", lastName: nil, username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
    }

    private func message(_ i: Int, id: Int32, timestamp: Int32) -> StoreMessage {
        return StoreMessage(id: MessageId(peerId: self.peerId(i), namespace: Namespaces.Message.Cloud, id: id), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: timestamp, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: self.peerId(i), text: "\(id)", attributes: [], media: [])
    }

    func testCountsAreWhatTheCountedListsShowed() throws {
        let peerCount = 16
        var random = SplitMix(seed: 7)
        var nextId: [Int: Int32] = [:]
        var timestamp: Int32 = 100_000
        var holes: [MessageIndex] = []

        let _ = try self.value(self.postbox.transaction { transaction -> Void in
            transaction.updatePeersInternal((0 ..< peerCount).map { self.user($0) }, update: { _, updated in updated })
            // The seed starts each list with a hole at its top (nothing known yet), as a login removes the main
            // list's; the steps add their own.
            if let hole = self.postbox.seedConfiguration.initializeChatListWithHole.topLevel {
                transaction.replaceChatListHole(groupId: .root, index: hole.index, hole: nil)
            }
            if let hole = self.postbox.seedConfiguration.initializeChatListWithHole.groups {
                transaction.replaceChatListHole(groupId: Namespaces.PeerGroup.archive, index: hole.index, hole: nil)
            }
        })

        // The windows the two screens used, and smaller ones.
        let windows = [10, 11, 3]
        for step in 0 ..< 120 {
            let i = random.int(peerCount)
            let kind = random.int(8)
            let _ = try self.value(self.postbox.transaction { transaction -> Void in
                switch kind {
                case 0, 1, 2:
                    let id = (nextId[i] ?? 0) + 1
                    nextId[i] = id
                    timestamp += Int32(truncatingIfNeeded: 1 + random.int(20))
                    transaction.updatePeerChatListInclusion(self.peerId(i), inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
                    let _ = transaction.addMessages([self.message(i, id: id, timestamp: timestamp)], location: .Random)
                case 3:
                    transaction.updatePeerChatListInclusion(self.peerId(i), inclusion: .notIncluded)
                case 4:
                    if let index = holes.popLast() {
                        transaction.replaceChatListHole(groupId: .root, index: index, hole: nil)
                    } else {
                        let index = MessageIndex(id: MessageId(peerId: self.peerId(0), namespace: Namespaces.Message.Cloud, id: 1), timestamp: Int32(clamping: Int64(timestamp) - Int64(random.int(200))))
                        holes.append(index)
                        transaction.addChatListHole(groupId: .root, hole: ChatListHole(index: index))
                    }
                case 5:
                    transaction.setPinnedItemIds(groupId: .root, itemIds: (0 ..< random.int(3)).map { _ in PinnedItemId.peer(self.peerId(random.int(peerCount))) }.reduce(into: [PinnedItemId]()) { result, item in
                        if !result.contains(item) {
                            result.append(item)
                        }
                    })
                case 6:
                    transaction.updatePeerChatListInclusion(self.peerId(i), inclusion: .ifHasMessagesOrOneOf(groupId: random.bool() ? Namespaces.PeerGroup.archive : .root, pinningIndex: nil, minTimestamp: nil))
                default:
                    transaction.applyIncomingReadMaxId(MessageId(peerId: self.peerId(i), namespace: Namespaces.Message.Cloud, id: nextId[i] ?? 1))
                }
            })
            for count in windows {
                let list = try self.value(self.postbox.tailChatListView(groupId: .root, count: count, summaryComponents: ChatListEntrySummaryComponents()))
                let key: PostboxViewKey = .chatListTailCounts(groupId: .root, count: count)
                let counts = try self.value(self.postbox.combinedView(keys: [key]) |> map { views in
                    return views.views[key] as? ChatListTailCountsView
                })
                let items = EngineChatList(list.0, accountPeerId: self.accountPeerId).items.count
                XCTAssertEqual(counts?.chats, items, "step \(step), window \(count): chats")
                XCTAssertEqual(counts?.entries, list.0.entries.count, "step \(step), window \(count): rows")
                if counts?.chats != items || counts?.entries != list.0.entries.count {
                    return
                }
            }
        }
    }
}

/// Deterministic generator, so a failing step can be replayed.
private struct SplitMix {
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
