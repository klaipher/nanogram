import Foundation
import XCTest
import SwiftSignalKit
import Postbox
import TelegramApi
@testable import TelegramCore

/// The stored feed post cleanup (Nanogram, owner decision 2026-12-02, B2): only posts the feed added for channels the
/// user is not a member of, recorded a week ago or more, and only when nothing needs them; they leave no record of a
/// deletion, so a fetch stores them again.
final class FeedStoredPostsCleanupTests: XCTestCase {
    private var fixture: StateSyncFixture?
    private let channel = StateSyncFixture.channelPeerId(501)
    /// The day the feed stored the posts (device clock), and a run 8 days later.
    private let storedAt: Int64 = 1_700_000_000
    private var later: Int64 {
        return self.storedAt + 8 * 24 * 60 * 60
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        let fixture = try StateSyncFixture(name: "feed-stored-posts")
        self.fixture = fixture
        fixture.seedAccount(state: nil)
    }

    override func tearDown() {
        let _ = self.fixture?.close()
        self.fixture = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func id(_ id: Int32, peerId: PeerId? = nil) -> MessageId {
        return MessageId(peerId: peerId ?? self.channel, namespace: Namespaces.Message.Cloud, id: id)
    }

    private func seedChannel(_ peerId: PeerId? = nil, participationStatus: TelegramChannelParticipationStatus = .left, isBroadcast: Bool = true) {
        guard let fixture = self.fixture else {
            XCTFail("Missing test fixture")
            return
        }
        fixture.seedPeers([StateSyncFixture.makeChannel(id: peerId ?? self.channel, accessHash: 1, title: "Channel", participationStatus: participationStatus, isBroadcast: isBroadcast)])
    }

    /// A post stored as the feed stores it (`.Random`, under the channel's holes), recorded on `storedAt`'s day.
    private func storeFeedPost(_ id: MessageId, tags: MessageTags = [], groupingKey: Int64? = nil, attributes: [MessageAttribute] = [], flags: StoreMessageFlags = [], localTags: LocalMessageTags = []) {
        guard let fixture = self.fixture else {
            XCTFail("Missing test fixture")
            return
        }
        let message = StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: groupingKey, threadId: 1, timestamp: Int32(clamping: self.storedAt), flags: flags, tags: tags, globalTags: [], localTags: localTags, forwardInfo: nil, authorId: nil, text: "post \(id.id)", attributes: attributes, media: [])
        let storedAt = self.storedAt
        fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([message], location: .Random)
            recordFeedStoredPosts(transaction: transaction, ids: [id], now: storedAt)
        }
    }

    private func reply(to target: MessageId) -> ReplyMessageAttribute {
        return ReplyMessageAttribute(messageId: target, threadMessageId: nil, quote: nil, isQuote: false, innerSubject: nil)
    }

    /// A message stored as an update or a fill stores it (another chat's, unless the id says otherwise).
    private func storeMessage(_ id: StoreMessageId, attributes: [MessageAttribute] = [], flags: StoreMessageFlags = [], forwardInfo: StoreMessageForwardInfo? = nil) {
        guard let fixture = self.fixture else {
            XCTFail("Missing test fixture")
            return
        }
        let message = StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: Int32(clamping: self.storedAt + 60), flags: flags, tags: [], globalTags: [], localTags: [], forwardInfo: forwardInfo, authorId: nil, text: "message", attributes: attributes, media: [])
        fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([message], location: .Random)
        }
    }

    @discardableResult
    private func runCleanup(now: Int64? = nil, live: Set<MessageId> = [], budget: Int = 2000, chunk: Int = 250) -> FeedStoredPostsCleanupResult? {
        guard let fixture = self.fixture else {
            XCTFail("Missing test fixture")
            return nil
        }
        let now = now ?? self.later
        return fixture.wait(_internal_cleanupFeedStoredPosts(postbox: fixture.postbox, liveMessageIds: { live }, now: now, budget: budget, chunk: chunk))
    }

    private func isStored(_ id: MessageId) -> Bool {
        guard let fixture = self.fixture else {
            XCTFail("Missing test fixture")
            return false
        }
        return fixture.message(id) != nil
    }

    private func recordedIds() -> [MessageId] {
        guard let fixture = self.fixture else {
            XCTFail("Missing test fixture")
            return []
        }
        return fixture.transaction { transaction -> [MessageId] in
            let index = transaction.retrieveItemCacheEntry(id: feedStoredPostsIndexEntryId())?.get(FeedStoredPostsIndex.self)
            var result: [MessageId] = []
            for day in index?.days ?? [] {
                result.append(contentsOf: transaction.retrieveItemCacheEntry(id: feedStoredPostsDayEntryId(day: day))?.get(FeedStoredPostsDay.self)?.messageIds ?? [])
            }
            return result
        } ?? []
    }

    // MARK: - Tests

    /// A week on, a post of a channel the user is not in that nothing needs goes, its record with it, and it is no
    /// recorded deletion: a later fetch stores it again.
    func testAnUnneededPostIsEvictedAfterAWeekAndCanBeStoredAgain() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.seedChannel()
        self.storeFeedPost(self.id(10))
        XCTAssertEqual(self.recordedIds(), [self.id(10)])

        let result = self.runCleanup()
        XCTAssertEqual(result?.evicted, 1)
        XCTAssertFalse(self.isStored(self.id(10)))
        XCTAssertEqual(self.recordedIds(), [])
        let recordedAsDeleted = fixture.transaction { $0.wasMessageDeletedRecently(self.id(10)) }
        XCTAssertEqual(recordedAsDeleted, false)
    }

    func testNothingIsLookedAtBeforeAWeek() {
        self.seedChannel()
        self.storeFeedPost(self.id(11))
        let result = self.runCleanup(now: self.storedAt + 6 * 24 * 60 * 60)
        XCTAssertEqual(result?.examined, 0)
        XCTAssertTrue(self.isStored(self.id(11)))
        XCTAssertEqual(self.recordedIds(), [self.id(11)])
    }

    /// A channel the user joined since keeps its posts for good: they are its history now.
    func testAChannelJoinedSinceKeepsItsPosts() {
        self.seedChannel()
        self.storeFeedPost(self.id(12))
        self.seedChannel(participationStatus: .member)
        let result = self.runCleanup()
        XCTAssertEqual(result?.forgotten, 1)
        XCTAssertTrue(self.isStored(self.id(12)))
        XCTAssertEqual(self.recordedIds(), [])
    }

    /// Only broadcast channels the user is not in: a group's posts stay.
    func testAGroupsPostsStay() {
        self.seedChannel(isBroadcast: false)
        self.storeFeedPost(self.id(13))
        self.runCleanup()
        XCTAssertTrue(self.isStored(self.id(13)))
    }

    /// A post a fill made part of the channel's history (no hole around it any more) stays for good: removing it would
    /// leave a gap no hole marks.
    func testAPostInTheChannelsLoadedHistoryStays() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.seedChannel()
        self.storeFeedPost(self.id(14))
        fixture.transaction { transaction -> Void in
            transaction.removeHole(peerId: self.channel, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... 100)
        }
        let result = self.runCleanup()
        XCTAssertEqual(result?.forgotten, 1)
        XCTAssertTrue(self.isStored(self.id(14)))
    }

    /// A post the feed holds in memory, one an open view shows, and one in the stored For you snapshot stay for now; once
    /// nothing holds them they go.
    func testHeldPostsStayForNowAndGoLater() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.seedChannel()
        self.storeFeedPost(self.id(20))
        self.storeFeedPost(self.id(21))
        self.storeFeedPost(self.id(22))
        let snapshot = CachedForYouFeed(items: [.post(EngineFeedEntry(position: EngineFeedPosition(date: 1, peerId: self.channel, id: 22), messageIds: [self.id(22)], groupingKey: nil))])
        fixture.transaction { transaction -> Void in
            if let entry = CodableEntry(snapshot) {
                transaction.putItemCacheEntry(id: forYouFeedCacheEntryId(), entry: entry)
            }
        }
        let opened = DispatchSemaphore(value: 0)
        let view = fixture.postbox.combinedView(keys: [.messages([self.id(21)])]).start(next: { _ in
            opened.signal()
        })
        XCTAssertEqual(opened.wait(timeout: .now() + 10.0), .success)

        let first = self.runCleanup(live: [self.id(20)])
        XCTAssertEqual(first?.keptForNow, 3)
        XCTAssertTrue(self.isStored(self.id(20)))
        XCTAssertTrue(self.isStored(self.id(21)))
        XCTAssertTrue(self.isStored(self.id(22)))
        XCTAssertEqual(Set(self.recordedIds()), [self.id(20), self.id(21), self.id(22)])

        view.dispose()
        fixture.transaction { transaction -> Void in
            transaction.removeItemCacheEntry(id: forYouFeedCacheEntryId())
        }
        let second = self.runCleanup()
        XCTAssertEqual(second?.evicted, 3)
        XCTAssertFalse(self.isStored(self.id(20)))
        XCTAssertFalse(self.isStored(self.id(21)))
        XCTAssertFalse(self.isStored(self.id(22)))
    }

    /// A channel in the chat list, or one whose history is open (a preview), keeps its posts for now.
    func testAChannelInTheChatListOrOpenStays() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let listed = StateSyncFixture.channelPeerId(502)
        self.seedChannel()
        self.seedChannel(listed)
        self.storeFeedPost(self.id(30))
        self.storeFeedPost(self.id(31, peerId: listed))
        fixture.seedChat(peerId: listed)
        let opened = DispatchSemaphore(value: 0)
        let history = fixture.postbox.aroundMessageHistoryViewForLocation(.peer(peerId: self.channel, threadId: nil), anchor: .upperBound, ignoreMessagesInTimestampRange: nil, ignoreMessageIds: [], count: 10, fixedCombinedReadStates: nil, topTaggedMessageIdNamespaces: [], tag: nil, appendMessagesFromTheSameGroup: false, namespaces: .all, orderStatistics: []).start(next: { _ in
            opened.signal()
        })
        XCTAssertEqual(opened.wait(timeout: .now() + 10.0), .success)
        let result = self.runCleanup()
        history.dispose()
        XCTAssertEqual(result?.keptForNow, 2)
        XCTAssertTrue(self.isStored(self.id(30)))
        XCTAssertTrue(self.isStored(self.id(31, peerId: listed)))
    }

    /// A post another stored post of its channel replies to stays; so do a pinned one and one in Downloads.
    func testRepliedToPinnedAndDownloadedPostsStay() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.seedChannel()
        self.storeFeedPost(self.id(40))
        let reply = StoreMessage(id: self.id(41), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: 1, timestamp: Int32(clamping: self.storedAt), flags: [], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: nil, text: "reply", attributes: [ReplyMessageAttribute(messageId: self.id(40), threadMessageId: nil, quote: nil, isQuote: false, innerSubject: nil)], media: [])
        fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([reply], location: .Random)
        }
        self.storeFeedPost(self.id(42), tags: [.pinned])
        self.storeFeedPost(self.id(43))
        let download = RecentDownloadItem(messageId: self.id(43), resourceId: "r43", timestamp: 1, isSeen: false)
        fixture.transaction { transaction -> Void in
            if let entry = CodableEntry(download) {
                transaction.addOrMoveToFirstPositionOrderedItemListItem(collectionId: Namespaces.OrderedItemList.RecentDownloads, item: OrderedItemListEntry(id: RecentDownloadItem.Id(id: download.messageId, resourceId: download.resourceId).rawValue, contents: entry), removeTailIfCountExceeds: 200)
            }
        }
        let result = self.runCleanup()
        XCTAssertEqual(result?.keptForNow, 3)
        XCTAssertTrue(self.isStored(self.id(40)))
        XCTAssertTrue(self.isStored(self.id(42)))
        XCTAssertTrue(self.isStored(self.id(43)))
    }

    /// A post a message of another chat replies to ("Reply in another chat", sent by anyone) stays for good, its whole
    /// album with it: that message's reply header reads it from storage, and nothing fetches a reply target again once
    /// it was stored when the reply came. Its record goes when the reply is stored.
    func testAPostRepliedToFromAnotherChatIsKeptForGood() {
        let group = StateSyncFixture.channelPeerId(504)
        self.seedChannel()
        self.seedChannel(group, participationStatus: .member, isBroadcast: false)
        self.storeFeedPost(self.id(70))
        self.storeFeedPost(self.id(71), groupingKey: 7)
        self.storeFeedPost(self.id(72), groupingKey: 7)
        self.storeFeedPost(self.id(73))
        self.storeMessage(.Id(self.id(5, peerId: group)), attributes: [self.reply(to: self.id(70))])
        self.storeMessage(.Id(self.id(6, peerId: group)), attributes: [self.reply(to: self.id(72))])
        XCTAssertEqual(self.recordedIds(), [self.id(73)])

        let result = self.runCleanup()
        XCTAssertEqual(result?.evicted, 1)
        XCTAssertTrue(self.isStored(self.id(70)))
        XCTAssertTrue(self.isStored(self.id(71)))
        XCTAssertTrue(self.isStored(self.id(72)))
        XCTAssertFalse(self.isStored(self.id(73)))
    }

    /// The user's own reply from another chat (stored with a local id before it is sent) and an edit that makes a message
    /// of another chat a reply keep the post too.
    func testAPostTheUsersOwnReplyOrAnEditPointsToIsKeptForGood() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let group = StateSyncFixture.channelPeerId(504)
        self.seedChannel()
        self.seedChannel(group, participationStatus: .member, isBroadcast: false)
        self.storeFeedPost(self.id(74))
        self.storeFeedPost(self.id(75))
        self.storeMessage(.Partial(group, Namespaces.Message.Local), attributes: [self.reply(to: self.id(74))], flags: [.Unsent])
        self.storeMessage(.Id(self.id(7, peerId: group)))
        fixture.transaction { transaction -> Void in
            transaction.updateMessage(self.id(7, peerId: group), update: { current in
                return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: current.globallyUniqueId, groupingKey: current.groupingKey, threadId: current.threadId, timestamp: current.timestamp, flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags, localTags: current.localTags, forwardInfo: nil, authorId: current.author?.id, text: current.text, attributes: current.attributes + [self.reply(to: self.id(75)) as MessageAttribute], media: current.media))
            })
        }
        XCTAssertEqual(self.recordedIds(), [])
        self.runCleanup()
        XCTAssertTrue(self.isStored(self.id(74)))
        XCTAssertTrue(self.isStored(self.id(75)))
    }

    /// A reply draft in another chat (the chat's own or a thread's) keeps the post it replies to: the draft's reply panel
    /// reads it from storage, and drops the reply when it is not there.
    func testAPostAReplyDraftInAnotherChatPointsToIsKeptForGood() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let chat = StateSyncFixture.userPeerId(77)
        let forum = StateSyncFixture.channelPeerId(505)
        self.seedChannel()
        self.storeFeedPost(self.id(76))
        self.storeFeedPost(self.id(77))
        self.storeFeedPost(self.id(78))
        let timestamp = Int32(clamping: self.storedAt)
        func draft(_ target: MessageId) -> SynchronizeableChatInputState {
            return SynchronizeableChatInputState(replySubject: EngineMessageReplySubject(messageId: target, quote: nil, innerSubject: nil), text: "draft", entities: [], timestamp: timestamp, textSelection: nil, messageEffectId: nil, suggestedPost: nil)
        }
        fixture.transaction { transaction -> Void in
            _internal_updateChatInputState(transaction: transaction, peerId: chat, threadId: nil, inputState: draft(self.id(76)))
            _internal_updateChatInputState(transaction: transaction, peerId: forum, threadId: 3, inputState: draft(self.id(77)))
        }
        XCTAssertEqual(self.recordedIds(), [self.id(78)])
        let result = self.runCleanup()
        XCTAssertEqual(result?.evicted, 1)
        XCTAssertTrue(self.isStored(self.id(76)))
        XCTAssertTrue(self.isStored(self.id(77)))
        XCTAssertFalse(self.isStored(self.id(78)))
    }

    /// A forward draft's messages (`OpaqueChatInterfaceState.forwardMessageIds`, which
    /// `TelegramEngine.Peers.setOpaqueChatInterfaceState` hands to `feedStoredPostsKeepReferenced`) stay for good, with
    /// their albums; ids that are not recorded posts change nothing.
    func testAPostAForwardDraftHoldsIsKeptForGood() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let group = StateSyncFixture.channelPeerId(504)
        self.seedChannel()
        self.seedChannel(group, participationStatus: .member, isBroadcast: false)
        self.storeFeedPost(self.id(90), groupingKey: 4)
        self.storeFeedPost(self.id(91), groupingKey: 4)
        self.storeFeedPost(self.id(92))
        self.storeMessage(.Id(self.id(10, peerId: group)))
        fixture.transaction { transaction -> Void in
            feedStoredPostsKeepReferenced(transaction: transaction, ids: [self.id(91), self.id(10, peerId: group), self.id(99)])
        }
        XCTAssertEqual(self.recordedIds(), [self.id(92)])
        XCTAssertEqual(self.runCleanup()?.evicted, 1)
        XCTAssertTrue(self.isStored(self.id(90)))
        XCTAssertTrue(self.isStored(self.id(91)))
        XCTAssertFalse(self.isStored(self.id(92)))
    }

    /// A reply inside one chat to a message of that chat is no reference from another chat: it changes no record.
    func testAReplyWithinAnotherChatChangesNoRecord() {
        let group = StateSyncFixture.channelPeerId(504)
        self.seedChannel()
        self.seedChannel(group, participationStatus: .member, isBroadcast: false)
        self.storeFeedPost(self.id(79))
        self.storeMessage(.Id(self.id(8, peerId: group)))
        self.storeMessage(.Id(self.id(9, peerId: group)), attributes: [self.reply(to: self.id(8, peerId: group))])
        XCTAssertEqual(self.recordedIds(), [self.id(79)])
        XCTAssertEqual(self.runCleanup()?.evicted, 1)
    }

    /// An album goes or stays as a whole: one of its messages held keeps the other.
    func testAnAlbumStaysWhenOneOfItsMessagesIsHeld() {
        self.seedChannel()
        self.storeFeedPost(self.id(50), groupingKey: 9)
        self.storeFeedPost(self.id(51), groupingKey: 9)
        let result = self.runCleanup(live: [self.id(51)])
        XCTAssertEqual(result?.keptForNow, 2)
        XCTAssertTrue(self.isStored(self.id(50)))
        XCTAssertTrue(self.isStored(self.id(51)))
    }

    // MARK: - One test per safety rule (each fails when its check is removed)

    /// A post a fill of one of its tag spaces took in (the channel's Photos tab was opened: its tag hole is gone while
    /// the main one stays) stays for good: that list would have a gap no hole marks.
    func testAPostInALoadedTagSpaceStaysForGood() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.seedChannel()
        self.storeFeedPost(self.id(100), tags: [.photo])
        self.storeFeedPost(self.id(101))
        fixture.transaction { transaction -> Void in
            transaction.removeHole(peerId: self.channel, threadId: nil, namespace: Namespaces.Message.Cloud, space: .tag(.photo), range: 1 ... 1000)
        }
        let result = self.runCleanup()
        XCTAssertEqual(result?.forgotten, 1)
        XCTAssertEqual(result?.evicted, 1)
        XCTAssertTrue(self.isStored(self.id(100)))
        XCTAssertFalse(self.isStored(self.id(101)))
    }

    /// A post a server count takes in (a tag summary whose range reaches it) stays for good: a removal lowers the count,
    /// and storing it again does not raise it. One above the range goes (its store raised the count, its removal lowers
    /// it back).
    func testAPostACountTakesInStaysForGood() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.seedChannel()
        self.storeFeedPost(self.id(102), tags: [.photo])
        self.storeFeedPost(self.id(103), tags: [.photo])
        fixture.transaction { transaction -> Void in
            transaction.replaceMessageTagSummary(peerId: self.channel, threadId: nil, tagMask: .photo, namespace: Namespaces.Message.Cloud, customTag: nil, count: 5, maxId: 102)
        }
        let result = self.runCleanup()
        XCTAssertEqual(result?.forgotten, 1)
        XCTAssertEqual(result?.evicted, 1)
        XCTAssertTrue(self.isStored(self.id(102)))
        XCTAssertFalse(self.isStored(self.id(103)))
    }

    /// A channel a chat folder includes, pins or excludes keeps its posts for now.
    func testAChannelInAFolderKeepsItsPostsForNow() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let pinned = StateSyncFixture.channelPeerId(506)
        let excluded = StateSyncFixture.channelPeerId(507)
        self.seedChannel()
        self.seedChannel(pinned)
        self.seedChannel(excluded)
        self.storeFeedPost(self.id(104))
        self.storeFeedPost(self.id(104, peerId: pinned))
        self.storeFeedPost(self.id(104, peerId: excluded))
        let folder: ChatListFilter = .filter(id: 2, title: ChatFolderTitle(text: "Folder", entities: [], enableAnimations: true), emoticon: nil, data: ChatListFilterData(isShared: false, hasSharedLinks: false, categories: .contacts, excludeMuted: false, excludeRead: false, excludeArchived: false, includePeers: ChatListFilterIncludePeers(peers: [self.channel], pinnedPeers: [pinned]), excludePeers: [excluded], color: nil))
        fixture.transaction { transaction -> Void in
            let _ = updateChatListFiltersState(transaction: transaction, { state in
                var state = state
                state.filters = [folder]
                return state
            })
        }
        let result = self.runCleanup()
        XCTAssertEqual(result?.keptForNow, 3)
        XCTAssertTrue(self.isStored(self.id(104)))
        XCTAssertTrue(self.isStored(self.id(104, peerId: pinned)))
        XCTAssertTrue(self.isStored(self.id(104, peerId: excluded)))
    }

    /// A post in the stored Added window (filter 0, what News shows) stays for now.
    func testAPostInTheStoredAddedWindowStaysForNow() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.seedChannel()
        self.storeFeedPost(self.id(105))
        self.storeFeedPost(self.id(106))
        let added = CachedAddedFeed(entries: [EngineFeedEntry(position: EngineFeedPosition(date: 1, peerId: self.channel, id: 105), messageIds: [self.id(105)], groupingKey: nil)], readMaxPosition: nil)
        fixture.transaction { transaction -> Void in
            if let entry = CodableEntry(added) {
                transaction.putItemCacheEntry(id: addedFeedCacheEntryId(filterId: 0), entry: entry)
            }
        }
        let result = self.runCleanup()
        XCTAssertEqual(result?.keptForNow, 1)
        XCTAssertEqual(result?.evicted, 1)
        XCTAssertTrue(self.isStored(self.id(105)))
        XCTAssertFalse(self.isStored(self.id(106)))
    }

    /// A post a stored message of its channel was forwarded from, and the channel's pinned message (its cached data, not
    /// the tag), stay for now.
    func testAForwardSourceAndTheCachedPinnedMessageStayForNow() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.seedChannel()
        self.storeFeedPost(self.id(107))
        self.storeFeedPost(self.id(109))
        self.storeFeedPost(self.id(110))
        let date = Int32(clamping: self.storedAt)
        self.storeMessage(.Id(self.id(108)), forwardInfo: StoreMessageForwardInfo(authorId: self.channel, sourceId: self.channel, sourceMessageId: self.id(107), date: date, authorSignature: nil, psaType: nil, flags: []))
        fixture.transaction { transaction -> Void in
            transaction.updatePeerCachedData(peerIds: [self.channel], update: { _, current in
                return ((current as? CachedChannelData) ?? CachedChannelData()).withUpdatedPinnedMessageId(self.id(109))
            })
        }
        let result = self.runCleanup()
        XCTAssertEqual(result?.keptForNow, 2)
        XCTAssertEqual(result?.evicted, 1)
        XCTAssertTrue(self.isStored(self.id(107)))
        XCTAssertTrue(self.isStored(self.id(109)))
        XCTAssertFalse(self.isStored(self.id(110)))
    }

    /// A failed post and one with custom tags (a saved-message tag) stay for good; one with local tags stays for now.
    func testFailedTaggedAndLocallyTaggedPostsStay() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.seedChannel()
        let tag = ReactionsMessageAttribute(canViewList: false, isTags: true, reactions: [MessageReaction(value: .builtin("👍"), count: 1, chosenOrder: 0)], recentPeers: [], topPeers: [])
        self.storeFeedPost(self.id(111), flags: [.Failed])
        self.storeFeedPost(self.id(112), attributes: [tag])
        self.storeFeedPost(self.id(113), localTags: [.OutgoingDeliveredToServer])
        XCTAssertEqual(fixture.message(self.id(112))?.customTags.isEmpty, false)
        let result = self.runCleanup()
        XCTAssertEqual(result?.forgotten, 2)
        XCTAssertEqual(result?.keptForNow, 1)
        XCTAssertTrue(self.isStored(self.id(111)))
        XCTAssertTrue(self.isStored(self.id(112)))
        XCTAssertTrue(self.isStored(self.id(113)))
    }

    /// A channel with more stored messages than the scan reads is not scanned for references: its posts stay for now.
    func testAChannelTooLargeToScanKeepsItsPostsForNow() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.seedChannel()
        self.storeFeedPost(self.id(114))
        self.storeFeedPost(self.id(115))
        let verdicts = fixture.transaction { transaction -> [FeedStoredPostVerdict] in
            let limited = FeedStoredPostsProtection(transaction: transaction, liveMessageIds: [], maxScannedMessages: 1)
            let scanned = FeedStoredPostsProtection(transaction: transaction, liveMessageIds: [], maxScannedMessages: 2)
            return [limited.verdict(self.id(114)), scanned.verdict(self.id(114))]
        }
        XCTAssertEqual(verdicts, [.keepForNow, .evict])
    }

    /// An album with one message in loaded history (outside its hole) stays for good as a whole.
    func testAnAlbumWithAMessageInLoadedHistoryStaysForGood() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.seedChannel()
        self.storeFeedPost(self.id(116), groupingKey: 3)
        self.storeFeedPost(self.id(117), groupingKey: 3)
        fixture.transaction { transaction -> Void in
            transaction.removeHole(peerId: self.channel, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 117 ... 117)
        }
        let result = self.runCleanup()
        XCTAssertEqual(result?.forgotten, 2)
        XCTAssertTrue(self.isStored(self.id(116)))
        XCTAssertTrue(self.isStored(self.id(117)))
    }

    /// A post its thread's fill took in (the thread's hole is gone around it, the chat's stays) stays for good; one still
    /// under the thread's hole goes.
    func testAPostInALoadedThreadStaysForGood() throws {
        let fixture = try XCTUnwrap(self.fixture)
        self.seedChannel()
        self.storeFeedPost(self.id(118))
        self.storeFeedPost(self.id(300))
        fixture.transaction { transaction -> Void in
            transaction.removeHole(peerId: self.channel, threadId: 1, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... 200)
        }
        let result = self.runCleanup()
        XCTAssertEqual(result?.forgotten, 1)
        XCTAssertEqual(result?.evicted, 1)
        XCTAssertTrue(self.isStored(self.id(118)))
        XCTAssertFalse(self.isStored(self.id(300)))
    }

    /// A run looks at no more than its budget; the next run goes on.
    func testARunStopsAtItsBudget() {
        self.seedChannel()
        for id in Int32(60) ..< Int32(65) {
            self.storeFeedPost(self.id(id))
        }
        let first = self.runCleanup(budget: 2, chunk: 1)
        XCTAssertEqual(first?.examined, 2)
        XCTAssertEqual(self.recordedIds().count, 3)
        let second = self.runCleanup()
        XCTAssertEqual(second?.evicted, 3)
        XCTAssertEqual(self.recordedIds(), [])
    }

    /// The feed's store records a post it adds for a broadcast channel the user is not in; not one stored before (by the
    /// feed or anything else), and not a joined channel's. An evicted post a later page brings back is stored and
    /// recorded again.
    func testTheFeedsStoreRecordsOnlyThePostsItAdds() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let joined = StateSyncFixture.channelPeerId(503)
        let storedAt = self.storedAt
        let later = self.later
        func store(_ posts: [Api.Message], chats: [Api.Chat], now: Int64) {
            fixture.transaction { transaction -> Void in
                let _ = storeFeedMessages(transaction: transaction, accountPeerId: StateSyncFixture.accountPeerId, messages: posts, chats: chats, users: [], now: now)
            }
        }
        let channel = StateSyncApi.broadcastChannel(id: 501, title: "Left", left: true)
        let joinedChannel = StateSyncApi.broadcastChannel(id: 503, title: "Joined", left: false)
        let date = Int32(clamping: storedAt)
        // Stored before the feed saw it, by something else.
        self.seedChannel()
        fixture.storeMessage(peerId: self.channel, id: 30, timestamp: date, authorId: nil, text: "elsewhere", location: .Random)

        store([StateSyncApi.channelPost(id: 10, channelId: 501, date: date), StateSyncApi.channelPost(id: 30, channelId: 501, date: date), StateSyncApi.channelPost(id: 20, channelId: 503, date: date)], chats: [channel, joinedChannel], now: storedAt)
        XCTAssertEqual(self.recordedIds(), [self.id(10)])
        XCTAssertTrue(self.isStored(self.id(20, peerId: joined)))
        store([StateSyncApi.channelPost(id: 10, channelId: 501, date: date)], chats: [channel], now: storedAt)
        XCTAssertEqual(self.recordedIds(), [self.id(10)])

        XCTAssertEqual(self.runCleanup()?.evicted, 1)
        XCTAssertFalse(self.isStored(self.id(10)))
        XCTAssertTrue(self.isStored(self.id(30)))
        store([StateSyncApi.channelPost(id: 10, channelId: 501, date: date)], chats: [channel], now: later)
        XCTAssertTrue(self.isStored(self.id(10)))
        XCTAssertEqual(self.recordedIds(), [self.id(10)])
    }

    /// Only a cloud post of a broadcast channel the user is not in is recorded, once; very old records go unexamined.
    func testWhatIsRecorded() throws {
        let fixture = try XCTUnwrap(self.fixture)
        let left = StateSyncFixture.makeChannel(id: self.channel, accessHash: 1, title: "Left", participationStatus: .left)
        let member = StateSyncFixture.makeChannel(id: self.channel, accessHash: 1, title: "Member", participationStatus: .member)
        let group = StateSyncFixture.makeChannel(id: self.channel, accessHash: 1, title: "Group", participationStatus: .left, isBroadcast: false)
        XCTAssertTrue(feedStoredPostIsRecorded(id: self.id(1), peer: left))
        XCTAssertFalse(feedStoredPostIsRecorded(id: self.id(1), peer: member))
        XCTAssertFalse(feedStoredPostIsRecorded(id: self.id(1), peer: group))
        XCTAssertFalse(feedStoredPostIsRecorded(id: MessageId(peerId: self.channel, namespace: Namespaces.Message.Local, id: 1), peer: left))
        XCTAssertFalse(feedStoredPostIsRecorded(id: self.id(1), peer: nil))

        let storedAt = self.storedAt
        let muchLater = storedAt + 100 * 24 * 60 * 60
        fixture.transaction { transaction -> Void in
            recordFeedStoredPosts(transaction: transaction, ids: [self.id(1), self.id(2)], now: storedAt)
            recordFeedStoredPosts(transaction: transaction, ids: [self.id(2), self.id(3)], now: storedAt)
        }
        XCTAssertEqual(self.recordedIds(), [self.id(1), self.id(2), self.id(3)])
        fixture.transaction { transaction -> Void in
            recordFeedStoredPosts(transaction: transaction, ids: [self.id(4)], now: muchLater)
        }
        XCTAssertEqual(self.recordedIds(), [self.id(4)])
    }
}
