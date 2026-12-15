import OSLog
import XCTest
import WatchKit
@preconcurrency import TDShim
@testable import tgwatch_Watch_App

/// TDLib delivers updates on the client's own serial queue, never on main.
final class CoreTDClientUpdateHandlerTests: XCTestCase {
    func testUpdateDecoderRunsOnTDLibQueueAndDeliversOnMain() {
        let delivered = expectation(description: "update delivered")
        let delivery = TDUpdateDelivery(logger: os.Logger(watchCategory: "test")) { updates in
            XCTAssertTrue(Thread.isMainThread)
            guard updates.count == 1, case .updateAuthorizationState(let upd) = updates[0],
                  case .authorizationStateWaitTdlibParameters = upd.authorizationState else {
                return XCTFail("unexpected updates \(updates)")
            }
            delivered.fulfill()
        }
        let json = #"{"@type":"updateAuthorizationState","authorization_state":{"@type":"authorizationStateWaitTdlibParameters"},"@client_id":1}"#
        DispatchQueue(label: "test.tdlib.update-handler").async {
            delivery.receive(Data(json.utf8), decoder: CoreFixtures.tdlibDecoder())
        }
        wait(for: [delivered], timeout: 2)
    }

    func testUndecodableUpdateIsDropped() {
        let delivered = expectation(description: "nothing delivered")
        delivered.isInverted = true
        let delivery = TDUpdateDelivery(logger: os.Logger(watchCategory: "test")) { _ in delivered.fulfill() }
        DispatchQueue.global().async {
            delivery.receive(Data("not json".utf8), decoder: CoreFixtures.tdlibDecoder())
        }
        wait(for: [delivered], timeout: 0.3)
    }
}

final class CoreTDLibReadyOptionsTests: XCTestCase {
    /// Without the storage optimizer TDLib never deletes a downloaded file.
    func testStorageOptimizerIsTurnedOn() throws {
        let encoder = JSONEncoder()
        let queries = try TDLibReadyOptions.all.map { option -> [String: Any] in
            let data = try encoder.encode(DTO(option, encoder: encoder))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let optimizer = try XCTUnwrap(queries.first { $0["name"] as? String == "use_storage_optimizer" })
        XCTAssertEqual(optimizer["@type"] as? String, "setOption")
        let value = try XCTUnwrap(optimizer["value"] as? [String: Any])
        XCTAssertEqual(value["@type"] as? String, "optionValueBoolean")
        XCTAssertEqual(value["value"] as? Bool, true)
    }
}

@MainActor
final class CoreTDClientSceneTests: XCTestCase {
    private final class Delegate: TDClientLifecycleDelegate {
        func tdClient(_ client: TDClient, didFetchMe me: User) {}
        func tdClient(_ client: TDClient, didDestroyItselfWithReason reason: TDClientDestroyReason) {}
    }

    /// Wrist down with a chat open: an incoming message scrolls into view, but nobody reads it.
    func testOpenChatHoldsReadsWhileSceneIsInactive() async {
        let delegate = Delegate()
        let client = TDClient(account: CoreAccountFixtures.account(), makeClient: { _ in
            fatalError("TDLib is not used here")
        }, delegate: delegate)
        let loader = CoreFakeHistoryLoader()
        let store = CoreFixtures.historyStore(loader: loader)
        client.setActiveHistory(store)

        client.setSceneActive(false)
        store.markVisible(messageId: 10)
        try? await Task.sleep(nanoseconds: 600_000_000)
        let viewedWhileInactive = await loader.viewed
        XCTAssertEqual(viewedWhileInactive, [])

        client.setSceneActive(true)
        let drained = await coreWait { await loader.viewed == [[10]] }
        let viewed = await loader.viewed
        XCTAssertTrue(drained, "\(viewed)")
    }

