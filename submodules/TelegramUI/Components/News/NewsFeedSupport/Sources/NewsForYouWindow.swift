import Foundation
import CoreGraphics
import TelegramCore

/// Nanogram (owner decision 2026-12-02, B1): For you's list shows a window of the feed
/// (`ForYouFeedContext.State.items`); the posts above it are references only (`itemsAbove`). These helpers read the
/// list's rows as if those posts stood above them, unloaded.

/// The keys (`newsPostIdentity`) of the posts above the window, in feed order.
public func newsForYouPostKeysAbove(_ itemsAbove: [EngineForYouItem]) -> [AnyHashable] {
    var keys: [AnyHashable] = []
    for item in itemsAbove {
        if case let .post(entry) = item {
            keys.append(newsPostIdentity(entry))
        }
    }
    return keys
}

/// The list's row identities and loaded row frames with the posts above the window put before them: the rows'
/// indices move down by their count. The New posts pill then counts a post waiting above the window as above the
/// screen, and the list's first row is no longer the feed's top (`NewsForYouNewPosts.noteVisible`).
public func newsForYouRowsWithItemsAbove(keysAbove: [AnyHashable], identities: [AnyHashable], rows: [(index: Int, frame: CGRect)]) -> (identities: [AnyHashable], rows: [(index: Int, frame: CGRect)]) {
    if keysAbove.isEmpty {
        return (identities, rows)
    }
    let offset = keysAbove.count
    return (keysAbove + identities, rows.map { (index: $0.index + offset, frame: $0.frame) })
}

/// The reading position: the topmost row on screen (one cut by the top edge counts, as the pill's count reads), as
/// its index in `rows`' terms; nil with no row on screen.
public func newsTopmostVisibleRowIndex(rows: [(index: Int, frame: CGRect)], viewport: CGRect) -> Int? {
    var result: Int?
    for row in rows where row.frame.maxY > viewport.minY + 1.0 && row.frame.minY < viewport.maxY - 1.0 {
        if let current = result, current <= row.index {
            continue
        }
        result = row.index
    }
    return result
}
