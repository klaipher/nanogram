import Foundation

/// A page's update that changes nothing on screen (`ChatListV2PageData`): read for the same window request, its rows equal
/// the last delivered update's one by one, and so do the rest of what the page applies. Such an update is dropped on the
/// page's queue instead of reaching the main thread, where it diffed every row, rebuilt the added-chats set, re-fed the
/// history preload, re-confirmed the visible counters and asked for the window again.
///
/// Every page's pipeline re-runs for anything in its inputs: typing in any chat of the location (not only the window's),
/// read marks and messages of chats outside the window that still re-emit the view, a page state change no row reads.
/// On a busy account most of those leave every row as it was, on the current page and both neighbours.
///
/// A class on the page's queue (the pipeline's `map`), like the animation history beside it.
public final class ChatListV2RepeatFilter<Request: Equatable, Row, Extras: Equatable> {
    private var last: (request: Request, rows: [Row], extras: Extras)?
    private let rowsEqual: (Row, Row) -> Bool

    public init(rowsEqual: @escaping (Row, Row) -> Bool) {
        self.rowsEqual = rowsEqual
    }

    /// True when the update repeats the last one let through, and is to be dropped; otherwise it becomes the last one.
    public func isRepeat(request: Request, rows: [Row], extras: Extras) -> Bool {
        if let last = self.last, last.request == request, last.extras == extras, last.rows.count == rows.count {
            var isEqual = true
            for index in 0 ..< rows.count {
                if !self.rowsEqual(last.rows[index], rows[index]) {
                    isEqual = false
                    break
                }
            }
            if isEqual {
                return true
            }
        }
        self.last = (request, rows, extras)
        return false
    }
}