    func testChatOpenedWhileInactiveStartsHoldingReads() async {
        let delegate = Delegate()
        let client = TDClient(account: CoreAccountFixtures.account(), makeClient: { _ in
            fatalError("TDLib is not used here")
        }, delegate: delegate)
        client.setSceneActive(false)
        let loader = CoreFakeHistoryLoader()
        let store = CoreFixtures.historyStore(loader: loader)
        client.setActiveHistory(store)

        store.markVisible(messageId: 7)
        try? await Task.sleep(nanoseconds: 600_000_000)
        let viewed = await loader.viewed
        XCTAssertEqual(viewed, [])
    }

    func testActiveSceneMarksReadAfterTheDebounce() async {
        let loader = CoreFakeHistoryLoader()
        let store = CoreFixtures.historyStore(loader: loader)
        store.markVisible(messageId: 3)
        store.markVisible(messageId: 4)
        let drained = await coreWait { await loader.viewed == [[3, 4]] }
        let viewed = await loader.viewed
        XCTAssertTrue(drained, "\(viewed)")
    }

    // MARK: Why a session ended (journal detail)

    func testClosingHasItsOwnStateAndIsNotLoggingOut() {
        XCTAssertEqual(mapAuthState(.authorizationStateClosing), .closing)
        XCTAssertEqual(mapAuthState(.authorizationStateLoggingOut), .loggingOut)
        XCTAssertEqual(AuthState.closing.logDescription, "closing")
    }

    /// Telegram revoking the key: TDLib reports loggingOut on its own, the app asked for nothing.
    func testRevokeIsJournaledAsLeavingReady() {
        let detail = authLossDetail(previous: .ready, new: .loggingOut, accountHadUser: true, requestedByApp: false)
        XCTAssertEqual(detail, "left ready -> loggingOut, not requested by the app")
    }

    /// An ordinary close (account switch, add, removal) and our own logOut journal nothing.
    func testCloseAndLogOutRequestedByTheAppJournalNothing() {
        XCTAssertNil(authLossDetail(previous: .ready, new: .closing, accountHadUser: true, requestedByApp: true))
        XCTAssertNil(authLossDetail(previous: .closing, new: .closed, accountHadUser: true, requestedByApp: true))
        XCTAssertNil(authLossDetail(previous: .ready, new: .loggingOut, accountHadUser: true, requestedByApp: true))
    }

    /// A close TDLib starts by itself is handled by the unexpected-close path, not reported as Telegram ending the session.
    func testUnrequestedCloseIsNotASessionEndByTelegram() {
        XCTAssertNil(authLossDetail(previous: .ready, new: .closing, accountHadUser: true, requestedByApp: false))
        XCTAssertNil(authLossDetail(previous: .ready, new: .closed, accountHadUser: true, requestedByApp: false))
    }

    /// A failed logOut()/close() while TDLib is already ending the client keeps the teardown flag: the `closed` is not unexpected.
    func testFailedTeardownCallKeepsTheFlagOnlyWhileTdlibIsEndingTheClient() {
        for state in [AuthState.loggingOut, .closing, .closed] {
            XCTAssertTrue(teardownStillApplies(after: state), "\(state)")
        }
        for state in [AuthState.ready, .starting, .waitPhoneNumber] {
            XCTAssertFalse(teardownStillApplies(after: state), "\(state)")
        }
    }

    /// The id the relay and the "login required again" journal use: the registry copy at creation, then the fetched one.
    func testKnownUserIdStartsFromTheAccountAndFollowsGetMe() {
        var known = KnownUserId(initial: nil)
        XCTAssertNil(known.value)
        XCTAssertFalse(known.hadUser)
        known.fetched(4242)
        XCTAssertEqual(known.value, 4242)
        XCTAssertTrue(known.hadUser)
        var seeded = KnownUserId(initial: 7)
        XCTAssertEqual(seeded.value, 7)
        seeded.fetched(8)
        XCTAssertEqual(seeded.value, 8)
    }

    func testAuthLossDetailFlagsQrLoginOfAKnownAccount() {
        let detail = authLossDetail(previous: .starting, new: .waitPhoneNumber, accountHadUser: true, requestedByApp: false)
        XCTAssertEqual(detail, "login required again for an account that had signed in")
    }

