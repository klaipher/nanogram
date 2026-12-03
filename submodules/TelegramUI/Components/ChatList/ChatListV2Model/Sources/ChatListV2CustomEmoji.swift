import Foundation

/// Custom emoji on the chat list (owner decision 2026-12-02): in a row's message preview, a row's folder tags and the
/// folder tabs they play this many loops, as emoji statuses do (`EmojiStatusComponent`'s `.count(2)`), then stop; a row
/// seen again (scrolled back, a folder switched back to, the screen shown again) plays them again. A looping one kept the
/// emoji renderer's 30 Hz tick (`DCTMultiAnimationRendererImpl`) running for as long as it was on screen. Set on the
/// pages' `ChatListNodeInteraction.customEmojiLoopCount` and the tabs' `HorizontalTabsComponent.titleEmojiLoopCount`;
/// the old screen, search results and every other host of the same rows keep looping (nil).
public enum ChatListV2CustomEmoji {
    public static let loopCount: Int = 2
}
