import Foundation

/// What the header reads of the current page's state (`ChatListV2HeaderModel`): Edit or Done, and the selection the
/// title counts ("2 Chats", "2 Topics"). The header follows this, not the page's whole `ChatListNodeState`: that state
/// also carries typing in every chat, the revealed row, the hidden row's reveal and pending removals, none of which the
/// header draws, and each of their changes re-rendered the whole screen (the header, every page's pass, the toolbar)
/// with an animated transition, and scheduled a story-tooltip check a second later. Typing alone changes that state
/// several times a minute on a busy account.
public struct ChatListV2HeaderPageState<ChatId: Hashable, ThreadId: Hashable>: Equatable {
    public var editing: Bool
    public var selectedChats: Set<ChatId>
    public var selectedThreads: Set<ThreadId>

    public init(editing: Bool, selectedChats: Set<ChatId>, selectedThreads: Set<ThreadId>) {
        self.editing = editing
        self.selectedChats = selectedChats
        self.selectedThreads = selectedThreads
    }
}

/// A one-time tip whose "already shown" lives in a stored notice (the stories tooltip, `maybeDisplayStoryTooltip`): at
/// most one read of the notice at a time, and none once it says the tip was shown or this screen showed it. Every header
/// update and every stories update asked again, and each ask opened a live notice view that nothing closed (the read
/// had no `take(1)`), so a user who had seen the tip leaked one account-manager view per typing change, network-state
/// change or stories update, each replayed on every later notice write.
public struct ChatListV2TipCheck {
    public private(set) var isReading = false
    public private(set) var isSettled = false

    public init() {
    }

    /// Whether the tip may still be shown: callers skip scheduling a check otherwise.
    public var needsCheck: Bool {
        return !self.isSettled
    }

    /// True when a read of the notice should start now.
    public mutating func begin() -> Bool {
        if self.isReading || self.isSettled {
            return false
        }
        self.isReading = true
        return true
    }

    /// The read answered: shown before, or not (then a later check may show it, when the strip and its anchor allow).
    public mutating func finish(alreadyShown: Bool) {
        self.isReading = false
        if alreadyShown {
            self.isSettled = true
        }
    }

    /// The tip is shown now.
    public mutating func didShow() {
        self.isReading = false
        self.isSettled = true
    }
}
