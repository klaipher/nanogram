import XCTest
import ChatPresentationInterfaceState
import ChatTextInputSlowmodePlaceholderNode

final class SlowmodeCountdownTests: XCTestCase {
    private let state = ChatSlowmodeState(timeout: 60, variant: .timestamp(1000))

    func testPreservesTheTwoExistingRoundingRules() {
        let boost = SlowmodeCountdownStep(state: self.state, now: 970.25, style: .boost)
        let placeholder = SlowmodeCountdownStep(state: self.state, now: 970.25, style: .placeholder)
        XCTAssertEqual(boost.seconds, 29)
        XCTAssertEqual(placeholder.seconds, 30)
        XCTAssertTrue(placeholder.rotates)
        XCTAssertFalse(SlowmodeCountdownStep(state: self.state, now: 969.99, style: .placeholder).rotates)
        XCTAssertEqual(boost.nextDelay ?? -1, 0.75, accuracy: 0.01)
        XCTAssertEqual(placeholder.nextDelay ?? -1, 0.75, accuracy: 0.01)
    }

    func testNoWakeForPendingOrExpiredAndNoRotation() {
        for style in [SlowmodeCountdownStep.Style.boost, .placeholder] {
            let pending = SlowmodeCountdownStep(state: ChatSlowmodeState(timeout: 30, variant: .pendingMessages), now: 990.5, style: style)
            XCTAssertEqual(pending.seconds, 30)
            XCTAssertNil(pending.nextDelay)
            XCTAssertFalse(pending.rotates)
            let expired = SlowmodeCountdownStep(state: self.state, now: 1000, style: style)
            XCTAssertEqual(expired.seconds, 0)
            XCTAssertNil(expired.nextDelay)
            XCTAssertFalse(expired.rotates)
            let past2038 = SlowmodeCountdownStep(state: self.state, now: 4_000_000_000, style: style)
            XCTAssertEqual(past2038.seconds, 0)
            XCTAssertNil(past2038.nextDelay)
        }
    }

    func testOnlyWakeForVisibleDigitChanges() {
        for style in [SlowmodeCountdownStep.Style.boost, .placeholder] {
            var now = 940.0
            var wakes = 0
            while wakes <= 60 {
                let step = SlowmodeCountdownStep(state: self.state, now: now, style: style)
                guard let delay = step.nextDelay else { break }
                XCTAssertGreaterThan(delay, 0.0)
                now += delay
                let next = SlowmodeCountdownStep(state: self.state, now: now, style: style)
                XCTAssertLessThan(next.seconds, step.seconds)
                wakes += 1
            }
            XCTAssertEqual(wakes, 60)
        }
    }

    func testCountdownCancellationAndResume() {
        let timer = SlowmodeCountdown(style: .placeholder)
        XCTAssertEqual(timer.update(state: self.state, isVisible: true, now: 951.25).seconds, 49)
        XCTAssertTrue(timer.isScheduled)
        _ = timer.update(state: self.state, isVisible: false, now: 952.25)
        XCTAssertFalse(timer.isScheduled)
        XCTAssertEqual(timer.update(state: self.state, isVisible: true, now: 976.25).seconds, 24)
        XCTAssertTrue(timer.isScheduled)
        _ = timer.update(state: ChatSlowmodeState(timeout: 12, variant: .pendingMessages), isVisible: true, now: 977.25)
        XCTAssertFalse(timer.isScheduled)
        _ = timer.update(state: self.state, isVisible: true, now: 978.25)
        timer.cancel()
        XCTAssertFalse(timer.isScheduled)
    }
}
