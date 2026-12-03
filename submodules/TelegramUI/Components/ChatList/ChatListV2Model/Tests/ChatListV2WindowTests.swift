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

    /// A flight heading past an end moves the window ahead of it, not around the loaded end: the new window starts
    /// `edgeThreshold + 1 + leadSlack` rows above the loaded rows' first row (moving down; ends that far below their last
    /// moving up). Postbox's window holds `navigationCount` rows above its point and the point with `navigationCount - 1`
    /// below.
    func test_window_requestsAtLaunchWhenPlannedRestIsPastTheEnd() {
        // Down: 60 + 80 - 24. Up: 75 - 79 + 24.
        XCTAssertEqual(chatListV2WindowRequest(count: 160, hasLater: false, hasEarlier: true, loadedRange: 60...75, plannedRestIndex: 190), .around(displayIndex: 116))
        XCTAssertEqual(chatListV2WindowRequest(count: 160, hasLater: true, hasEarlier: false, loadedRange: 60...75, plannedRestIndex: -40), .around(displayIndex: 20))
    }

    /// The lead stays within the array (the point must be one of its chats) and never falls behind the loaded end.
    func test_window_aFlightsLeadStaysInTheArrayAndPastTheLoadedEnd() {
        // The array ends first: its last row.
        XCTAssertEqual(chatListV2WindowRequest(count: 100, hasLater: false, hasEarlier: true, loadedRange: 60...75, plannedRestIndex: 130), .around(displayIndex: 99))
        XCTAssertEqual(chatListV2WindowRequest(count: 100, hasLater: true, hasEarlier: false, loadedRange: 10...30, plannedRestIndex: -40), .around(displayIndex: 0))
        // Windows read with fewer rows per side (`TG_CHATLIST_WINDOW_COUNT`) lead less, down to the loaded end.
        XCTAssertEqual(chatListV2WindowRequest(count: 60, hasLater: false, hasEarlier: true, loadedRange: 20...35, plannedRestIndex: 70, navigationCount: 30), .around(displayIndex: 35))
        XCTAssertEqual(chatListV2WindowRequest(count: 60, hasLater: true, hasEarlier: false, loadedRange: 20...35, plannedRestIndex: -10, navigationCount: 30), .around(displayIndex: 20))
        XCTAssertEqual(chatListV2WindowRequest(count: 160, hasLater: false, hasEarlier: true, loadedRange: 60...75, plannedRestIndex: 190, navigationCount: 40), .around(displayIndex: 76))
    }

    func test_window_plannedRestPastAnEndWinsOverTheTopTiebreak() {
        // Near the top of an array with newer rows above, but a flight is heading past its bottom.
        XCTAssertEqual(chatListV2WindowRequest(count: 160, hasLater: true, hasEarlier: true, loadedRange: 10...25, plannedRestIndex: 200), .around(displayIndex: 66))
    }

    /// The window a flight's lead brings does not move back: the loaded rows sit more than `edgeThreshold` rows from
    /// its ends, also when the point is a few rows off (`leadSlack`: `chatListV2NearestChatIndex` steps past a row that
    /// is not a chat), so neither the loaded-rows path nor a re-plan that no longer passes the end asks for another.
    func test_window_aWindowMovedAheadOfAFlightDoesNotMoveBack() {
        let halfLimit = ChatListV2Window.navigationCount
        let count = halfLimit * 2
        for loadedCount in [10, 30, 50] {
            for lowerBound in 0 ... (count - loadedCount) {
                let loaded = lowerBound ... (lowerBound + loadedCount - 1)
                for (plannedRest, direction) in [(count + 100, "down"), (-100, "up")] {
                    guard let request = chatListV2WindowRequest(count: count, hasLater: true, hasEarlier: true, loadedRange: loaded, plannedRestIndex: plannedRest) else {
                        XCTFail("\(direction) from \(loaded): no request")
                        continue
                    }
                    guard case let .around(anchor) = request else {
                        continue
                    }
                    for shift in -ChatListV2Window.leadSlack ... ChatListV2Window.leadSlack {
                        // Postbox's window around the chat found: `halfLimit` newer rows above it, it and older ones below.
                        let windowStart = anchor + shift - halfLimit
                        let moved = (loaded.lowerBound - windowStart) ... (loaded.upperBound - windowStart)
                        XCTAssertGreaterThan(moved.lowerBound, ChatListV2Window.edgeThreshold, "\(direction) from \(loaded), point \(anchor)\(shift)")
                        XCTAssertLessThan(moved.upperBound, count - 1 - ChatListV2Window.edgeThreshold, "\(direction) from \(loaded), point \(anchor)\(shift)")
                        XCTAssertNil(chatListV2WindowRequest(count: count, hasLater: true, hasEarlier: true, loadedRange: moved, plannedRestIndex: nil), "\(direction) from \(loaded), point \(anchor)\(shift)")
                    }
                }
            }
        }
    }

    func test_window_values() {
        XCTAssertEqual(ChatListV2Window.initialCount, 50)
        // Postbox's limit on each side of the anchor (`ChatListViewState.halfLimit`): a moved window holds up to 160
        // rows, as the design (section 7) and the old screen's `chatListViewForLocation` default have it.
        XCTAssertEqual(ChatListV2Window.navigationCount, 80)
        XCTAssertEqual(ChatListV2Window.edgeThreshold, 20)
        XCTAssertEqual(ChatListV2Window.leadSlack, 3)
    }

    /// The edge distance. One request runs at a time and goes out from the rows loaded then (as the flight launches,
    /// then as each window lands and the flight re-plans), so the window a flight runs on was asked for up to two loads
    /// ago. Moved ahead of the flight, it starts `edgeThreshold + 1 + leadSlack` rows before the loaded rows and holds
    /// the rest of its `2 * navigationCount` rows past them (moved around the loaded end, it held only
    /// `navigationCount - 1` past that end). A fling of up to 20000 pt/s never reaches an end that is not the list's
    /// own, down from the top (the first window, 50 rows) or either way from the middle of a long list, with loads twice
    /// as slow as measured (25-50 ms on the simulator, the iPhone Air and the Duo, 2026-11-23). Nor does a fast-scroll
    /// streak (repeated flicks: `ReleaseDecision`'s multiplier, 1.9, 3.25, 5.05, 7.3, 10, 13.15, then 16 from the
    /// fourth fast flick on, which `Deceleration`'s `vScale` applies to the whole flight): 60000 pt/s (the seventh
    /// flick at about 8000 pt/s) with loads as slow as the slowest measured, 80000 pt/s (the eighth) at 35 ms and
    /// 120000 pt/s (the cap at 7500 pt/s) at 25 ms.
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
        for velocity in [-3000.0, -8000.0, -12000.0, -20000.0] {
            let result = ChatListV2WindowFling(startRow: 5000, velocity: velocity, loadLatency: 0.1).run()
            XCTAssertFalse(result.reachedAnEnd, "up at \(-velocity) pt/s: reached a window's end at row \(result.endRow)")
        }
        for (speed, loadLatency) in [(20000.0, 0.05), (40000.0, 0.05), (60000.0, 0.05), (80000.0, 0.035), (120000.0, 0.025)] {
            for velocity in [speed, -speed] {
                let result = ChatListV2WindowFling(startRow: 5000, velocity: velocity, loadLatency: loadLatency).run()
                XCTAssertFalse(result.reachedAnEnd, "a streak at \(velocity) pt/s, \(loadLatency) s loads: reached a window's end at row \(result.endRow)")
            }
        }
        // The limit, which the simulation sees: windows later than two loads' worth of the rows they hold past the
        // loaded rows are reached. A fling at 20000 pt/s with 0.3 s loads; a streak of 80000 pt/s (the eighth flick at
        // 8000 pt/s) with 50 ms loads, the slowest measured (160 rows per side, until 2026-12-02, held it).
        XCTAssertTrue(ChatListV2WindowFling(startRow: 5000, velocity: 20000.0, loadLatency: 0.3).run().reachedAnEnd)
        XCTAssertTrue(ChatListV2WindowFling(startRow: 5000, velocity: 80000.0, loadLatency: 0.05).run().reachedAnEnd)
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

