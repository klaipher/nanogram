import XCTest
#if canImport(UniversalMediaPlayer)
@testable import UniversalMediaPlayer
#else
@testable import TelegramMediaPlayer
#endif

/// A software video source used to start its decoding thread at once, and the thread then waited on a semaphore
/// for the first bytes of the file. With nothing fetching those bytes (a chat video that is not downloaded, a gallery
/// item next to the one playing) the thread, its run loop and the FFmpeg contexts stayed parked for as long as the
/// owner lived. The gate holds the frame requests until the first bytes are on disk and starts the thread only then.
final class UniversalSoftwareVideoSourceStartGateTests: XCTestCase {
    private final class Log {
        var events: [String] = []
    }

    func testRequestsWaitUntilTheGateOpens() {
        let gate = UniversalSoftwareVideoSourceStartGate<Int>()
        let log = Log()

        XCTAssertFalse(gate.submit(1, perform: { log.events.append("perform \($0)") }))
        XCTAssertFalse(gate.submit(2, perform: { log.events.append("perform \($0)") }))
        XCTAssertEqual(log.events, [], "nothing runs and no thread starts before the data is there")
        XCTAssertFalse(gate.hasStarted)

        gate.open(start: { log.events.append("start") }, perform: { log.events.append("perform \($0)") })
        XCTAssertEqual(log.events, ["start", "perform 1", "perform 2"], "the thread starts first, then the kept requests run in order")
        XCTAssertTrue(gate.hasStarted)
    }

    func testRequestsAfterOpeningRunAtOnce() {
        let gate = UniversalSoftwareVideoSourceStartGate<Int>()
        let log = Log()
        gate.open(start: { log.events.append("start") }, perform: { log.events.append("perform \($0)") })

        XCTAssertTrue(gate.submit(3, perform: { log.events.append("perform \($0)") }))
        XCTAssertEqual(log.events, ["start", "perform 3"])
    }

    func testOpeningTwiceStartsOnce() {
        let gate = UniversalSoftwareVideoSourceStartGate<Int>()
        var starts = 0
        gate.open(start: { starts += 1 }, perform: { _ in })
        gate.open(start: { starts += 1 }, perform: { _ in })
        XCTAssertEqual(starts, 1)
    }

    func testClosingBeforeTheDataArrivesNeverStartsTheThread() {
        let gate = UniversalSoftwareVideoSourceStartGate<Int>()
        let log = Log()
        XCTAssertFalse(gate.submit(1, perform: { log.events.append("perform \($0)") }))

        let closed = gate.close()
        XCTAssertFalse(closed.wasStarted, "a thread that never started needs no stop")
        XCTAssertEqual(closed.dropped, [1], "the owner answers the kept requests")

        gate.open(start: { log.events.append("start") }, perform: { log.events.append("perform \($0)") })
        XCTAssertEqual(log.events, [], "data arriving after the owner went starts nothing")
        XCTAssertFalse(gate.submit(2, perform: { log.events.append("perform \($0)") }))
        XCTAssertEqual(log.events, [])
    }

    func testClosingAfterOpeningReportsTheRunningThread() {
        let gate = UniversalSoftwareVideoSourceStartGate<Int>()
        gate.open(start: {}, perform: { _ in })
        let closed = gate.close()
        XCTAssertTrue(closed.wasStarted, "a running thread has to be stopped")
        XCTAssertEqual(closed.dropped, [])
    }

    func testFirstRangeCoversTheFirstReadOrTheWholeSmallFile() {
        XCTAssertEqual(UniversalSoftwareVideoSourceStartGate<Int>.firstRange(size: 10 * 1024 * 1024), 0 ..< 64 * 1024)
        XCTAssertEqual(UniversalSoftwareVideoSourceStartGate<Int>.firstRange(size: 1000), 0 ..< 1000)
        XCTAssertNil(UniversalSoftwareVideoSourceStartGate<Int>.firstRange(size: 0), "an empty file has nothing to wait for")
        XCTAssertNil(UniversalSoftwareVideoSourceStartGate<Int>.firstRange(size: -1))
    }

    func testConcurrentOpenAndSubmitKeepEveryRequestInOrder() {
        let gate = UniversalSoftwareVideoSourceStartGate<Int>()
        let lock = NSLock()
        var performed: [Int] = []
        let perform: (Int) -> Void = { value in
            lock.lock()
            performed.append(value)
            lock.unlock()
        }
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            for i in 0 ..< 1000 {
                let _ = gate.submit(i, perform: perform)
            }
        }
        DispatchQueue.global().async(group: group) {
            gate.open(start: {}, perform: perform)
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10.0), .success)
        lock.lock()
        let result = performed
        lock.unlock()
        XCTAssertEqual(result, Array(0 ..< 1000), "every request runs once, in submission order")
    }
}
