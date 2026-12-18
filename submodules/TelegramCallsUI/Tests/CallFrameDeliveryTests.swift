import XCTest
@testable import TelegramCallsUI

final class CallFrameDeliveryTests: XCTestCase {
    func testSlowConsumerKeepsTheNewestFrameAndOneWake() {
        let delivery = LatestCallFrame<Int>()
        var wakes = 0
        for i in 0 ..< 120 {
            if delivery.submit(i) { wakes += 1 }
        }
        XCTAssertEqual(wakes, 1)
        XCTAssertEqual(delivery.take(), 119)
        XCTAssertNil(delivery.take())
        XCTAssertTrue(delivery.submit(120))
        XCTAssertEqual(delivery.take(), 120)
    }

    func testStreamPreviewsPreserveTimeCoverageUnderBytePressure() {
        var pending = StreamPreviews<Int>()
        for i in 0 ..< 30 {
            pending.append(i, pts: Double(i) / 15, bytes: 480 * 852 * 4)
        }
        XCTAssertLessThanOrEqual(pending.bytes, 12 * 1024 * 1024)
        XCTAssertNil(pending.take(at: -1))
        XCTAssertEqual(pending.take(at: 0), 0)
        XCTAssertNotNil(pending.take(at: 1))
        XCTAssertEqual(pending.take(at: 2), 29)
        XCTAssertEqual(pending.bytes, 0)
    }

    func testSeekingInvalidatesWorkAndStopSurvivesAnotherSeek() {
        var pending = StreamPreviews<Int>()
        pending.append(1, pts: 10, bytes: 100)
        let generation = pending.generation
        pending.reset()
        XCTAssertNotEqual(generation, pending.generation)
        XCTAssertNil(pending.take(at: 11))
        XCTAssertEqual(pending.bytes, 0)
        pending.append(2, pts: 15, bytes: 100)
        XCTAssertEqual(pending.take(at: 15), 2)
        pending.reset(stop: true)
        pending.reset()
        pending.append(3, pts: 16, bytes: 100)
        XCTAssertNil(pending.take(at: 16))
        XCTAssertEqual(pending.bytes, 0)
    }

    func testStreamResetAndBudgetRejectOldFrames() {
        var pending = StreamPreviews<Int>()
        pending.append(1, pts: 51, bytes: 100)
        pending.append(2, pts: 3, bytes: 100)
        pending.append(3, pts: 4, bytes: Int.max)
        pending.append(4, pts: .nan, bytes: 2)
        XCTAssertEqual(pending.take(at: 60), 2)
        XCTAssertEqual(pending.bytes, 0)
        pending.append(5, pts: 62, bytes: 100)
        pending.append(6, pts: 65, bytes: 100)
        XCTAssertNil(pending.take(at: 62))
        XCTAssertEqual(pending.take(at: 65), 6)
    }
}
