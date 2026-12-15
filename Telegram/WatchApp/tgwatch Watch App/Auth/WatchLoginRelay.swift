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
/// so no stale tokens queue up). The phone decides; the watch never learns whether it was approved except by TDLib
/// moving on. Neither the link nor the token is logged or journaled.
@MainActor
final class WatchLoginRelay {
    static let shared = WatchLoginRelay(transport: WCSessionLoginTransport())

    private let transport: WatchLoginTransport
    private let now: () -> TimeInterval
    private var latest: WatchLoginRequest?

    init(transport: WatchLoginTransport, now: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }) {
        self.transport = transport
        self.now = now
    }

    /// A new `waitOtherDeviceConfirmation` link. `userId` is the account this watch had signed in before.
    func relay(link: String, userId: Int64?) {
        guard let request = WatchLoginRequest(link: link, userId: userId, issuedAt: now()) else {
            WatchEventJournal.shared.record("login relay", "link not usable")
            return
        }
        latest = request
        send(request)
    }

    /// The login screen is gone (signed in, or another state): nothing left to send.
    func clear() {
        latest = nil
    }

    /// WatchConnectivity finished activating: send what was waiting.
    func sessionActivated() {
        if let latest { send(latest) }
    }

    private func send(_ request: WatchLoginRequest) {
        guard request.isFresh(now: now()) else { return }
        guard transport.isActivated else {
            return
        }
        let live = transport.isReachable
        transport.deliver(request.dictionary, live: live)
        WatchEventJournal.shared.record("login relay", live ? "sent live" : "left for the phone")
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
