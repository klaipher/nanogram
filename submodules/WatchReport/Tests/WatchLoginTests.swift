import XCTest
@testable import WatchReport

final class WatchLoginLinkTests: XCTestCase {
    static let token = "AQAAAFx1234567890abcdef-_ghijklmnopqrstuvwxyzABC"
    static let link = "tg://login?token=" + token

    func testParsesTokenAndUrlSafeAlphabet() throws {
        let data = WatchLoginRequest.token(fromLink: Self.link)
        XCTAssertNotNil(data)
        XCTAssertEqual(data?.count, 36)
    }

    func testRejectsOtherLinks() throws {
        for link in ["https://t.me/login?token=\(Self.token)", "tg://resolve?token=\(Self.token)", "tg://login", "tg://login?token=",
                     "tg://login?token=!!!!", "tg://login?token=AAAA", "tg://login?token=" + String(repeating: "A", count: 400),
                     "tg://login?x=1&token=" + String(repeating: "A", count: 600), ""] {
            XCTAssertNil(WatchLoginRequest.token(fromLink: link), link)
        }
    }

    func testDictionaryRoundTripAndMissingFields() throws {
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

    private func request(_ n: Int, user: Int64? = nil, at: TimeInterval = 1000, onWatch: [Int64] = []) throws -> WatchLoginRequest {
        let bytes = Data((0 ..< 32).map { UInt8(($0 + n) % 250 + 1) })
        let token = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return try XCTUnwrap(WatchLoginRequest(link: "tg://login?token=" + token, userId: user, watchUserIds: onWatch, issuedAt: at))
    }

    func testPromptsForActiveAccountWhenWatchHasNoUser() throws {
        var router = WatchLoginRouter()
        XCTAssertEqual(router.receive(try request(1), accounts: [alice, bob], activeUserId: 2, now: 1001), .prompt(bob))
    }

    func testMatchesTheWatchsUserId() throws {
        var router = WatchLoginRouter()
        XCTAssertEqual(router.receive(try request(1, user: 1), accounts: [alice, bob], activeUserId: 2, now: 1001), .prompt(alice))
    }

    func testIgnoresUnknownAccountNoAccountAndStale() throws {
        var router = WatchLoginRouter()
        XCTAssertEqual(router.receive(try request(1, user: 9), accounts: [alice], activeUserId: 1, now: 1001), .ignore(.unknownAccount))
        XCTAssertEqual(router.receive(try request(1), accounts: [], activeUserId: nil, now: 1001), .ignore(.noAccount))
        XCTAssertEqual(router.receive(try request(1), accounts: [alice], activeUserId: 1, now: 1100), .ignore(.stale))
        XCTAssertFalse(router.hasPrompt)
    }

    func testReceivingNeverApproves() throws {
        var router = WatchLoginRouter()
        _ = router.receive(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertTrue(router.hasPrompt)
        var empty = WatchLoginRouter()
        XCTAssertEqual(empty.confirm(now: 1002), .nothingPending, "nothing pending, nothing to approve")
    }

    func testConfirmReturnsTheNewestLinkOnce() throws {
        var router = WatchLoginRouter()
        _ = router.receive(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(router.receive(try request(2, at: 1010), accounts: [alice], activeUserId: 1, now: 1011), .replaced)
        let approval = try XCTUnwrap(router.confirm(now: 1012).approval)
        XCTAssertEqual(approval.request, try request(2, at: 1010))
        XCTAssertEqual(approval.account, alice)
        XCTAssertEqual(router.confirm(now: 1013), .nothingPending)
        XCTAssertEqual(router.receive(try request(2, at: 1010), accounts: [alice], activeUserId: 1, now: 1014), .ignore(.duplicate))
    }

    func testConfirmAfterExpiryApprovesNothing() throws {
        var router = WatchLoginRouter()
        _ = router.receive(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(router.confirm(now: 1040), .expired)
        XCTAssertFalse(router.hasPrompt)
    }

    func testDeclineSilencesTheRefreshedLinksForAWhile() throws {
        var router = WatchLoginRouter()
        _ = router.receive(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        router.decline(now: 1005)
        XCTAssertEqual(router.receive(try request(2, at: 1030), accounts: [alice], activeUserId: 1, now: 1031), .ignore(.declined))
        let later = 1005 + WatchLoginMessage.declineQuietPeriod + 1
        XCTAssertEqual(router.receive(try request(3, at: later), accounts: [alice], activeUserId: 1, now: later), .prompt(alice))
    }

    func testOtherAccountWhilePromptingIsBusy() throws {
        var router = WatchLoginRouter()
        _ = router.receive(try request(1, user: 1), accounts: [alice, bob], activeUserId: 1, now: 1001)
        XCTAssertEqual(router.receive(try request(2, user: 2), accounts: [alice, bob], activeUserId: 1, now: 1002), .ignore(.busy))
    }

    // MARK: Accounts already on the watch (Add Account)

    func testAccountsAlreadyOnTheWatchAreNotOffered() throws {
        var router = WatchLoginRouter()
        XCTAssertEqual(router.receive(try request(1, onWatch: [1]), accounts: [alice, bob], activeUserId: 1, now: 1001), .prompt(bob), "the phone's active account is on the watch: offer the other one")
    }

    func testAddAccountWithEveryPhoneAccountOnTheWatchIsIgnored() throws {
        var router = WatchLoginRouter()
        XCTAssertEqual(router.receive(try request(1, onWatch: [1, 2]), accounts: [alice, bob], activeUserId: 1, now: 1001), .ignore(.alreadyOnWatch))
        XCTAssertFalse(router.hasPrompt)
    }

    func testFreshInstallWithNoAccountsOnTheWatchStillRelays() throws {
        var router = WatchLoginRouter()
        XCTAssertEqual(router.receive(try request(1), accounts: [alice, bob], activeUserId: 1, now: 1001), .prompt(alice))
    }

    func testTheWatchsOwnAccountLoggingInAgainIsStillOffered() throws {
        var router = WatchLoginRouter()
        XCTAssertEqual(router.receive(try request(1, user: 1, onWatch: [2]), accounts: [alice, bob], activeUserId: 2, now: 1001), .prompt(alice))
    }

    func testWatchUserIdsRoundTripAndAreBounded() throws {
        let many = (1 ... 40).map { Int64($0) }
        let request = try XCTUnwrap(WatchLoginRequest(link: WatchLoginLinkTests.link, userId: 7, watchUserIds: [3, 3, -4, 5] + many, issuedAt: 1000))
        XCTAssertEqual(request.watchUserIds.count, WatchLoginMessage.maximumWatchUserIds)
        XCTAssertEqual(Array(request.watchUserIds.prefix(3)), [3, 5, 1])
        XCTAssertEqual(WatchLoginRequest(dictionary: request.dictionary), request)
        let none = try XCTUnwrap(WatchLoginRequest(link: WatchLoginLinkTests.link, userId: nil, issuedAt: 1000))
        XCTAssertNil(none.dictionary[WatchLoginMessage.watchUserIdsKey])
    }

    // MARK: Expiry

    func testExpiredPromptIsDroppedAndTheConfirmationSaysSo() throws {
        var router = WatchLoginRouter()
        _ = router.receive(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertFalse(router.expire(now: 1020), "still fresh")
        XCTAssertTrue(router.hasPrompt)
        XCTAssertTrue(router.expire(now: 1046))
        XCTAssertFalse(router.hasPrompt)
        XCTAssertEqual(router.confirm(now: 1041), .nothingPending)
    }

    func testStalePromptDoesNotBlockTheNextLink() throws {
        var router = WatchLoginRouter()
        _ = router.receive(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(router.receive(try request(2, at: 1100), accounts: [alice], activeUserId: 1, now: 1101), .prompt(alice), "the old prompt expired, the new link asks again")
    }

    func testTapOnAnExpiredLinkReportsExpiredAndApprovesNothing() throws {
        var router = WatchLoginRouter()
        _ = router.receive(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        let result = router.confirm(now: 1045)
        XCTAssertEqual(result, .expired)
        XCTAssertNil(result.approval)
    }
}

final class WatchLoginGraceTests: XCTestCase {
    private let alice = WatchLoginAccount(userId: 1, name: "Alice")
    private let bob = WatchLoginAccount(userId: 2, name: "Bob")

    private func request(_ n: Int, user: Int64? = nil, at: TimeInterval = 1000) throws -> WatchLoginRequest {
        let bytes = Data((0 ..< 32).map { UInt8(($0 + n) % 250 + 1) })
        let token = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return try XCTUnwrap(WatchLoginRequest(link: "tg://login?token=" + token, userId: user, issuedAt: at))
    }

    func testRefreshJustAfterTheOldLinkWentStaleReplacesSilently() throws {
        var router = WatchLoginRouter()
        _ = router.receive(try request(1, at: 1000), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(router.receive(try request(2, at: 1030.3), accounts: [alice], activeUserId: 1, now: 1030.4), .replaced)
        XCTAssertEqual(router.receive(try request(3, at: 1034), accounts: [alice], activeUserId: 1, now: 1034.5), .replaced)
    }

    func testPromptIsDroppedOnlyAfterTheGrace() throws {
        var router = WatchLoginRouter()
        _ = router.receive(try request(1, at: 1000), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(router.expiresAt, 1000 + WatchLoginMessage.maximumAge + WatchLoginRouter.expiryGrace)
        XCTAssertFalse(router.expire(now: 1039))
        XCTAssertTrue(router.expire(now: 1041))
    }

    func testGraceCoversAWatchClockBehindAndASlowRefresh() throws {
        XCTAssertGreaterThan(WatchLoginRouter.expiryGrace, WatchLoginMessage.clockSkew, "the grace must exceed the skew the code allows")
        var router = WatchLoginRouter()
        _ = router.receive(try request(1, at: 1000), accounts: [alice], activeUserId: 1, now: 1001)
        // Watch clock 3 s behind: the refreshed link is stamped 1033 and reaches the phone at 1037.5.
        XCTAssertEqual(router.receive(try request(2, at: 1033), accounts: [alice], activeUserId: 1, now: 1037.5), .replaced)
    }

    func testApprovalStopsShortOfTheTokenLifeBecauseTheServerIssuedItEarlier() throws {
        var late = WatchLoginRouter()
        _ = late.receive(try request(1, at: 1000), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(late.confirm(now: 1029.5), .expired, "within the last seconds the server may already have dropped the token")
        var ok = WatchLoginRouter()
        _ = ok.receive(try request(1, at: 1000), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertNotNil(ok.confirm(now: 1027).approval)
    }

    func testConfirmOfADifferentAccountApprovesNothing() throws {
        var router = WatchLoginRouter()
        _ = router.receive(try request(1, user: 2), accounts: [alice, bob], activeUserId: 1, now: 1001)
        XCTAssertEqual(router.confirm(expectedUserId: 1, now: 1002), .nothingPending)
        XCTAssertTrue(router.hasPrompt, "the mismatched tap left the prompt alone")
        XCTAssertFalse(router.decline(expectedUserId: 1, now: 1002))
        XCTAssertTrue(router.hasPrompt)
        XCTAssertEqual(router.confirm(expectedUserId: 2, now: 1003).approval?.account, bob)
    }

    func testDropStaleHasNoGraceButTheApprovalReserve() throws {
        var router = WatchLoginRouter()
        _ = router.receive(try request(1, at: 1000), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertFalse(router.dropStale(now: 1028), "still approvable")
        XCTAssertTrue(router.dropStale(now: 1029), "a link `confirm` would refuse is not presented")
        XCTAssertFalse(router.hasPrompt)
    }

    func testDiscardPendingClearsThePromptOnly() throws {
        var router = WatchLoginRouter()
        _ = router.receive(try request(1, at: 1000), accounts: [alice], activeUserId: 1, now: 1001)
        router.discardPending()
        XCTAssertFalse(router.hasPrompt)
        XCTAssertEqual(router.receive(try request(2, at: 1002), accounts: [alice], activeUserId: 1, now: 1003), .prompt(alice), "no quiet period")
    }
}

final class WatchLoginPresenterTests: XCTestCase {
    private let alice = WatchLoginAccount(userId: 1, name: "Alice")
    private let bob = WatchLoginAccount(userId: 2, name: "Bob")

    private func request(_ n: Int, user: Int64? = nil, at: TimeInterval = 1000) throws -> WatchLoginRequest {
        let bytes = Data((0 ..< 32).map { UInt8(($0 + n) % 250 + 1) })
        let token = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return try XCTUnwrap(WatchLoginRequest(link: "tg://login?token=" + token, userId: user, issuedAt: at))
    }

    private func deadline(_ issuedAt: TimeInterval) -> TimeInterval {
        return issuedAt + WatchLoginMessage.maximumAge + WatchLoginRouter.expiryGrace
    }

    private let expiry1: TimeInterval = 1000 + WatchLoginMessage.maximumAge + WatchLoginRouter.expiryGrace

    func testForegroundPromptPresentsOnce() throws {
        var p = WatchLoginPresenter(inForeground: true)
        XCTAssertEqual(p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001), [.scheduleExpiry(at: expiry1), .presentAlert(alice)])
    }

    func testRefreshAroundExpiryKeepsTheAlertWithoutANewOne() throws {
        var p = WatchLoginPresenter(inForeground: true)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        let actions = p.linkReceived(try request(2, at: 1030.3), accounts: [alice], activeUserId: 1, now: 1030.4)
        XCTAssertEqual(actions, [.scheduleExpiry(at: deadline(1030.3))])
        XCTAssertEqual(p.timerFired(now: 1036), [.scheduleExpiry(at: deadline(1030.3))], "the re-armed deadline is later: nothing taken down")
    }

    func testBackgroundSoundOnlyOncePerSequence() throws {
        var p = WatchLoginPresenter(inForeground: false)
        XCTAssertEqual(p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001), [.scheduleExpiry(at: expiry1), .postNotification(alice, sound: true)])
        XCTAssertEqual(p.linkReceived(try request(2, at: 1030.3), accounts: [alice], activeUserId: 1, now: 1030.4), [.scheduleExpiry(at: deadline(1030.3))])
        XCTAssertEqual(p.linkReceived(try request(3, at: 1060), accounts: [alice], activeUserId: 1, now: 1060.1), [.scheduleExpiry(at: 1100)])
    }

    func testBackgroundReplacedNeverReposts() throws {
        var p = WatchLoginPresenter(inForeground: false)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        for (n, t) in [(2, 1030.0), (3, 1060.0), (4, 1090.0)] {
            let actions = p.linkReceived(try request(n, at: t), accounts: [alice], activeUserId: 1, now: t + 0.1)
            XCTAssertFalse(actions.contains(where: { if case .postNotification = $0 { return true } else { return false } }), "a refresh leaves the notification alone")
        }
    }

    func testAlertUpThenBackgroundedRefreshThenForegroundShowsNothingNew() throws {
        var p = WatchLoginPresenter(inForeground: true)
        XCTAssertEqual(p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001), [.scheduleExpiry(at: expiry1), .presentAlert(alice)])
        p.backgrounded()
        XCTAssertEqual(p.linkReceived(try request(2, at: 1030), accounts: [alice], activeUserId: 1, now: 1030.1), [.scheduleExpiry(at: deadline(1030))])
        XCTAssertEqual(p.foregrounded(now: 1031), [], "the alert is still up for this account")
    }

    func testNewBackgroundPromptDismissesTheAlertBeforePosting() throws {
        var p = WatchLoginPresenter(inForeground: true)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        p.backgrounded()
        XCTAssertEqual(p.linkReceived(try request(2, at: 1100), accounts: [alice], activeUserId: 1, now: 1100.1), [.dismissAlert, .scheduleExpiry(at: 1140), .postNotification(alice, sound: true)])
    }

    func testNoEventOrderApprovesWithoutASignInTap() throws {
        enum Event: CaseIterable { case link, timer, foreground, background, notNowOtherAccount }
        func run(_ order: [Event], inForeground: Bool) throws {
            var p = WatchLoginPresenter(inForeground: inForeground)
            var now: TimeInterval = 1000
            var n = 0
            for event in order {
                now += 7
                var actions: [WatchLoginPresenter.Action] = []
                switch event {
                case .link:
                    n += 1
                    actions = p.linkReceived(try request(n, at: now), accounts: [alice], activeUserId: 1, now: now + 0.1)
                case .timer: actions = p.timerFired(now: now)
                case .foreground: actions = p.foregrounded(now: now)
                case .background: p.backgrounded()
                case .notNowOtherAccount: actions = p.notNowTapped(shown: bob, now: now)
                }
                for action in actions {
                    if case .approve = action {
                        XCTFail("approved without a Sign In tap: \(order)")
                    }
                }
            }
        }
        let events = Event.allCases
        for a in events { for b in events { for c in events { for d in events {
            try run([a, b, c, d], inForeground: true)
            try run([a, b, c, d], inForeground: false)
        } } } }
    }

    func testTimerTakesTheNotificationDownAndTheNextSequenceSoundsAgain() throws {
        var p = WatchLoginPresenter(inForeground: false)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(p.timerFired(now: expiry1 + 0.1), [.removeNotification])
        XCTAssertEqual(p.timerFired(now: expiry1 + 0.2), [], "nothing left to take down")
        XCTAssertEqual(p.linkReceived(try request(2, at: 1100), accounts: [alice], activeUserId: 1, now: 1100.1), [.scheduleExpiry(at: 1140), .postNotification(alice, sound: true)])
    }

    func testForegroundPresentsTheWaitingPromptAndRemovesTheNotification() throws {
        var p = WatchLoginPresenter(inForeground: false)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(p.foregrounded(now: 1010), [.removeNotification, .presentAlert(alice)])
        XCTAssertEqual(p.foregrounded(now: 1011), [], "already shown")
    }

    func testForegroundWithAStaleLinkTakesDownInsteadOfPresenting() throws {
        var p = WatchLoginPresenter(inForeground: false)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        // Past the approval reserve but before the grace ends: the watch may still be refreshing, so no message.
        XCTAssertEqual(p.foregrounded(now: 1032), [.removeNotification])
        XCTAssertFalse(p.router.hasPrompt)
    }

    func testForegroundJustBeforeTheReserveIsPresented() throws {
        var p = WatchLoginPresenter(inForeground: false)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(p.foregrounded(now: 1027), [.removeNotification, .presentAlert(alice)])
    }

    func testForegroundInTheReserveDropsSilentlyAndTheRefreshPresentsOnce() throws {
        var p = WatchLoginPresenter(inForeground: false)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(p.foregrounded(now: 1029), [.removeNotification])
        XCTAssertEqual(p.linkReceived(try request(2, at: 1030.3), accounts: [alice], activeUserId: 1, now: 1030.6), [.scheduleExpiry(at: deadline(1030.3)), .presentAlert(alice)])
    }

    func testForegroundSoonAfterTheDeadSayExpired() throws {
        var p = WatchLoginPresenter(inForeground: false)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(p.foregrounded(now: expiry1 + 1), [.removeNotification, .showExpiredMessage])
        XCTAssertEqual(p.foregrounded(now: expiry1 + 2), [], "once")
    }

    func testForegroundHoursLaterSaysNothing() throws {
        var p = WatchLoginPresenter(inForeground: false)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(p.foregrounded(now: 1001 + 3600), [.removeNotification])
    }

    func testExpiredNoticeWindowEdges() throws {
        for (now, message) in [(expiry1 + WatchLoginPresenter.expiredNoticeWindow, true), (expiry1 + WatchLoginPresenter.expiredNoticeWindow + 1, false)] {
            var p = WatchLoginPresenter(inForeground: false)
            _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
            XCTAssertEqual(p.foregrounded(now: now), [.removeNotification] + (message ? [.showExpiredMessage] : []))
        }
    }

    func testRefreshRightAfterAnExpiredTapDoesNotStackAnAlert() throws {
        var p = WatchLoginPresenter(inForeground: true)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(p.signInTapped(shown: alice, now: 1033), [.showExpiredMessage])
        XCTAssertEqual(p.linkReceived(try request(2, at: 1033), accounts: [alice], activeUserId: 1, now: 1034), [], "held back: replaced silently")
        XCTAssertFalse(p.router.hasPrompt)
        XCTAssertEqual(p.signInTapped(shown: alice, now: 1034.5), [], "nothing to approve")
    }

    func testHoldbackEndsAndDoesNotApplyToAnotherAccount() throws {
        var p = WatchLoginPresenter(inForeground: true)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(p.signInTapped(shown: alice, now: 1033), [.showExpiredMessage])
        let later = 1033 + WatchLoginPresenter.expiredHoldback + 0.5
        XCTAssertEqual(p.linkReceived(try request(2, at: later), accounts: [alice], activeUserId: 1, now: later), [.scheduleExpiry(at: deadline(later)), .presentAlert(alice)])
        var q = WatchLoginPresenter(inForeground: true)
        _ = q.linkReceived(try request(1), accounts: [alice, bob], activeUserId: 1, now: 1001)
        _ = q.signInTapped(shown: alice, now: 1033)
        XCTAssertEqual(q.linkReceived(try request(2, user: 2, at: 1033), accounts: [alice, bob], activeUserId: 1, now: 1034), [.scheduleExpiry(at: deadline(1033)), .presentAlert(bob)])
    }

    func testSignInApprovesTheShownAccountsNewestLink() throws {
        var p = WatchLoginPresenter(inForeground: true)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        _ = p.linkReceived(try request(2, at: 1010), accounts: [alice], activeUserId: 1, now: 1011)
        let actions = p.signInTapped(shown: alice, now: 1012)
        XCTAssertEqual(actions.count, 1)
        guard case let .approve(approval)? = actions.first else {
            return XCTFail("expected approve")
        }
        XCTAssertEqual(approval.request, try request(2, at: 1010))
        XCTAssertEqual(p.signInTapped(shown: alice, now: 1013), [], "once")
    }

    func testSignInOfAnAlertForAnotherAccountApprovesNothing() throws {
        var p = WatchLoginPresenter(inForeground: true)
        _ = p.linkReceived(try request(1, user: 2), accounts: [alice, bob], activeUserId: 1, now: 1001)
        XCTAssertEqual(p.signInTapped(shown: alice, now: 1002), [])
        XCTAssertTrue(p.router.hasPrompt)
        XCTAssertEqual(p.notNowTapped(shown: alice, now: 1002), [])
        XCTAssertTrue(p.router.hasPrompt)
    }

    func testStaleTapSaysExpiredAndApprovesNothing() throws {
        var p = WatchLoginPresenter(inForeground: true)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(p.signInTapped(shown: alice, now: 1033), [.showExpiredMessage])
        XCTAssertFalse(p.router.hasPrompt)
    }

    func testNotNowDeclinesAndRemovesTheNotification() throws {
        var p = WatchLoginPresenter(inForeground: false)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(p.notNowTapped(shown: alice, now: 1002), [.removeNotification, .sendDecline])
        XCTAssertEqual(p.linkReceived(try request(2, at: 1030), accounts: [alice], activeUserId: 1, now: 1031), [])
    }

    func testIgnoredLinkWithNoPendingPromptTakesStaleUIDown() throws {
        var p = WatchLoginPresenter(inForeground: true)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        // The old prompt is past its grace; the new link names an account this phone does not have.
        XCTAssertEqual(p.linkReceived(try request(2, user: 9, at: 1100), accounts: [alice], activeUserId: 1, now: 1101), [.dismissAlert])
    }

    func testNewPromptAfterADroppedOneDismissesTheOldAlertFirst() throws {
        var p = WatchLoginPresenter(inForeground: true)
        _ = p.linkReceived(try request(1), accounts: [alice], activeUserId: 1, now: 1001)
        XCTAssertEqual(p.linkReceived(try request(2, at: 1100), accounts: [alice], activeUserId: 1, now: 1101), [.dismissAlert, .scheduleExpiry(at: 1140), .presentAlert(alice)])
    }
}