/// A fling over a long list (display order, 0 at the top; down for a positive `velocity`, up for a negative one), with
/// the page's two request paths (`ChatListV2PageView.updateWindow`): the loaded rows on each change, and the flight's
/// planned rest at its launch and at each re-plan on a window's arrival. A request waits `loadLatency`, one at a time
/// (`isRequestPending`); the window it brings is Postbox's around the requested row: `navigationCount` rows on each
/// side of it, the row itself on the older side (`ChatListViewState.halfLimit`). The flight decelerates at
/// UIScrollView's normal rate (0.998 per ms) from `velocity`, its speed on screen (a streak's multiplier included).
/// `reachedAnEnd`: the viewport reached the end of a window that has rows past it, where CoreList bounces until the
/// next window lands.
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
            // The engine bakes the flight against the window's end; the row at the viewport's edge in the flight's
            // direction moved by the travel.
            let rest: Double
            let edgeRow: Int
            if self.velocity > 0.0 {
                rest = min(startOffset + self.velocity / decay, Double(window.upperBound) * self.rowHeight - self.viewportHeight)
                edgeRow = Int(floor((offset + self.viewportHeight) / self.rowHeight)) - window.lowerBound
            } else {
                rest = max(startOffset + self.velocity / decay, Double(window.lowerBound) * self.rowHeight)
                edgeRow = Int(floor(offset / self.rowHeight)) - window.lowerBound
            }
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
            if self.velocity > 0.0 && window.upperBound < self.totalRows && current + self.viewportHeight >= Double(window.upperBound) * self.rowHeight {
                return Result(reachedAnEnd: true, endRow: window.upperBound, requests: requests)
            }
            if self.velocity < 0.0 && window.lowerBound > 0 && current <= Double(window.lowerBound) * self.rowHeight {
                return Result(reachedAnEnd: true, endRow: window.lowerBound, requests: requests)
            }
            let loaded = loadedRange(offset: current)
            if loaded != lastLoaded {
                lastLoaded = loaded
                update(time: time, offset: current, plannedRest: nil)
            }
            if abs(self.velocity) * exp(-decay * time) < 1.0 {
                break
            }
        }
        return Result(reachedAnEnd: false, endRow: window.upperBound, requests: requests)
    }
}
