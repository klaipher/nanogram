import Foundation

/// Whether the post rows a list is building right now load their avatar on the main thread. The list's own
/// pass (new content, a programmatic scroll) builds rows that are on screen at once, so they load
/// synchronously. A row a scroll builds is built ahead of the viewport, so it loads in the background rather
/// than inside the scroll frame. The list sets this around its passes; a row reads it when it is updated.
public final class NewsFeedRowLoading {
    public var isSynchronous = false
    /// Nanogram (owner decision 2026-12-02): whether the rows load their posts' media: the compact thumbnail (and its
    /// spoiler's blur), the expanded gallery's pictures and the chat bubble's automatic downloads. False while News is
    /// only loaded beside the selected tab, until it is first opened (`NewsPreload`); a row reads it when it is updated,
    /// and the list updates its loaded rows when it turns true (`NewsFeedListView.setLoadsMedia`).
    public var loadsMedia = true

    public init() {
    }
}
