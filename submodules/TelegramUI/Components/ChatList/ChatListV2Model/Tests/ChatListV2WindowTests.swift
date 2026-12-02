import XCTest
import ChatListV2Model

final class ChatListV2WindowTests: XCTestCase {
    func test_window_nothingInTheMiddle() {
        XCTAssertNil(chatListV2WindowRequest(count: 160, hasLater: true, hasEarlier: true, loadedRange: 60...80, plannedRestIndex: nil))
    }

    func test_window_nearTopWithLater() {
        XCTAssertEqual(chatListV2WindowRequest(count: 160, hasLater: true, hasEarlier: false, loadedRange: 15...30, plannedRestIndex: nil), .around(displayIndex: 15))
    }

    func test_window_nearTopWithoutLaterIsFinal() {
        XCTAssertNil(chatListV2WindowRequest(count: 160, hasLater: false, hasEarlier: false, loadedRange: 0...12, plannedRestIndex: nil))
    }

    func test_window_nearBottomWithEarlier() {
        XCTAssertEqual(chatListV2WindowRequest(count: 50, hasLater: false, hasEarlier: true, loadedRange: 20...40, plannedRestIndex: nil), .around(displayIndex: 40))
    }

    func test_window_topWinsWhenBothApply() {
        XCTAssertEqual(chatListV2WindowRequest(count: 30, hasLater: true, hasEarlier: true, loadedRange: 5...25, plannedRestIndex: nil), .around(displayIndex: 5))
    }

    func test_window_requestsAtLaunchWhenPlannedRestIsPastTheEnd() {
        XCTAssertEqual(chatListV2WindowRequest(count: 160, hasLater: false, hasEarlier: true, loadedRange: 60...75, plannedRestIndex: 190), .around(displayIndex: 75))
        XCTAssertEqual(chatListV2WindowRequest(count: 160, hasLater: true, hasEarlier: false, loadedRange: 60...75, plannedRestIndex: -40), .around(displayIndex: 60))
    }

    func test_window_plannedRestPastAnEndWinsOverTheTopTiebreak() {
        // Near the top of an array with newer rows above, but a flight is heading past its bottom.
        XCTAssertEqual(chatListV2WindowRequest(count: 160, hasLater: true, hasEarlier: true, loadedRange: 10...25, plannedRestIndex: 200), .around(displayIndex: 25))
    }

    func test_window_values() {
        XCTAssertEqual(ChatListV2Window.initialCount, 50)
        // Postbox's limit on each side of the anchor (`ChatListViewState.halfLimit`): a moved window holds up to 160
        // rows, as the design (section 7) and the old screen's `chatListViewForLocation` default have it.
        XCTAssertEqual(ChatListV2Window.navigationCount, 80)
        XCTAssertEqual(ChatListV2Window.edgeThreshold, 20)
    }

    /// The edge distance. A window moved around a loaded end holds `navigationCount - 1` rows past it (Postbox counts
    /// the anchor on its older side). One request runs at a time and is centred on the loaded end when it goes out (as
    /// the flight launches, then as each window lands and the flight re-plans), so the window a flight runs on was
    /// asked for up to two loads ago: during two loads a fling crosses at most those 79 rows and the 600 pt preload
    /// band (5340 pt on the smallest rows) before it could reach the window's end. A fling of up to 20000 pt/s never
    /// reaches an end that is not the list's own, from the top (the first window, 50 rows) or from the middle of a long
    /// list, with loads twice as slow as measured (25-50 ms on the simulator, the iPhone Air and the Duo, 2026-11-23);
    /// nor does a fast-scroll streak (repeated flicks, `Deceleration`'s `vScale`, which multiplies the whole flight) at
    /// 40000 pt/s with loads as slow as the slowest measured.
    func test_window_aFlingNeverReachesAMovedWindowsEnd() {
        for startRow in [0, 5000] {
            for velocity in [3000.0, 8000.0, 12000.0, 20000.0] {
                let result = ChatListV2WindowFling(startRow: startRow, velocity: velocity, loadLatency: 0.1).run()
                XCTAssertFalse(result.reachedAnEnd, "from row \(startRow) at \(velocity) pt/s: reached a window's end at row \(result.endRow)")
                if velocity >= 20000.0 {
                    // 9990 pt, 166 rows: past any window it starts on.
                    XCTAssertGreaterThan(result.requests, 1, "the window did not follow the flight")
                }
            }
        }
        for velocity in [20000.0, 40000.0] {
            let result = ChatListV2WindowFling(startRow: 5000, velocity: velocity, loadLatency: 0.05).run()
            XCTAssertFalse(result.reachedAnEnd, "a streak at \(velocity) pt/s: reached a window's end at row \(result.endRow)")
        }
        // Windows later than two loads' worth of the rows they hold past the loaded end are reached: the simulation sees it.
        XCTAssertTrue(ChatListV2WindowFling(startRow: 5000, velocity: 20000.0, loadLatency: 0.2).run().reachedAnEnd)
    }

