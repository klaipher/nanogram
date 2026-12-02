import XCTest
@testable import NewsFeedSupport

/// A feed row kept its time current with a 0.5 s repeating timer, so every row on screen (and in the window while the
/// app sat in the background) woke the main thread twice a second although "6m" changes once a minute. The row now
/// sleeps until the moment its text changes.
final class NewsCompactTimeNextChangeTests: XCTestCase {
    private func assertNextChange(timestamp: Int32, now: Int32, file: StaticString = #filePath, line: UInt = #line) {
        let current = newsCompactTime(timestamp: timestamp, now: now)
        guard let next = newsCompactTimeNextChange(timestamp: timestamp, now: now) else {
            if case .date = current {
                return
            }
            return XCTFail("only a date stays the same forever, not \(current)", file: file, line: line)
        }
        XCTAssertGreaterThan(next, now, file: file, line: line)
        XCTAssertNotEqual(newsCompactTime(timestamp: timestamp, now: next), current, "the text changes at \(next)", file: file, line: line)
        // Never late: nothing changes before `next`.
        var probe = now + 1
        while probe < next {
            XCTAssertEqual(newsCompactTime(timestamp: timestamp, now: probe), current, "changed at \(probe) before \(next)", file: file, line: line)
            probe += max(1, (next - now) / 97)
        }
        XCTAssertEqual(newsCompactTime(timestamp: timestamp, now: next - 1), current, "the second before still shows it", file: file, line: line)
    }

    func testEachRangeWakesWhenItsTextChanges() {
        let timestamp: Int32 = 1_000_000
        let nows: [Int32] = [0, 1, 2, 30, 59, 60, 61, 6 * 60 + 17, 59 * 60 + 59, 60 * 60, 3 * 60 * 60 + 5, 23 * 60 * 60 + 59 * 60 + 59, 24 * 60 * 60, 3 * 24 * 60 * 60 + 1, 7 * 24 * 60 * 60 - 1, 7 * 24 * 60 * 60, 30 * 24 * 60 * 60]
        for offset in nows {
            self.assertNextChange(timestamp: timestamp, now: timestamp + offset)
        }
    }

    func testMinutesWakeOncePerMinute() {
        XCTAssertEqual(newsCompactTimeNextChange(timestamp: 1000, now: 1000 + 6 * 60 + 17), 1000 + 7 * 60)
        XCTAssertEqual(newsCompactTimeNextChange(timestamp: 1000, now: 1000 + 3 * 60 * 60 + 5), 1000 + 4 * 60 * 60)
        XCTAssertEqual(newsCompactTimeNextChange(timestamp: 1000, now: 1030), 1031, "the seconds range ticks every second")
    }

    func testFutureTimestampWakesWhenItsSecondPasses() {
        XCTAssertEqual(newsCompactTimeNextChange(timestamp: 2000, now: 1000), 2001)
        self.assertNextChange(timestamp: 2000, now: 1000)
    }

    func testDatesNeverChangeAndExtremesDoNotOverflow() {
        XCTAssertNil(newsCompactTimeNextChange(timestamp: 1000, now: 1000 + 8 * 24 * 60 * 60))
        XCTAssertNil(newsCompactTimeNextChange(timestamp: Int32.max, now: Int32.max), "no wake past the end of Int32 time")
        XCTAssertEqual(newsCompactTimeNextChange(timestamp: Int32.max - 10, now: Int32.max - 5), Int32.max - 4)
    }
}
