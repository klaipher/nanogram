import XCTest
@testable import CoreList
@testable import MediaGrid

/// A flick that starts on the profile header is handed to the Media tab's grid (`MediaGridView.transferVelocity`, from
/// `PeerInfoMediaGridPaneNode`). Upstream's coast adds a fixed step on every display-link tick, so on a 120 Hz screen it
/// ran twice as fast and twice as far as at 60 Hz. The step is now scaled to the tick's length (Nanogram bddf28dbe,
/// first made for SparseItemGrid's copy of this coast; same formula as Display's `listViewTransferVelocityStep`).
final class MediaGridCoastTests: XCTestCase {
    private var time: CFTimeInterval = 0.0

    private func makeView(count: Int = 100_000) -> MediaGridView {
        let dataSource = TestDataSource(count: count)
        let view = MediaGridView(dataSource: dataSource, cellFactory: {
            return MediaGridCellLayer()
        })
        view.motionClock = { [weak self] in
            return self?.time ?? 0.0
        }
        view.scaleOverride = 3.0
        view.frame = CGRect(x: 0.0, y: 0.0, width: 390.0, height: 844.0)
        view.layoutIfNeeded()
        view._testAllowsWindowlessScrollAnimation = true
        return view
    }

    /// Runs one handed-over coast at `rate` Hz the way the display link drives it.
    private func coast(velocity: CGFloat, rate: Double) -> (distance: CGFloat, ticks: Int, duration: Double) {
        self.time = 0.0
        let view = self.makeView()
        let start = view.contentOffset
        view.transferVelocity(velocity)
        var ticks = 0
        while view.isAnimatingScroll && self.time < 10.0 {
            self.time += 1.0 / rate
            view._testStepTransferredVelocity()
            ticks += 1
        }
        return (view.contentOffset - start, ticks, self.time)
    }

    func testCoastTravelsTheSameDistanceAt60And120Hz() {
        for velocity: CGFloat in [0.4, 1.0, 2.5, 6.0] {
            let at60 = self.coast(velocity: velocity, rate: 60.0)
            let at120 = self.coast(velocity: velocity, rate: 120.0)
            XCTAssertGreaterThan(at60.distance, 0.0, "velocity \(velocity)")
            XCTAssertEqual(at120.distance, at60.distance, accuracy: at60.distance * 0.03, "velocity \(velocity)")
            XCTAssertEqual(at120.duration, at60.duration, accuracy: 1.0 / 60.0 + 1e-9, "velocity \(velocity)")
            // At 120 Hz the grid gets a new position on every frame, not every other one.
            XCTAssertGreaterThanOrEqual(at120.ticks, at60.ticks * 2 - 2, "velocity \(velocity)")
        }
    }

    func testAt60HzTheCoastMatchesUpstreamsPerFrameSteps() {
        // Upstream adds `velocity * 15 * 0.998^(1000 t)` to the offset on every tick; at 60 Hz that is unchanged.
        self.time = 0.0
        let view = self.makeView()
        let start = view.contentOffset
        let velocity: CGFloat = 1.7
        view.transferVelocity(velocity)
        var expected: CGFloat = 0.0
        for frame in 1 ... 30 {
            self.time = Double(frame) / 60.0
            view._testStepTransferredVelocity()
            expected += velocity * 15.0 * CGFloat(pow(0.998, 1000.0 * self.time))
        }
        XCTAssertEqual(view.contentOffset - start, expected, accuracy: 1e-6)
    }

    func testAStalledFrameDoesNotJump() {
        let normal = mediaGridTransferVelocityStep(velocity: 1.0, elapsed: 0.1, sincePreviousTick: 1.0 / 60.0)
        let stalled = mediaGridTransferVelocityStep(velocity: 1.0, elapsed: 0.1, sincePreviousTick: 0.5)
        XCTAssertLessThanOrEqual(stalled.offset, normal.offset * 2.0 + 1e-9)
        XCTAssertGreaterThan(stalled.offset, normal.offset)
    }

    func testTheCoastStopsAtTheEndOfTheContent() {
        self.time = 0.0
        let view = self.makeView(count: 200)
        let maxOffset = max(0.0, view.contentHeight - view.bounds.height)
        view.setContentOffset(max(0.0, maxOffset - 5.0))
        view.transferVelocity(3.0)
        self.time += 1.0 / 60.0
        view._testStepTransferredVelocity()
        XCTAssertEqual(view.contentOffset, maxOffset, accuracy: 1e-6)
        XCTAssertFalse(view.isAnimatingScroll)
    }
}
