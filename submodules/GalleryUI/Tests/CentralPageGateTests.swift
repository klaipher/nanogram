import XCTest
@testable import GalleryUI

final class CentralPageGateTests: XCTestCase {
    func testNeighbourPageKeepsWorkUntilCentral() {
        var gate = CentralPageGate<Int>()
        XCTAssertNil(gate.offer(1))
        XCTAssertEqual(gate.pending, 1)
        XCTAssertEqual(gate.centralityUpdated(true), 1)
        XCTAssertNil(gate.pending)
    }

    func testCentralPageStartsImmediately() {
        var gate = CentralPageGate<Int>()
        XCTAssertNil(gate.centralityUpdated(true))
        XCTAssertEqual(gate.offer(7), 7)
        XCTAssertNil(gate.pending)
    }

    func testLaterOfferReplacesEarlierPending() {
        var gate = CentralPageGate<Int>()
        XCTAssertNil(gate.offer(1))
        XCTAssertNil(gate.offer(2))
        XCTAssertEqual(gate.centralityUpdated(true), 2)
    }

    func testLeavingTheCentreDoesNotReturnOrDropStartedWork() {
        var gate = CentralPageGate<Int>()
        _ = gate.centralityUpdated(true)
        XCTAssertEqual(gate.offer(3), 3)
        XCTAssertNil(gate.centralityUpdated(false))
        XCTAssertNil(gate.pending)
        XCTAssertNil(gate.offer(4))
        XCTAssertEqual(gate.centralityUpdated(true), 4)
    }

    func testDiscardPendingForgetsWork() {
        var gate = CentralPageGate<Int>()
        XCTAssertNil(gate.offer(1))
        gate.discardPending()
        XCTAssertNil(gate.centralityUpdated(true))
    }
}