    func testAuthLossDetailIsNilForOrdinaryTransitions() {
        XCTAssertNil(authLossDetail(previous: .starting, new: .waitPhoneNumber, accountHadUser: false, requestedByApp: false))
        XCTAssertNil(authLossDetail(previous: .waitTdlibParameters, new: .ready, accountHadUser: true, requestedByApp: false))
        XCTAssertNil(authLossDetail(previous: .ready, new: .ready, accountHadUser: true, requestedByApp: false))
    }

    // MARK: What TDClient.handle does on each state change

    private func effects(_ previous: AuthState, _ new: AuthState, requested: Bool = false, hadUser: Bool = true, attempts: Int = 0) -> AuthTransitionEffects {
        AuthTransitionEffects.make(previous: previous, new: new, requestedByApp: requested, accountHadUser: hadUser, restartAttemptsMade: attempts)
    }

    /// The app's own close() (account switch): closing, then closed. Nothing is journaled, restarted or destroyed.
    func testAppRequestedCloseSchedulesNothing() {
        let closing = effects(.ready, .closing, requested: true)
        XCTAssertNil(closing.loss)
        XCTAssertFalse(closing.armWatchdog)
        XCTAssertTrue(closing.cancelWatchdog, "a slow close must not end in destroy()")
        XCTAssertTrue(closing.dropStores)
        let closed = effects(.closing, .closed, requested: true)
        XCTAssertFalse(closed.scheduleRestart)
        XCTAssertFalse(closed.journalNotRecreated)
        XCTAssertNil(closed.loss)
    }

    func testAppRequestedLogOutAndWatchdogDestroyJournalAndRestartNothing() {
        let loggingOut = effects(.ready, .loggingOut, requested: true)
        XCTAssertNil(loggingOut.loss)
        XCTAssertTrue(loggingOut.armWatchdog, "TDLib's own loggingOut still gets the watchdog")
        XCTAssertFalse(effects(.loggingOut, .closed, requested: true).scheduleRestart, "destroy() leads to closed: no recreation of a deleted database")
    }

    func testRevokeJournalsAndArmsTheWatchdog() {
        let revoke = effects(.ready, .loggingOut)
        XCTAssertEqual(revoke.loss, .sessionEndedByTelegram("left ready -> loggingOut, not requested by the app"))
        XCTAssertTrue(revoke.armWatchdog)
        XCTAssertFalse(revoke.cancelWatchdog)
        XCTAssertTrue(revoke.dropStores)
    }

    func testTDLibSelfCloseSchedulesExactlyOneRestart() {
        XCTAssertFalse(effects(.ready, .closing).scheduleRestart, "only closed restarts")
        XCTAssertTrue(effects(.closing, .closed).scheduleRestart)
        let second = effects(.closing, .closed, attempts: 1)
        XCTAssertFalse(second.scheduleRestart)
        XCTAssertTrue(second.journalNotRecreated)
    }

    func testRevokedKeyLandingOnQrIsJournaledAndOffersTheLoginToThePhone() {
        let qr = effects(.starting, .waitPhoneNumber)
        XCTAssertEqual(qr.loss, .loginRequiredAgain("login required again for an account that had signed in"))
        XCTAssertNil(effects(.starting, .waitPhoneNumber, hadUser: false).loss)
        let link = effects(.waitPhoneNumber, .waitOtherDeviceConfirmation(link: "tg://login?token=AAAAAAAAAAAA"))
        XCTAssertTrue(link.relayLogin)
        XCTAssertFalse(link.clearRelay)
    }

    func testAnyNonQrStateClearsTheRelay() {
        for state in [AuthState.ready, .closing, .closed, .loggingOut, .waitPhoneNumber, .waitTdlibParameters] {
            let result = effects(.waitOtherDeviceConfirmation(link: "tg://login?token=AAAAAAAAAAAA"), state)
            XCTAssertTrue(result.clearRelay, "\(state)")
            XCTAssertFalse(result.relayLogin, "\(state)")
        }
    }

