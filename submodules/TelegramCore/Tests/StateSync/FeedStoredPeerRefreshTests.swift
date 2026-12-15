import Foundation
import XCTest
import SwiftSignalKit
import Postbox
import TelegramApi
@testable import TelegramCore

/// A feed page that changes a channel (its title, photo, badge) refreshes the rows of that channel's stored posts, even
/// those the server sent back unchanged (Nanogram). The feed's rows read their messages through a `MessagesView`, which
/// takes a message's peers when it reads the message and re-reads it only when the message itself is written; a peer
/// write alone does not reach it. Upstream rewrote every stored post of a page, so every row took the page's peers; a
/// post left unwritten because nothing in it changed (`feedStoredMessageIsCurrent`) kept the peers its view read first.
final class FeedStoredPeerRefreshTests: StateSyncTestCase {
    private let channelId: Int64 = 77
    private let otherChannelId: Int64 = 78

    private func postId(channel: Int64, id: Int32) -> MessageId {
        return MessageId(peerId: StateSyncFixture.channelPeerId(channel), namespace: Namespaces.Message.Cloud, id: id)
    }

    /// Stores one feed page the way For you and Added do.
    private func storePage(posts: [Api.Message], chats: [Api.Chat]) {
        self.fixture.transaction { transaction -> Void in
            let _ = storeFeedMessages(transaction: transaction, accountPeerId: StateSyncFixture.accountPeerId, messages: posts, chats: chats, users: [])
        }
    }

    /// The title of the channel a stored post's row shows, as the feed's messages view delivers it.
    private func observeRowTitle(_ id: MessageId) -> SignalRecorder<String?> {
        let key = PostboxViewKey.messages(Set([id]))
        return self.fixture.observe(self.fixture.postbox.combinedView(keys: [key])
        |> map { views -> String? in
            guard let message = (views.views[key] as? MessagesView)?.messages[id] else {
                return nil
            }
            return (message.peers[id.peerId] as? TelegramChannel)?.title
        })
    }

    func testAPageThatRenamesTheChannelRefreshesItsUnchangedPost() {
        let post = StateSyncApi.channelPost(id: 10, channelId: self.channelId, date: self.baseDate)
        let id = self.postId(channel: self.channelId, id: 10)
        self.storePage(posts: [post], chats: [StateSyncApi.broadcastChannel(id: self.channelId, title: "Old")])

        let titles = self.observeRowTitle(id)
        titles.wait { $0.last == "Old" }

        // The same post again, its channel renamed.
        self.storePage(posts: [post], chats: [StateSyncApi.broadcastChannel(id: self.channelId, title: "New")])
        let seen = titles.wait { $0.last == "New" }
        XCTAssertEqual(seen.last, "New", "the row kept the channel's old title: \(seen)")
    }

    func testAnUnchangedPageWritesNoStoredPost() {
        let post = StateSyncApi.channelPost(id: 10, channelId: self.channelId, date: self.baseDate)
        let id = self.postId(channel: self.channelId, id: 10)
        let channel = StateSyncApi.broadcastChannel(id: self.channelId, title: "Same")
        self.storePage(posts: [post], chats: [channel])
        let before = self.fixture.message(id)?.stableVersion
        XCTAssertNotNil(before)

        self.storePage(posts: [post], chats: [channel])
        XCTAssertEqual(self.fixture.message(id)?.stableVersion, before, "an unchanged post of an unchanged channel was written again")
    }

    func testAnotherChannelsChangeLeavesThisChannelsPostUnwritten() {
        let post = StateSyncApi.channelPost(id: 10, channelId: self.channelId, date: self.baseDate)
        let otherPost = StateSyncApi.channelPost(id: 20, channelId: self.otherChannelId, date: self.baseDate)
        let id = self.postId(channel: self.channelId, id: 10)
        let otherId = self.postId(channel: self.otherChannelId, id: 20)
        let channel = StateSyncApi.broadcastChannel(id: self.channelId, title: "Same")
        self.storePage(posts: [post, otherPost], chats: [channel, StateSyncApi.broadcastChannel(id: self.otherChannelId, title: "Old")])
        let before = self.fixture.message(id)?.stableVersion
        let otherBefore = self.fixture.message(otherId)?.stableVersion

        self.storePage(posts: [post, otherPost], chats: [channel, StateSyncApi.broadcastChannel(id: self.otherChannelId, title: "New")])
        XCTAssertEqual(self.fixture.message(id)?.stableVersion, before, "a post whose channel did not change was written again")
        XCTAssertNotEqual(self.fixture.message(otherId)?.stableVersion, otherBefore, "the renamed channel's post was not written, so its row keeps the old title")
    }
}

/// NET-7 through `storeFeedMessages`: a feed-only channel the account has left gets the fixed non-member read state
/// before its posts are stored, so no `.Validate` is queued for it on every page. A joined channel keeps the old path.
final class FeedNonMemberReadStateStoreTests: StateSyncTestCase {
    private func storePage(posts: [Api.Message], chats: [Api.Chat]) {
        self.fixture.transaction { transaction -> Void in
            let _ = storeFeedMessages(transaction: transaction, accountPeerId: StateSyncFixture.accountPeerId, messages: posts, chats: chats, users: [])
        }
    }

    func testALeftChannelGetsTheNonMemberReadStateAndNoValidate() {
        let left: Int64 = 91
        let joined: Int64 = 92
        let leftId = StateSyncFixture.channelPeerId(left)
        let joinedId = StateSyncFixture.channelPeerId(joined)
        self.storePage(
            posts: [
                StateSyncApi.channelPost(id: 10, channelId: left, date: self.baseDate),
                StateSyncApi.channelPost(id: 11, channelId: joined, date: self.baseDate)
            ],
            chats: [
                StateSyncApi.broadcastChannel(id: left, left: true),
                StateSyncApi.broadcastChannel(id: joined)
            ]
        )
        let leftPending = self.fixture.transaction { $0.getIncomingReadStateSynchronizationOperation(leftId) } ?? nil
        XCTAssertNil(leftPending, "a feed-only channel the account left had a Validate queued")
        let leftState = self.fixture.combinedReadState(leftId)
        XCTAssertEqual(leftState?.states.first?.1, nonMemberChannelReadState)
        let joinedPending = self.fixture.transaction { $0.getIncomingReadStateSynchronizationOperation(joinedId) } ?? nil
        XCTAssertEqual(joinedPending, .Validate, "a joined channel keeps the server's read state path")
        XCTAssertNil(self.fixture.combinedReadState(joinedId))
    }
}

