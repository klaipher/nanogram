public import Foundation

/// The phone's UI decisions for the watch's login relay, as a pure state machine: events in, actions out. The glue
/// (`WatchLoginApproval` in TelegramUI) only carries the actions out. Main queue only.
///
/// Rules: a refreshed link for the account on screen replaces the prompt silently (no new alert, no new sound); the
/// alert's taps are bound to the account it was shown for; a foregrounded app expires before it presents; the
/// background notification sounds at most once per prompt sequence and is not re-posted for a refresh.
public struct WatchLoginPresenter {
    public enum Action: Equatable, Sendable {
        /// Show the "Sign in Apple Watch?" alert for this account (any alert already up has been dismissed first).
        case presentAlert(WatchLoginAccount)
        case dismissAlert
        /// Post, or replace in place, the local notification.
        case postNotification(WatchLoginAccount, sound: Bool)
        case removeNotification
        /// Tell the watch to stop relaying.
        case sendDecline
        /// Run the approval for this account's session.
        case approve(WatchLoginRouter.Approval)
        /// The tapped link ran out: say so.
        case showExpiredMessage
        /// Call `timerFired` at this time (seconds since 1970) unless re-armed.
        case scheduleExpiry(at: TimeInterval)
    }

    /// A prompt that died while the app was away is reported on return only this long after its deadline; later, the
    /// message would be out of context (the person opened the app for something else).
    public static let expiredNoticeWindow: TimeInterval = 120
    /// After an expired tap, a refreshed link for the same account within this time is dropped, not presented on top
    /// of the expired message.
    public static let expiredHoldback: TimeInterval = 3

    public private(set) var router = WatchLoginRouter()
    private var inForeground: Bool
    /// The account the alert on screen was shown for.
    private var alertAccount: WatchLoginAccount?
    /// The prompt is pending, the app is in the background and the notification stands in for the alert.
    private var awaitingForeground: WatchLoginAccount?
    private var notificationUp = false
    private var soundPlayed = false
    /// The account and time of the last tap that said expired.
    private var expiredTap: (userId: Int64, at: TimeInterval)?

    public init(inForeground: Bool) {
        self.inForeground = inForeground
    }

    public mutating func linkReceived(_ request: WatchLoginRequest, accounts: [WatchLoginAccount], activeUserId: Int64?, now: TimeInterval) -> [Action] {
        var actions: [Action] = []
        let decision = self.router.receive(request, accounts: accounts, activeUserId: activeUserId, now: now)
        switch decision {
        case let .prompt(account):
            if let tap = self.expiredTap, tap.userId == account.userId, now >= tap.at, now - tap.at <= Self.expiredHoldback {
                // The refresh of the link that just ran out: the expired message is up, an alert would stack on it.
                self.router.discardPending()
                return actions + self.takeDown()
            }
            // Whatever was up belongs to a prompt the router dropped.
            actions += self.takeDown()
            actions.append(.scheduleExpiry(at: self.router.expiresAt ?? now))
            if self.inForeground {
                self.alertAccount = account
                actions.append(.presentAlert(account))
            } else {
                self.awaitingForeground = account
                self.notificationUp = true
                actions.append(.postNotification(account, sound: !self.soundPlayed))
                self.soundPlayed = true
            }
        case .replaced:
            // The notification (same title, same account) is left alone: re-posting it would light the phone up again.
            actions.append(.scheduleExpiry(at: self.router.expiresAt ?? now))
        case .ignore:
            if !self.router.hasPrompt {
                actions += self.takeDown()
            }
        }
        return actions
    }

    /// The expiry timer fired.
    public mutating func timerFired(now: TimeInterval) -> [Action] {
        self.router.expire(now: now)
        guard self.router.hasPrompt else {
            return self.takeDown()
        }
        return [.scheduleExpiry(at: self.router.expiresAt ?? now)]
    }

    public mutating func foregrounded(now: TimeInterval) -> [Action] {
        self.inForeground = true
        // Expire first: a link that cannot be approved any more is taken down, never presented.
        let deadline = self.router.expiresAt
        self.router.dropStale(now: now)
        guard self.router.hasPrompt else {
            // A prompt that waited as a notification died unseen (the suspended app could not run its timer): say so,
            // or the tap that opened the app seems to do nothing, but only soon after its deadline. Before it the watch
            // may still be refreshing (the refresh presents the alert); long after it the message is out of context.
            let waited = self.awaitingForeground != nil
            let recent = deadline.map { now > $0 && now <= $0 + Self.expiredNoticeWindow } ?? false
            return self.takeDown() + (waited && recent ? [.showExpiredMessage] : [])
        }
        guard let account = self.awaitingForeground else {
            return []
        }
        self.awaitingForeground = nil
        self.notificationUp = false
        self.alertAccount = account
        return [.removeNotification, .presentAlert(account)]
    }

    public mutating func backgrounded() {
        self.inForeground = false
    }

    /// "Sign in" on the alert shown for `shown`.
    public mutating func signInTapped(shown: WatchLoginAccount, now: TimeInterval) -> [Action] {
        let confirmation = self.router.confirm(expectedUserId: shown.userId, now: now)
        if self.alertAccount == shown {
            self.alertAccount = nil
        }
        var actions: [Action] = []
        switch confirmation {
        case .nothingPending:
            break
        case .expired:
            self.expiredTap = (shown.userId, now)
            actions.append(.showExpiredMessage)
        case let .approved(approval):
            actions.append(.approve(approval))
        }
        if !self.router.hasPrompt {
            actions += self.takeDown()
        }
        return actions
    }

    /// "Not now" on the alert shown for `shown`.
    public mutating func notNowTapped(shown: WatchLoginAccount, now: TimeInterval) -> [Action] {
        if self.alertAccount == shown {
            self.alertAccount = nil
        }
        guard self.router.decline(expectedUserId: shown.userId, now: now) else {
            return []
        }
        return self.takeDown() + [.sendDecline]
    }

    /// Ends the prompt sequence: removes what is up. Nothing when nothing is up.
    private mutating func takeDown() -> [Action] {
        var actions: [Action] = []
        if self.alertAccount != nil {
            actions.append(.dismissAlert)
        }
        if self.notificationUp {
            actions.append(.removeNotification)
        }
        self.alertAccount = nil
        self.awaitingForeground = nil
        self.notificationUp = false
        self.soundPlayed = false
        return actions
    }
}