    func testOnlyTeardownStatesDropTheStores() {
        XCTAssertFalse(effects(.waitPhoneNumber, .ready).dropStores)
        XCTAssertTrue(effects(.ready, .closed).dropStores)
    }

    // MARK: Unexpected close recovery

    func testUnexpectedCloseRecreatesTheClientOnce() {
        XCTAssertTrue(ClientRestartPolicy.shouldRestart(requestedByApp: false, attemptsMade: 0))
        XCTAssertFalse(ClientRestartPolicy.shouldRestart(requestedByApp: false, attemptsMade: 1), "one retry, then the closed screen")
    }

    func testClosesTheAppAskedForNeverRestart() {
        XCTAssertFalse(ClientRestartPolicy.shouldRestart(requestedByApp: true, attemptsMade: 0))
    }

    func testRestartBackoffGrowsAndIsBounded() {
        XCTAssertEqual(ClientRestartPolicy.backoff(attempt: 1), .seconds(2))
        XCTAssertGreaterThan(ClientRestartPolicy.backoff(attempt: 2), ClientRestartPolicy.backoff(attempt: 1))
        XCTAssertLessThanOrEqual(ClientRestartPolicy.backoff(attempt: 50), .seconds(30))
    }

    // MARK: Session snapshot on ready

    func testActiveSessionsQueryIsTDLibsJSON() throws {
        let data = try GetActiveSessionsQuery().make(with: "e1")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["@type"] as? String, "getActiveSessions")
        XCTAssertEqual(object["@extra"] as? String, "e1")
    }

    func testSnapshotKeepsOnlyTheCurrentSessionsDatesAndTtl() {
        let json = """
        {"@type":"sessions","inactive_session_ttl_days":7,"sessions":[
          {"@type":"session","id":"1","is_current":false,"log_in_date":1700000000,"last_active_date":1700000100,
           "ip_address":"203.0.113.9","location":"Somewhere","device_model":"iPhone","application_name":"Other"},
          {"@type":"session","id":"2","is_current":true,"log_in_date":1765000000,"last_active_date":1765400000,
           "ip_address":"198.51.100.7","location":"Elsewhere","device_model":"Apple Watch","application_name":"Nanogram"}
        ]}
        """
        let text = ActiveSessionsSnapshot.summary(from: Data(json.utf8), launchKind: "background")
        XCTAssertEqual(text, "launch background, logged in 2025-12-06T05:46:40Z, last active 2025-12-10T20:53:20Z, inactive ttl 7 days")
        for secret in ["203.0.113.9", "198.51.100.7", "Somewhere", "Elsewhere", "Apple Watch", "Nanogram", "iPhone"] {
            XCTAssertFalse(text.contains(secret))
        }
    }

    func testSnapshotWithoutACurrentSessionOrWithAnError() {
        let none = #"{"@type":"sessions","inactive_session_ttl_days":30,"sessions":[]}"#
        XCTAssertEqual(ActiveSessionsSnapshot.summary(from: Data(none.utf8), launchKind: "foreground"),
                       "launch foreground, no current session in the list, inactive ttl 30 days")
        let error = #"{"@type":"error","code":401,"message":"AUTH_KEY_UNREGISTERED"}"#
        XCTAssertEqual(ActiveSessionsSnapshot.summary(from: Data(error.utf8), launchKind: "foreground"),
                       "launch foreground, request failed with code 401")
        XCTAssertEqual(ActiveSessionsSnapshot.summary(from: Data("x".utf8), launchKind: "foreground"),
                       "launch foreground, unreadable response")
    }

    func testLaunchKindNamesTheApplicationState() {
        XCTAssertEqual(LaunchKind.describe(.active), "foreground")
        XCTAssertEqual(LaunchKind.describe(.inactive), "inactive")
        XCTAssertEqual(LaunchKind.describe(.background), "background")
    }
}
