import Foundation
import XCTest
import SwiftSignalKit

/// Owner decision 2026-12-02: a forum list's online count (`messages.getOnlines`, forums of more than 50 members) is asked
/// every 30 s only while the list is on screen, and at once on its return when the last answer is 30 s old or more.
final class RecentOnlinePollingTests: XCTestCase {
    private func spin(until condition: () -> Bool, timeout: Double = 5.0) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
    }

    func testANeverAskedCountIsAskedAtOnce() {
        XCTAssertEqual(RecentOnlinePolling.delayBeforeNextRequest(lastRequestTime: nil, now: 1000.0), 0.0)
    }

    func testACountAskedAnIntervalAgoOrMoreIsAskedAtOnce() {
        XCTAssertEqual(RecentOnlinePolling.interval, 30.0)
        XCTAssertEqual(RecentOnlinePolling.delayBeforeNextRequest(lastRequestTime: 1000.0, now: 1030.0), 0.0)
        XCTAssertEqual(RecentOnlinePolling.delayBeforeNextRequest(lastRequestTime: 1000.0, now: 4600.0), 0.0)
    }

    func testARecentCountWaitsForTheRestOfTheInterval() {
        XCTAssertEqual(RecentOnlinePolling.delayBeforeNextRequest(lastRequestTime: 1000.0, now: 1010.0), 20.0, accuracy: 0.0001)
        XCTAssertEqual(RecentOnlinePolling.delayBeforeNextRequest(lastRequestTime: 1000.0, now: 1000.0), 30.0, accuracy: 0.0001)
    }

    func testAClockThatWentBackAsksAtOnce() {
        XCTAssertEqual(RecentOnlinePolling.delayBeforeNextRequest(lastRequestTime: 1000.0, now: 900.0), 0.0)
    }

    func testThePollAsksAfterItsDelayThenEveryInterval() {
        var requests: [Date] = []
        let fetch = Signal<Int32, NoError> { subscriber in
            requests.append(Date())
            subscriber.putNext(Int32(clamping: requests.count))
            subscriber.putCompletion()
            return EmptyDisposable
        }
        var values: [Int32] = []
        let started = Date()
        let disposable = RecentOnlinePolling.poll(fetch, initialDelay: 0.2, interval: 0.1, queue: .mainQueue()).start(next: { value in
            values.append(value)
        })
        self.spin(until: { requests.count >= 3 })
        disposable.dispose()
        XCTAssertEqual(Array(values.prefix(3)), [1, 2, 3])
        if let first = requests.first {
            XCTAssertGreaterThanOrEqual(first.timeIntervalSince(started), 0.19, "the first request waits out the delay")
        }
        let count = requests.count
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(requests.count, count, "a disposed poll asks nothing more")
    }

    func testThePollAsksAtOnceWithoutADelay() {
        var requests = 0
        let fetch = Signal<Int32, NoError> { subscriber in
            requests += 1
            subscriber.putNext(7)
            subscriber.putCompletion()
            return EmptyDisposable
        }
        let disposable = RecentOnlinePolling.poll(fetch, initialDelay: 0.0, interval: 10.0, queue: .mainQueue()).start()
        XCTAssertEqual(requests, 1)
        disposable.dispose()
    }

    /// The source is subscribed only while shown: nil first (the title draws before the screen is shown), the known
    /// counts while shown, nothing while hidden, and the last count kept through a hidden spell and through a new
    /// subscription's unknown (nil) first value.
    func testTheCountIsAskedOnlyWhileShown() {
        let isShown = ValuePromise<Bool>(false, ignoreRepeated: true)
        var subscriptions = 0
        var active = 0
        let source = ValuePipe<Int32?>()
        let poll = Signal<Int32?, NoError> { subscriber in
            subscriptions += 1
            active += 1
            // A new subscription's count is unknown until its first answer.
            subscriber.putNext(nil)
            let disposable = source.signal().start(next: { value in
                subscriber.putNext(value)
            })
            return ActionDisposable {
                active -= 1
                disposable.dispose()
            }
        }
        var values: [Int32?] = []
        let disposable = RecentOnlinePolling.whileShown(poll, isShown: isShown.get()).start(next: { value in
            values.append(value)
        })
        XCTAssertEqual(values, [nil], "the title draws before the screen is shown")
        XCTAssertEqual(subscriptions, 0, "hidden: nothing asked")

        isShown.set(true)
        XCTAssertEqual(subscriptions, 1)
        source.putNext(12)
        XCTAssertEqual(values, [nil, 12])

        isShown.set(false)
        XCTAssertEqual(active, 0, "hidden: the poll is stopped")
        source.putNext(40)
        XCTAssertEqual(values, [nil, 12], "hidden: no count arrives, the last one stays")

        isShown.set(true)
        XCTAssertEqual(subscriptions, 2)
        XCTAssertEqual(active, 1)
        XCTAssertEqual(values, [nil, 12], "an unknown count does not blank the one shown")
        source.putNext(15)
        XCTAssertEqual(values, [nil, 12, 15])
        disposable.dispose()
        XCTAssertEqual(active, 0)
    }

    // MARK: - A screen's visibility (CL-50, CL-61)

    private func values(of signal: Signal<Bool, NoError>) -> (values: () -> [Bool], disposable: Disposable) {
        var values: [Bool] = []
        let disposable = signal.start(next: { value in
            values.append(value)
        })
        return ({ values }, disposable)
    }

    /// A screen made to be shown (a pushed forum list, a pushed topic) counts as shown from its making, so its first
    /// count is asked during the push (owner decision CL-47), until it leaves the screen; again when it comes back.
    func testAScreenMadeToBeShownIsShownFromItsMakingUntilItLeaves() {
        let visibility = RecentOnlineScreenVisibility(madeAheadOfShowing: false)
        let observed = self.values(of: visibility.isOnScreen(inForeground: .single(true)))
        XCTAssertEqual(observed.values(), [true])
        visibility.disappeared()
        XCTAssertEqual(observed.values(), [true, false])
        visibility.appeared()
        XCTAssertEqual(observed.values(), [true, false, true])
        visibility.appeared()
        XCTAssertEqual(observed.values(), [true, false, true], "no repeats")
        observed.disposable.dispose()
    }

    /// A topic's side list is made closed, ahead of its first open (`prewarmSideListPanel`): it is not shown until it
    /// first appears (CL-61; it counted as shown while closed).
    func testAScreenMadeAheadOfShowingIsNotShownUntilItAppears() {
        let visibility = RecentOnlineScreenVisibility(madeAheadOfShowing: true)
        let observed = self.values(of: visibility.isOnScreen(inForeground: .single(true)))
        XCTAssertEqual(observed.values(), [false])
        visibility.appeared()
        XCTAssertEqual(observed.values(), [false, true])
        visibility.disappeared()
        XCTAssertEqual(observed.values(), [false, true, false])
        observed.disposable.dispose()
    }

    /// In the background no screen is shown.
    func testAShownScreenIsNotShownWithTheAppInTheBackground() {
        let visibility = RecentOnlineScreenVisibility(madeAheadOfShowing: false)
        let inForeground = ValuePromise<Bool>(true, ignoreRepeated: true)
        let observed = self.values(of: visibility.isOnScreen(inForeground: inForeground.get()))
        XCTAssertEqual(observed.values(), [true])
        inForeground.set(false)
        XCTAssertEqual(observed.values(), [true, false])
        visibility.disappeared()
        XCTAssertEqual(observed.values(), [true, false], "still not shown: no repeat")
        visibility.appeared()
        inForeground.set(true)
        XCTAssertEqual(observed.values(), [true, false, true])
        observed.disposable.dispose()
    }

    /// A screen made to be shown (as a topic's chat title is, CL-50) and one made ahead of showing (the topic's closed side
    /// list, CL-61) ask for the count only while shown: the one made ahead asks nothing until it appears, the other asks from
    /// its making and stops when it leaves the screen. The rules only: no test covers the title's wiring
    /// (`ChatControllerContentData`'s reply-thread count, `onlineCountIsShown`, `ChatControllerImpl.updateIsOnScreen`).
    func testAScreenMadeToBeShownAndOneMadeAheadAskOnlyWhileShown() {
        var subscriptions = 0
        var active = 0
        let poll = Signal<Int32?, NoError> { subscriber in
            subscriptions += 1
            active += 1
            subscriber.putNext(30)
            return ActionDisposable {
                active -= 1
            }
        }
        let sideList = RecentOnlineScreenVisibility(madeAheadOfShowing: true)
        let sideListCount = RecentOnlinePolling.whileShown(poll, isShown: sideList.isOnScreen(inForeground: .single(true))).start()
        XCTAssertEqual(subscriptions, 0, "a screen made ahead asks nothing")

        let topic = RecentOnlineScreenVisibility(madeAheadOfShowing: false)
        var titleValues: [Int32?] = []
        let titleCount = RecentOnlinePolling.whileShown(poll, isShown: topic.isOnScreen(inForeground: .single(true))).start(next: { value in
            titleValues.append(value)
        })
        XCTAssertEqual(subscriptions, 1, "a screen made to be shown asks from its making")
        XCTAssertEqual(titleValues, [nil, 30])

        sideList.appeared()
        XCTAssertEqual(active, 2)
        sideList.disappeared()
        topic.disappeared()
        XCTAssertEqual(active, 0, "both off the screen: nothing asks")
        XCTAssertEqual(titleValues, [nil, 30], "the count shown stays")

        topic.appeared()
        XCTAssertEqual(active, 1)
        sideListCount.dispose()
        titleCount.dispose()
        XCTAssertEqual(active, 0)
    }
}
