import Foundation
import WatchConnectivity

/// What the relay needs from WatchConnectivity; a fake in the tests.
protocol WatchLoginTransport: AnyObject {
    var isActivated: Bool { get }
    var isReachable: Bool { get }
    /// `live`: `sendMessage` (falling back to the application context if it fails); otherwise the application context.
    func deliver(_ message: [String: Any], live: Bool)
}

/// On the QR login screen, hands the iPhone the login link (and each refreshed one) so one tap there signs the watch
/// in. Live `sendMessage` when the phone is reachable, else the application context (only the newest value is kept,
/// so no stale tokens queue up). It relays only while the watch app is frontmost (a send can wake the phone's app, and
/// a signed-out background refresh must not keep doing that) and stops once the phone says Not Now, until the login
/// screen is left or the app comes back to the front. The phone decides; the watch never learns whether it was
/// approved except by TDLib moving on. Neither the link nor the token is logged or journaled.
@MainActor
final class WatchLoginRelay {
    static let shared = WatchLoginRelay(transport: WCSessionLoginTransport(), isSceneActive: false)

    private let transport: WatchLoginTransport
    private let journal: WatchEventJournal
    private let now: () -> TimeInterval
    private var latest: WatchLoginRequest?
    private(set) var isSceneActive: Bool
    private(set) var isDeclined = false

    init(
        transport: WatchLoginTransport,
        journal: WatchEventJournal = .shared,
        isSceneActive: Bool = true,
        now: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }
    ) {
        self.transport = transport
        self.journal = journal
        self.isSceneActive = isSceneActive
        self.now = now
    }

    /// A new `waitOtherDeviceConfirmation` link. `userId` is the account this watch had signed in before;
    /// `watchUserIds` are the other accounts already on the watch, which the phone must not offer again.
    func relay(link: String, userId: Int64?, watchUserIds: [Int64] = []) {
        guard let request = WatchLoginRequest(link: link, userId: userId, watchUserIds: watchUserIds, issuedAt: now()) else {
            journal.record("login relay", "link not usable")
            return
        }
        latest = request
        send(request)
    }

    /// The login screen is gone (signed in, or another state): nothing left to send, and a Not Now is forgotten.
    func clear() {
        latest = nil
        isDeclined = false
    }

    /// The watch app came to the front or left it. Coming back forgets a Not Now and sends the newest link.
    func setSceneActive(_ active: Bool) {
        guard active != isSceneActive else { return }
        isSceneActive = active
        if active {
            isDeclined = false
            if let latest { send(latest) }
        }
    }

    /// The phone said Not Now: no more links for this login screen.
    func phoneDeclined() {
        guard latest != nil, !isDeclined else { return }
        isDeclined = true
        journal.record("login relay", "declined on the phone, stopped")
    }

    /// WatchConnectivity finished activating: send what was waiting.
    func sessionActivated() {
        if let latest { send(latest) }
    }

    private func send(_ request: WatchLoginRequest) {
        guard isSceneActive, !isDeclined else { return }
        guard request.isFresh(now: now()) else { return }
        guard transport.isActivated else {
            return
        }
        let live = transport.isReachable
        transport.deliver(request.dictionary, live: live)
        journal.record("login relay", live ? "sent live" : "left for the phone")
    }
}

final class WCSessionLoginTransport: WatchLoginTransport, @unchecked Sendable {
    var isActivated: Bool { WCSession.isSupported() && WCSession.default.activationState == .activated }
    var isReachable: Bool { isActivated && WCSession.default.isReachable }

    func deliver(_ message: [String: Any], live: Bool) {
        let session = WCSession.default
        if live {
            session.sendMessage(message, replyHandler: nil, errorHandler: { _ in
                try? session.updateApplicationContext(message)
            })
        } else {
            try? session.updateApplicationContext(message)
        }
    }
}
