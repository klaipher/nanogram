import Foundation

/// How the screen applies a folders update that keeps the selected folder (`ChatListV2Screen.setupFolders`).
public enum ChatListV2FoldersUpdateAnimation: Equatable {
    /// One pass, no animation.
    case immediate
    /// The 0.2 s animated pass (`.curve(duration: 0.2, curve: .easeInOut)`).
    case animated
}

/// A folder tab as a folders update compares it: its id and title. It has no place for the tab's unread count, so a
/// count-only update gives the same tab (CL-32). `Title` is the folder's title (`ChatFolderTitle` on the screen).
public enum ChatListV2FolderTabShape<Title: Equatable>: Equatable {
    case all
    case filter(id: Int32, title: Title)
}

/// The root's folders with their unread counts left out (`ChatListV2FolderState.shape`): the pages in order, the folders'
/// definitions (`Filter` is `ChatListFilter` on the screen), the tabs and a non-premium account's folder limit.
public struct ChatListV2FoldersShape<Filter: Equatable, Title: Equatable>: Equatable {
    public let order: [ChatListV2FolderId]
    public let filters: [Int32: Filter]
    public let tabs: [ChatListV2FolderTabShape<Title>]
    public let limit: Int32?

    public init(order: [ChatListV2FolderId], filters: [Int32: Filter], tabs: [ChatListV2FolderTabShape<Title>], limit: Int32?) {
        self.order = order
        self.filters = filters
        self.tabs = tabs
        self.limit = limit
    }
}

/// The first folders, and an update that changes only the tabs' unread counts (a message or a read in a folder's chat),
/// apply at once; a change of the folders themselves (added, removed, renamed, moved, their filters, the limit) keeps the
/// animated pass. Owner decision CL-32 (2026-12-03): a count-only change re-rendered the whole screen with a 0.2 s
/// animation. `previousShape` is the folders shown (nil before the first folders), `shape` the new ones.
public func chatListV2FoldersUpdateAnimation<Filter, Title>(previousShape: ChatListV2FoldersShape<Filter, Title>?, shape: ChatListV2FoldersShape<Filter, Title>) -> ChatListV2FoldersUpdateAnimation {
    guard let previousShape else {
        return .immediate
    }
    return previousShape == shape ? .immediate : .animated
}
