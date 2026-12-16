import XCTest
@testable import TelegramCore

final class ContactPresencesRequestPolicyTests: XCTestCase {
    func testFirstRequestIsAlwaysDue() {
        XCTAssertTrue(ContactPresencesRequestPolicy.isDue(lastRequest: nil, now: 1000.0))
    }

    func testRequestsInsideTheWindowAreNotDue() {
        XCTAssertFalse(ContactPresencesRequestPolicy.isDue(lastRequest: 1000.0, now: 1000.0))
        XCTAssertFalse(ContactPresencesRequestPolicy.isDue(lastRequest: 1000.0, now: 1013.0))
        XCTAssertFalse(ContactPresencesRequestPolicy.isDue(lastRequest: 1000.0, now: 1120.0))
    }

    func testRequestAfterTheWindowIsDue() {
        XCTAssertTrue(ContactPresencesRequestPolicy.isDue(lastRequest: 1000.0, now: 1120.5))
    }

    /// The launch burst of the r1215 log: importableContacts emitted four times in 13 s sends one request, and the
    /// trigger two minutes later sends the next.
    func testRepeatedEmissionsSendOneRequestPerWindow() {
        var last: Double?
        var sent = 0
        for now in [1000.0, 1003.0, 1008.0, 1013.0] {
            if ContactPresencesRequestPolicy.isDue(lastRequest: last, now: now) {
                last = now
                sent += 1
            }
        }
        XCTAssertEqual(sent, 1)
        XCTAssertTrue(ContactPresencesRequestPolicy.isDue(lastRequest: last, now: 1121.0))
    }

    func testAClockSetBackMakesTheRequestDue() {
        XCTAssertTrue(ContactPresencesRequestPolicy.isDue(lastRequest: 1_000_000, now: 999_000))
    }
}
