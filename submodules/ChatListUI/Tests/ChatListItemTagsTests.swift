import XCTest
import TelegramCore
import AccountContext
@testable import ChatListUI

// The folder tags a row shows (`chatListItemTags`): coloured folders that include the row's chat, for a Premium account in
// a chat list. The folders' predicates are built once per mapping (`ChatListItemTagFolders`) and shared by its rows: each
// row used to build two peer sets per coloured folder, rows x folders x folder size on every update of every page.
final class ChatListItemTagsTests: XCTestCase {
    private let accountPeerId = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(1))

    private func userId(_ id: Int64) -> EnginePeer.Id {
        return EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(id))
    }

    private func user(_ id: EnginePeer.Id) -> EnginePeer {
        return EnginePeer(TelegramUser(id: id, accessHash: nil, firstName: "U", lastName: nil, username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil))
    }

    private func folder(id: Int32, color: PeerNameColor?, categories: ChatListFilterPeerCategories = [], include: [EnginePeer.Id] = [], pinned: [EnginePeer.Id] = []) -> ChatListFilter {
        var includePeers = ChatListFilterIncludePeers()
        for peerId in include {
            let _ = includePeers.addPeer(peerId)
        }
        for peerId in pinned.reversed() {
            let _ = includePeers.addPinnedPeer(peerId)
        }
        let data = ChatListFilterData(isShared: false, hasSharedLinks: false, categories: categories, excludeMuted: false, excludeRead: false, excludeArchived: false, includePeers: includePeers, excludePeers: [], color: color)
        return .filter(id: id, title: ChatFolderTitle(text: "F\(id)", entities: [], enableAnimations: false), emoticon: nil, data: data)
    }

    private func tags(_ folders: ChatListItemTagFolders, peer: EnginePeer?, isPremium: Bool = true, location: ChatListControllerLocation = .chatList(groupId: .root), isContact: Bool = false) -> [Int32] {
        return chatListItemTags(location: location, accountPeerId: self.accountPeerId, isPremium: isPremium, peer: peer, isUnread: false, isMuted: false, isContact: isContact, hasUnseenMentions: false, tagFolders: folders).map(\.id)
    }

    func testAColouredFolderThatIncludesTheChatTagsIt() {
        let folders = ChatListItemTagFolders(chatListFilters: [self.folder(id: 2, color: .red, include: [self.userId(5)])], accountPeerId: self.accountPeerId)
        XCTAssertEqual(self.tags(folders, peer: self.user(self.userId(5))), [2])
        XCTAssertEqual(self.tags(folders, peer: self.user(self.userId(6))), [])
    }

    func testAFolderWithoutAColourTagsNothing() {
        let folders = ChatListItemTagFolders(chatListFilters: [self.folder(id: 2, color: nil, include: [self.userId(5)])], accountPeerId: self.accountPeerId)
        XCTAssertEqual(self.tags(folders, peer: self.user(self.userId(5))), [])
    }

    func testAChatPinnedInAFolderIsTagged() {
        let folders = ChatListItemTagFolders(chatListFilters: [self.folder(id: 3, color: .blue, pinned: [self.userId(7)])], accountPeerId: self.accountPeerId)
        XCTAssertEqual(self.tags(folders, peer: self.user(self.userId(7))), [3])
    }

    func testACategoryFolderTagsItsChats() {
        let folders = ChatListItemTagFolders(chatListFilters: [self.folder(id: 4, color: .green, categories: [.contacts])], accountPeerId: self.accountPeerId)
        XCTAssertEqual(self.tags(folders, peer: self.user(self.userId(8)), isContact: true), [4])
        XCTAssertEqual(self.tags(folders, peer: self.user(self.userId(8)), isContact: false), [])
    }

    func testTagsKeepTheFoldersOrder() {
        let folders = ChatListItemTagFolders(chatListFilters: [
            self.folder(id: 9, color: .red, include: [self.userId(5)]),
            self.folder(id: 2, color: nil, include: [self.userId(5)]),
            self.folder(id: 4, color: .violet, include: [self.userId(5)])
        ], accountPeerId: self.accountPeerId)
        XCTAssertEqual(self.tags(folders, peer: self.user(self.userId(5))), [9, 4])
    }

    func testWithoutPremiumOrOutsideAChatListThereAreNoTags() {
        let folders = ChatListItemTagFolders(chatListFilters: [self.folder(id: 2, color: .red, include: [self.userId(5)])], accountPeerId: self.accountPeerId)
        XCTAssertEqual(self.tags(folders, peer: self.user(self.userId(5)), isPremium: false), [])
        XCTAssertEqual(self.tags(folders, peer: self.user(self.userId(5)), location: .forum(peerId: self.userId(5))), [])
        XCTAssertEqual(self.tags(folders, peer: nil), [])
        XCTAssertEqual(self.tags(ChatListItemTagFolders(chatListFilters: nil, accountPeerId: self.accountPeerId), peer: self.user(self.userId(5))), [])
    }

    func testThePredicatesAreBuiltOncePerMappingAndOnlyWhenARowNeedsThem() {
        let folders = ChatListItemTagFolders(chatListFilters: [
            self.folder(id: 2, color: .red, include: [self.userId(5)]),
            self.folder(id: 3, color: .blue, include: [self.userId(6)])
        ], accountPeerId: self.accountPeerId)
        // A non-Premium account never reads them.
        let _ = self.tags(folders, peer: self.user(self.userId(5)), isPremium: false)
        XCTAssertEqual(folders.buildCount, 0)
        for id in Int64(5) ... 40 {
            let _ = self.tags(folders, peer: self.user(self.userId(id)))
        }
        XCTAssertEqual(folders.buildCount, 1)
    }
}
