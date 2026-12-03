import Foundation

/// How the screen applies a folders update that keeps the selected folder (`ChatListV2Screen.setupFolders`).
public enum ChatListV2FoldersUpdateAnimation: Equatable {
    /// One pass, no animation.
    case immediate
    /// The 0.2 s animated pass (`.curve(duration: 0.2, curve: .easeInOut)`).
    case animated
}

/// The first folders, and an update that changes only the tabs' unread counts (a message or a read in a folder's chat),
/// apply at once; a change of the folders themselves (added, removed, renamed, moved, their filters, the limit) keeps the
/// animated pass. Owner decision CL-32 (2026-12-03): a count-only change re-rendered the whole screen with a 0.2 s
/// animation. `previousShape` is the folders shown with their counts left out (nil before the first folders), `shape` the
/// new ones the same way (`ChatListV2FolderState.shape`).
public func chatListV2FoldersUpdateAnimation<Shape: Equatable>(previousShape: Shape?, shape: Shape) -> ChatListV2FoldersUpdateAnimation {
    guard let previousShape else {
        return .immediate
    }
    return previousShape == shape ? .immediate : .animated
}
