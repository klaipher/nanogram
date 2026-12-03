import Foundation

/// The Postbox window the list shows (design section 7, "Sliding windows"). CoreList's ends are the ends of the item
/// array it is given, so the window moves before the user can reach an end that is not the list's real one.
public enum ChatListV2Window {
    /// Rows in the first window (`ChatListNodeLocation.initial`).
    public static let initialCount: Int = 50
    /// Rows on each side of the point a window is read around (`chatListViewForLocation(navigationCount:)`, Postbox's
    /// `ChatListViewState.halfLimit`, the point itself on the older side): a moved window holds up to twice this, 160
    /// rows, as the design (section 7) and the old screen have it (owner decision 2026-12-02; it was 160 per side, 320
    /// rows). One request runs at a time and goes out from the rows loaded then, so the window a flight runs on was asked
    /// for up to two loads ago; a flight's window is therefore moved ahead of it (`chatListV2WindowRequest`): it starts
    /// 24 rows before the loaded rows and holds about 100 past their end on a phone (79 when moved around that end). A
    /// fling reaches a window's end only if it crosses those rows within two loads: on the smallest rows, loads of about
    /// 0.26 s at 20000 pt/s, 70 ms for a 60000 pt/s fast-scroll streak (160 per side held about 1 s and 105 ms); measured
    /// loads take 25-50 ms (`ChatListV2WindowTests`, the edge distance).
    public static let navigationCount: Int = 80
    /// Loaded rows within this many of an array end that has more beyond it move the window.
    public static let edgeThreshold: Int = 20
    /// Rows beyond `edgeThreshold` a window moved ahead of a flight keeps between its start and the loaded rows: its
    /// point is the nearest chat to the asked row (`chatListV2NearestChatIndex`), a row or two off when that row is not
    /// a chat, and a window that lands with the loaded rows inside its threshold would move back at once.
    public static let leadSlack: Int = 3
}

public enum ChatListV2WindowRequest: Equatable {
    /// A window around the row at this display index (0 = top).
    case around(displayIndex: Int)
}

/// The window to load next, or nil. Indices are display order, 0 at the top; `hasLater` means rows above the array
/// (newer), `hasEarlier` rows below it (older). `plannedRestIndex` is where a flight will come to rest, possibly past
/// either end of the array, so the window moves as the flight launches rather than when it arrives. `navigationCount`:
/// the rows on each side of a moved window's point, as the page reads them.
public func chatListV2WindowRequest(count: Int, hasLater: Bool, hasEarlier: Bool, loadedRange: ClosedRange<Int>, plannedRestIndex: Int?, navigationCount: Int = ChatListV2Window.navigationCount) -> ChatListV2WindowRequest? {
    let threshold = ChatListV2Window.edgeThreshold
    let bottomLine = count - 1 - threshold
    // A flight heading past an end that has more beyond it decides the direction: the window follows the flight, and
    // goes ahead of it. Postbox's window holds `navigationCount` rows above its point and the point with
    // `navigationCount - 1` below. The point is put so that the new window starts `margin` rows above the loaded rows'
    // first row (moving down; ends `margin` rows below their last, moving up): inside it by more than `edgeThreshold`,
    // so it does not move back as it lands, and the rest of it ahead of the flight. Never behind the loaded end, and a
    // row of the array.
    let margin = threshold + 1 + ChatListV2Window.leadSlack
    if let plannedRestIndex {
        if hasEarlier && plannedRestIndex >= bottomLine {
            let ahead = min(count - 1, loadedRange.lowerBound + navigationCount - margin)
            return .around(displayIndex: max(loadedRange.upperBound, ahead))
        }
        if hasLater && plannedRestIndex <= threshold {
            let ahead = max(0, loadedRange.upperBound - (navigationCount - 1) + margin)
            return .around(displayIndex: min(loadedRange.lowerBound, ahead))
        }
    }
    if hasLater {
        if loadedRange.lowerBound <= threshold {
            return .around(displayIndex: loadedRange.lowerBound)
        }
    }
    if hasEarlier {
        if loadedRange.upperBound >= bottomLine {
            return .around(displayIndex: loadedRange.upperBound)
        }
    }
    return nil
}