    /// A moved window does not move again at rest: the loaded rows (the viewport and the preload band, at most about 50
    /// rows on an iPad's tallest list of the smallest rows) stay more than `edgeThreshold` rows from both of its ends.
    func test_window_aMovedWindowDoesNotMoveAgainAtRest() {
        let halfLimit = ChatListV2Window.navigationCount
        for loadedCount in [10, 30, 50] {
            // Moved down: the window around the loaded range's last row, the anchor at display index `halfLimit`.
            let downRange = (halfLimit - loadedCount + 1) ... halfLimit
            XCTAssertNil(chatListV2WindowRequest(count: halfLimit * 2, hasLater: true, hasEarlier: true, loadedRange: downRange, plannedRestIndex: nil), "\(loadedCount) rows, moved down")
            // Moved up: the window around the loaded range's first row.
            let upRange = halfLimit ... (halfLimit + loadedCount - 1)
            XCTAssertNil(chatListV2WindowRequest(count: halfLimit * 2, hasLater: true, hasEarlier: true, loadedRange: upRange, plannedRestIndex: nil), "\(loadedCount) rows, moved up")
        }
    }
}

/// A downward fling over a long list (display order, 0 at the top), with the page's two request paths
/// (`ChatListV2PageView.updateWindow`): the loaded rows on each change, and the flight's planned rest at its launch and
/// at each re-plan on a window's arrival. A request waits `loadLatency`, one at a time (`isRequestPending`); the window
/// it brings is Postbox's around the requested row: `navigationCount` rows on each side of it, the row itself on the
/// older side (`ChatListViewState.halfLimit`). The flight decelerates at UIScrollView's normal rate (0.998 per ms) from
/// `velocity`, its speed on screen (a streak's multiplier included). `reachedAnEnd`: the viewport reached the end of a
/// window that has rows past it, where CoreList bounces until the next window lands.
private struct ChatListV2WindowFling {
    /// 0: the list at its top on its first window (`initialCount`); otherwise at rest on this row, on Postbox's window
    /// around it.
    var startRow: Int
    var velocity: Double
    var loadLatency: Double
    // The smallest rows (the smallest text size), a phone's list, `ChatListV2ScreenComponent.rootPreloadMargin`.
    var rowHeight: Double = 60.0
    var viewportHeight: Double = 800.0
    var preloadMargin: Double = 600.0
    var totalRows: Int = 20000

    struct Result {
        var reachedAnEnd: Bool
        var endRow: Int
        var requests: Int
    }

    func run() -> Result {
        let decay = -1000.0 * log(0.998)
        let halfLimit = ChatListV2Window.navigationCount
        // The first window (`ChatListNodeLocation.initial`) at the top, or the window around the row the list rests on.
        var window = self.startRow == 0 ? 0 ..< min(self.totalRows, ChatListV2Window.initialCount) : max(0, self.startRow - halfLimit) ..< min(self.totalRows, self.startRow + halfLimit)
        let startOffset = Double(self.startRow) * self.rowHeight
        var pending: (anchor: Int, arrival: Double)?
        var requests = 0
        var lastLoaded: ClosedRange<Int>?

        func offset(at time: Double) -> Double {
            return startOffset + self.velocity / decay * (1.0 - exp(-decay * time))
        }
        func loadedRange(offset: Double) -> ClosedRange<Int> {
            let top = max(window.lowerBound, Int(floor((offset - self.preloadMargin) / self.rowHeight)))
            let bottom = min(window.upperBound - 1, Int(floor((offset + self.viewportHeight + self.preloadMargin) / self.rowHeight)))
            return (top - window.lowerBound) ... (max(top, bottom) - window.lowerBound)
        }
        func plannedRestIndex(offset: Double, loaded: ClosedRange<Int>) -> Int {
            // The engine bakes the flight against the window's end; the row at the viewport's bottom moved by the travel.
            let maxOffset = Double(window.upperBound) * self.rowHeight - self.viewportHeight
            let rest = min(startOffset + self.velocity / decay, maxOffset)
            let edgeRow = Int(floor((offset + self.viewportHeight) / self.rowHeight)) - window.lowerBound
            return min(max(edgeRow, loaded.lowerBound), loaded.upperBound) + Int(((rest - offset) / self.rowHeight).rounded())
        }
        func update(time: Double, offset: Double, plannedRest: Int?) {
            guard pending == nil else {
                return
            }
            let loaded = loadedRange(offset: offset)
            if let request = chatListV2WindowRequest(count: window.count, hasLater: window.lowerBound > 0, hasEarlier: window.upperBound < self.totalRows, loadedRange: loaded, plannedRestIndex: plannedRest) {
                switch request {
                case let .around(displayIndex):
                    pending = (window.lowerBound + displayIndex, time + self.loadLatency)
                    requests += 1
                }
            }
        }

        let step = 1.0 / 120.0
        var time = 0.0
        update(time: 0.0, offset: startOffset, plannedRest: plannedRestIndex(offset: startOffset, loaded: loadedRange(offset: startOffset)))
        while time < 30.0 {
            time += step
            let current = offset(at: time)
            if let request = pending, time >= request.arrival {
                pending = nil
                window = max(0, request.anchor - halfLimit) ..< min(self.totalRows, request.anchor + halfLimit)
                // The flight re-bakes on the new edges and reports itself (`onFlightChanged`).
                update(time: time, offset: current, plannedRest: plannedRestIndex(offset: current, loaded: loadedRange(offset: current)))
            }
            if window.upperBound < self.totalRows && current + self.viewportHeight >= Double(window.upperBound) * self.rowHeight {
                return Result(reachedAnEnd: true, endRow: window.upperBound, requests: requests)
            }
            let loaded = loadedRange(offset: current)
            if loaded != lastLoaded {
                lastLoaded = loaded
                update(time: time, offset: current, plannedRest: nil)
            }
            if self.velocity * exp(-decay * time) < 1.0 {
                break
            }
        }
        return Result(reachedAnEnd: false, endRow: window.upperBound, requests: requests)
    }
}
