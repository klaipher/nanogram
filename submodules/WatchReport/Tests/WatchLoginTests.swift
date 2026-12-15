import XCTest
@testable import WatchReport

final class WatchLoginLinkTests: XCTestCase {
    static let token = "AQAAAFx1234567890abcdef-_ghijklmnopqrstuvwxyzABC"
    static let link = "tg://login?token=" + token

    func testParsesTokenAndUrlSafeAlphabet() {
        let data = WatchLoginRequest.token(fromLink: Self.link)
        XCTAssertNotNil(data)
        XCTAssertEqual(data?.count, 36)
    }

    func testRejectsOtherLinks() {
        for link in ["https://t.me/login?token=\(Self.token)", "tg://resolve?token=\(Self.token)", "tg://login", "tg://login?token=",
                     "tg://login?token=!!!!", "tg://login?token=AAAA", "tg://login?token=" + String(repeating: "A", count: 400),
                     "tg://login?x=1&token=" + String(repeating: "A", count: 600), ""] {
            XCTAssertNil(WatchLoginRequest.token(fromLink: link), link)
        }
    }

    func testDictionaryRoundTripAndMissingFields() {
        let request = WatchLoginRequest(link: Self.link, userId: 42, issuedAt: 1000)
        XCTAssertEqual(request.flatMap { WatchLoginRequest(dictionary: $0.dictionary) }, request)
        let noUser = WatchLoginRequest(link: Self.link, userId: nil, issuedAt: 1000)
        XCTAssertNil(noUser?.dictionary[WatchLoginMessage.userIdKey])
        XCTAssertEqual(noUser.flatMap { WatchLoginRequest(dictionary: $0.dictionary) }, noUser)
        XCTAssertNil(WatchLoginRequest(dictionary: [:]))
        XCTAssertNil(WatchLoginRequest(dictionary: [WatchLoginMessage.linkKey: Self.link, WatchLoginMessage.issuedAtKey: 1000.0]))
        XCTAssertNil(WatchLoginRequest(dictionary: [WatchLoginMessage.requestKey: true, WatchLoginMessage.linkKey: "tg://login", WatchLoginMessage.issuedAtKey: 1000.0]))
        XCTAssertNil(WatchLoginRequest(link: Self.link, userId: -1, issuedAt: 1000))
        XCTAssertNil(WatchLoginRequest(link: Self.link, userId: nil, issuedAt: .nan))
    }

    func testFreshness() throws {
        let request = try XCTUnwrap(WatchLoginRequest(link: Self.link, userId: nil, issuedAt: 1000))
        XCTAssertTrue(request.isFresh(now: 1000))
        XCTAssertTrue(request.isFresh(now: 1030))
        XCTAssertFalse(request.isFresh(now: 1031))
        XCTAssertTrue(request.isFresh(now: 996))
        XCTAssertFalse(request.isFresh(now: 990))
    }
}

final class WatchLoginRouterTests: XCTestCase {
    private let alice = WatchLoginAccount(userId: 1, name: "Alice")
    private let bob = WatchLoginAccount(userId: 2, name: "Bob")

    private func request(_ n: Int, user: Int64? = nil, at: TimeInterval = 1000) -> WatchLoginRequest {
        let bytes = Data((0 ..< 32).map { UInt8(($0 + n) % 250 + 1) })
        let token = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return WatchLoginRequest(link: "tg://login?token=" + token, userId: user, issuedAt: at)!
    }

    func testPromptsForActiveAccountWhenWatchHasNoUser() {
        var router = WatchLoginRouter()
        XCTAssertEqual(router.receive(request(1), accounts: [alice, bob], activeUserId: 2, now: 1001), .prompt(bob))
    }

    func testMatchesTheWatchsUserId() {
        var router = WatchLoginRouter()
        XCTAssertEqual(router.receive(request(1, user: 1), accounts: [alice, bob], activeUserId: 2, now: 1001), .prompt(alice))
    }

    func testIgnoresUnknownAccountNoAccountAndStale() {
        var router = WatchLoginRouter()
        XCTAssertEqual(router.receive(request(1, user: 9), accounts: [alice], activeUserId: 1, now: 1001), .ignore(.unknownAccount))
        XCTAssertEqual(router.receive(request(1), accounts: [], activeUserId: nil, now: 1001), .ignore(.noAccount))
        XCTAssertEqual(router.receive(request(1), accounts: [alice], activeUserId: 1, now: 1100), .ignore(.stale))
        XCTAssertFalse(router.hasPrompt)
    }

    func testReceivingNeverApproves() {
        var router = WatchLoginRouter()
        _ = router.receive(request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertTrue(router.hasPrompt)
        XCTAssertNil(WatchLoginRouter().confirm(now: 1002), "nothing pending, nothing to approve")
    }

    func testConfirmReturnsTheNewestLinkOnce() throws {
        var router = WatchLoginRouter()
        _ = router.receive(request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(router.receive(request(2, at: 1010), accounts: [alice], activeUserId: 1, now: 1011), .replaced)
        let approval = try XCTUnwrap(router.confirm(now: 1012))
        XCTAssertEqual(approval.request, request(2, at: 1010))
        XCTAssertEqual(approval.account, alice)
        XCTAssertNil(router.confirm(now: 1013))
        XCTAssertEqual(router.receive(request(2, at: 1010), accounts: [alice], activeUserId: 1, now: 1014), .ignore(.duplicate))
    }

    func testConfirmAfterExpiryApprovesNothing() {
        var router = WatchLoginRouter()
        _ = router.receive(request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertNil(router.confirm(now: 1040))
        XCTAssertFalse(router.hasPrompt)
    }

    func testDeclineSilencesTheRefreshedLinksForAWhile() {
        var router = WatchLoginRouter()
        _ = router.receive(request(1), accounts: [alice], activeUserId: 1, now: 1001)
        router.decline(now: 1005)
        XCTAssertEqual(router.receive(request(2, at: 1030), accounts: [alice], activeUserId: 1, now: 1031), .ignore(.declined))
        let later = 1005 + WatchLoginMessage.declineQuietPeriod + 1
        XCTAssertEqual(router.receive(request(3, at: later), accounts: [alice], activeUserId: 1, now: later), .prompt(alice))
    }

    func testOtherAccountWhilePromptingIsBusy() {
        var router = WatchLoginRouter()
        _ = router.receive(request(1, user: 1), accounts: [alice, bob], activeUserId: 1, now: 1001)
        XCTAssertEqual(router.receive(request(2, user: 2), accounts: [alice, bob], activeUserId: 1, now: 1002), .ignore(.busy))
    }
}
