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

    private func relay(_ transport: FakeTransport, journal: WatchEventJournal = WatchEventJournal(fileURL: nil), active: Bool = true, now: TimeInterval = 1000) -> WatchLoginRelay {
        WatchLoginRelay(transport: transport, journal: journal, isSceneActive: active, now: { now })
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

    func testJournalAndMessageCarryNoTokenBeyondTheLinkField() throws {
        let transport = FakeTransport()
        let journal = WatchEventJournal(fileURL: nil)
        let relay = relay(transport, journal: journal)
        relay.relay(link: link, userId: 42, watchUserIds: [7])
        relay.relay(link: "https://example.com/?token=AQAAAFx1234567890", userId: nil)
        relay.phoneDeclined()
        let text = journal.text()
        XCTAssertFalse(journal.snapshot().isEmpty, "the relay does journal what it did")
        XCTAssertFalse(text.contains("AQAAAFx"), "no token in the journal")
        XCTAssertFalse(text.contains("tg://"), "no link in the journal")
        let sent = try XCTUnwrap(transport.delivered.first).message
        XCTAssertEqual(Set(sent.keys), [WatchLoginMessage.requestKey, WatchLoginMessage.linkKey, WatchLoginMessage.issuedAtKey, WatchLoginMessage.userIdKey, WatchLoginMessage.watchUserIdsKey])
    }

    func testOtherWatchAccountsTravelWithTheRequest() throws {
        let transport = FakeTransport()
        relay(transport).relay(link: link, userId: nil, watchUserIds: [7, 9])
        let request = try XCTUnwrap(WatchLoginRequest(dictionary: try XCTUnwrap(transport.delivered.first).message))
        XCTAssertEqual(request.watchUserIds, [7, 9])
    }

    func testNothingIsRelayedWhileTheAppIsNotInTheFront() {
        let transport = FakeTransport()
        let relay = relay(transport, active: false)
        relay.relay(link: link, userId: nil)
        XCTAssertTrue(transport.delivered.isEmpty)
        relay.setSceneActive(true)
        XCTAssertEqual(transport.delivered.count, 1, "back in front: the newest link goes out")
        relay.setSceneActive(false)
        relay.relay(link: link2, userId: nil)
        relay.sessionActivated()
        XCTAssertEqual(transport.delivered.count, 1, "wrist down: still nothing")
    }

    func testNotNowStopsTheRelayUntilTheLoginScreenIsLeft() {
        let transport = FakeTransport()
        let relay = relay(transport)
        relay.relay(link: link, userId: nil)
        relay.phoneDeclined()
        relay.relay(link: link2, userId: nil)
        relay.sessionActivated()
        XCTAssertEqual(transport.delivered.count, 1, "no more links after Not Now")
        relay.clear()
        relay.relay(link: link2, userId: nil)
        XCTAssertEqual(transport.delivered.count, 2, "a new login screen relays again")
    }

    func testComingBackToTheFrontForgetsNotNow() {
        let transport = FakeTransport()
        let relay = relay(transport)
        relay.relay(link: link, userId: nil)
        relay.phoneDeclined()
        relay.setSceneActive(false)
        relay.setSceneActive(true)
        XCTAssertEqual(transport.delivered.count, 2)
    }

    func testNotNowWithoutALoginScreenIsIgnored() {
        let transport = FakeTransport()
        let relay = relay(transport)
        relay.phoneDeclined()
        XCTAssertFalse(relay.isDeclined)
    }
}
