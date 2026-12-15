import XCTest
@testable import tgwatch_Watch_App

@MainActor
final class WatchLoginRelayTests: XCTestCase {
    private final class FakeTransport: WatchLoginTransport {
        var isActivated = true
        var isReachable = true
        var delivered: [(message: [String: Any], live: Bool)] = []
        func deliver(_ message: [String: Any], live: Bool) { delivered.append((message, live)) }
    }

    private let link = "tg://login?token=AQAAAFx1234567890abcdef-_ghijklmnopqrstuvwxyzABC"

    private let link2 = "tg://login?token=AQAAAFx1234567890abcdef-_ghijklmnopqrstuvwxyzABD"

    private func relay(_ transport: FakeTransport, now: TimeInterval = 1000) -> WatchLoginRelay {
        WatchLoginRelay(transport: transport, now: { now })
    }

    func testReachablePhoneGetsALiveMessageWithUserId() throws {
        let transport = FakeTransport()
        relay(transport).relay(link: link, userId: 42)
        let sent = try XCTUnwrap(transport.delivered.first)
        XCTAssertTrue(sent.live)
        let request = try XCTUnwrap(WatchLoginRequest(dictionary: sent.message))
        XCTAssertEqual(request.userId, 42)
        XCTAssertEqual(request.issuedAt, 1000)
    }

    func testUnreachablePhoneGetsTheContext() {
        let transport = FakeTransport()
        transport.isReachable = false
        relay(transport).relay(link: link, userId: nil)
        XCTAssertEqual(transport.delivered.map(\.live), [false])
    }

    func testNotLoginLinkIsNeverSent() {
        let transport = FakeTransport()
        relay(transport).relay(link: "https://example.com/?token=AAAAAAAAAAAA", userId: nil)
        XCTAssertTrue(transport.delivered.isEmpty)
    }

    func testWaitsForActivationThenSendsTheLatestOnly() {
        let transport = FakeTransport()
        transport.isActivated = false
        let relay = relay(transport)
        relay.relay(link: link, userId: nil)
        relay.relay(link: link2, userId: nil)
        XCTAssertTrue(transport.delivered.isEmpty)
        transport.isActivated = true
        relay.sessionActivated()
        XCTAssertEqual(transport.delivered.count, 1)
        XCTAssertEqual(transport.delivered.first?.message[WatchLoginMessage.linkKey] as? String, link2)
    }

    func testClearedLoginScreenSendsNothingOnActivation() {
        let transport = FakeTransport()
        transport.isActivated = false
        let relay = relay(transport)
        relay.relay(link: link, userId: nil)
        relay.clear()
        transport.isActivated = true
        relay.sessionActivated()
        XCTAssertTrue(transport.delivered.isEmpty)
    }

    func testJournalLinesCarryNoToken() {
        let transport = FakeTransport()
        relay(transport).relay(link: link, userId: 42)
        XCTAssertFalse(WatchEventJournal.shared.text().contains("AQAAAFx"))
    }
}
