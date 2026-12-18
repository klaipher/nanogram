import XCTest
@testable import Display

/// The gate that gives a `.fps(n)` request of the shared display link its refreshes, on real refresh target times.
final class DisplayLinkRateGateTests: XCTestCase {
    /// The refreshes (their index) a request of `fps` takes on a panel of `panelRate` Hz for `seconds`, refreshes in `missed`
    /// not delivered.
    private func firedRefreshes(fps: Double, panelRate: Double, seconds: Double, missed: Set<Int> = []) -> [Int] {
        var gate = DisplayLinkRateGate()
        var fired: [Int] = []
        let count = Int(seconds * panelRate)
        for n in 0 ..< count where !missed.contains(n) {
            // Exact refresh times with a little rounding noise, as target timestamps have.
            let noise = (n % 3 == 0 ? 1.0 : -1.0) * 0.00002
            if gate.shouldFire(at: 1000.0 + Double(n) / panelRate + noise, interval: 1.0 / fps) {
                fired.append(n)
            }
        }
        return fired
    }

    func testEveryDividingPanelRateFiresOnItsGrid() {
        for (fps, panel, step) in [(30.0, 60.0, 2), (30.0, 120.0, 4), (60.0, 120.0, 2), (20.0, 60.0, 3), (60.0, 60.0, 1), (30.0, 30.0, 1)] {
            let fired = self.firedRefreshes(fps: fps, panelRate: panel, seconds: 10.0)
            XCTAssertEqual(fired.count, Int(10.0 * fps), "\(fps) fps on \(panel) Hz")
            for (i, n) in fired.enumerated() {
                XCTAssertEqual(n, i * step, "\(fps) fps on \(panel) Hz: refresh \(i)")
            }
        }
    }

    func testAPanelThatIsNotAMultipleStillGivesTheRequestedRateOnAverage() {
        // 30 fps on a 48 Hz panel: the old gate waited for 2 refreshes (24 fps); the real rate is 30 on average.
        for (fps, panel) in [(60.0, 80.0), (30.0, 40.0), (30.0, 48.0), (24.0, 80.0), (20.0, 48.0), (30.0, 80.0)] {
            let fired = self.firedRefreshes(fps: fps, panelRate: panel, seconds: 10.0)
            XCTAssertEqual(Double(fired.count), 10.0 * fps, accuracy: 2.0, "\(fps) fps on \(panel) Hz")
        }
    }

    func testAMissedRefreshDelaysOneFireAndThenTheGridIsKept() {
        // 30 fps on 60 Hz, the refresh 40 (a fire) never arrives: the request fires on refresh 41, and the one after that on 42's
        // grid again (44, 46, ...), as the old gate shifted every later fire by one refresh.
        let fired = self.firedRefreshes(fps: 30.0, panelRate: 60.0, seconds: 2.0, missed: [40])
        XCTAssertTrue(fired.contains(38))
        XCTAssertFalse(fired.contains(40))
        XCTAssertTrue(fired.contains(41), "fires late once")
        XCTAssertTrue(fired.contains(42), "back on the grid at once: the late fire did not move it")
        XCTAssertEqual(fired.filter { $0 >= 44 && $0 < 120 }.filter { $0 % 2 == 0 }.count, 38)
        XCTAssertEqual(fired.filter { $0 >= 44 && $0 < 120 }.filter { $0 % 2 == 1 }.count, 0)
    }

    func testALongPauseStartsOverInsteadOfFiringOnEveryRefresh() {
        var gate = DisplayLinkRateGate()
        XCTAssertTrue(gate.shouldFire(at: 10.0, interval: 1.0 / 30.0))
        // Paused for 5 s: the first refresh after fires, the next one (16.7 ms later) does not.
        XCTAssertTrue(gate.shouldFire(at: 15.0, interval: 1.0 / 30.0))
        XCTAssertFalse(gate.shouldFire(at: 15.0 + 1.0 / 60.0, interval: 1.0 / 30.0))
        XCTAssertTrue(gate.shouldFire(at: 15.0 + 2.0 / 60.0, interval: 1.0 / 30.0))
    }
}
