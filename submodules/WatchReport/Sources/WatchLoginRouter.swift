public import Foundation

/// An account signed in on the phone, as the login prompt names it.
public struct WatchLoginAccount: Equatable, Sendable {
    public let userId: Int64
    public let name: String

    public init(userId: Int64, name: String) {
        self.userId = userId
        self.name = name
    }
}

/// What to do with a login request from the watch. The only way to an approval is `confirm`, which the person's tap on
/// the "Sign in Apple Watch?" alert calls: `receive` never approves anything. Main queue only.
public struct WatchLoginRouter {
    public enum Ignored: Equatable, Sendable {
        case stale
        case noAccount
        /// The watch's account is not signed in on this phone.
        case unknownAccount
        case duplicate
        /// Another account's prompt is on screen.
        case busy
        /// The person said "Not now" a moment ago.
        case declined
        /// Every phone account is already signed in on the watch (Add Account there): nothing to offer.
        case alreadyOnWatch
    }

    /// What the person's tap on "Sign in" amounts to.
    public enum Confirmation: Equatable, Sendable {
        case approved(Approval)
        /// The link expired before the tap: nothing was approved; the watch shows a new one.
        case expired
        case nothingPending

        public var approval: Approval? {
            if case let .approved(approval) = self {
                return approval
            }
            return nil
        }
    }

    public enum Decision: Equatable, Sendable {
        /// Show the alert for this account.
        case prompt(WatchLoginAccount)
        /// The alert is already up: it now approves this newer link.
        case replaced
        case ignore(Ignored)
    }

    public struct Approval: Equatable, Sendable {
        public let request: WatchLoginRequest
        public let account: WatchLoginAccount
    }

    /// How long after its link went stale a prompt stays up, so the refreshed link the watch sends about when the old
    /// one expires (token refresh plus transfer latency, a slow watch clock) replaces it silently; larger than the clock
    /// skew allowed. A tap in the grace only ever gets the expired message, `confirm` still wants a fresh link.
    public static let expiryGrace: TimeInterval = WatchLoginMessage.clockSkew + 5

    private var pending: Approval?
    private var lastToken: Data?
    private var quietUntil: TimeInterval = 0

    public init() {
    }

    public var hasPrompt: Bool {
        return self.pending != nil
    }

    /// When the pending prompt is to be taken down if nothing newer replaced it (its link's end plus the grace).
    public var expiresAt: TimeInterval? {
        return self.pending.map { $0.request.issuedAt + WatchLoginMessage.maximumAge + Self.expiryGrace }
    }

    /// The prompt is dropped once its link is older than the lifetime plus the grace; true when there was one. The
    /// caller takes its alert down.
    @discardableResult
    public mutating func expire(now: TimeInterval) -> Bool {
        guard let expiresAt = self.expiresAt, now > expiresAt else {
            return false
        }
        self.pending = nil
        return true
    }

    /// Drops the prompt as soon as its link could not be approved any more (the approval reserve counts, no grace): the
    /// app came back to the front and must not show a prompt whose "Sign in" tap would only say expired.
    @discardableResult
    public mutating func dropStale(now: TimeInterval) -> Bool {
        guard let pending = self.pending, !pending.request.isFresh(now: now, reserve: WatchLoginMessage.approvalReserve) else {
            return false
        }
        self.pending = nil
        return true
    }

    /// Forgets the pending prompt without declining or approving it (no quiet period).
    public mutating func discardPending() {
        self.pending = nil
    }

    /// The account of the pending prompt.
    public var pendingAccount: WatchLoginAccount? {
        return self.pending?.account
    }

    /// `activeUserId` is the phone's current account, used when the watch does not know its own. Accounts the
    /// watch already has (`request.watchUserIds`) are never offered; a watch with none (a fresh install) takes any.
    public mutating func receive(_ request: WatchLoginRequest, accounts allAccounts: [WatchLoginAccount], activeUserId: Int64?, now: TimeInterval) -> Decision {
        guard request.isFresh(now: now) else {
            return .ignore(.stale)
        }
        guard !allAccounts.isEmpty else {
            return .ignore(.noAccount)
        }
        // A prompt that outlived its link and the grace must not block the new one.
        self.expire(now: now)
        let accounts = allAccounts.filter { !request.watchUserIds.contains($0.userId) }
        guard !accounts.isEmpty else {
            return .ignore(.alreadyOnWatch)
        }
        let wanted = request.userId ?? activeUserId.flatMap { id in accounts.contains(where: { $0.userId == id }) ? id : nil } ?? accounts[0].userId
        guard let account = accounts.first(where: { $0.userId == wanted }) else {
            return .ignore(.unknownAccount)
        }
        guard request.token != self.lastToken, request.token != self.pending?.request.token else {
            return .ignore(.duplicate)
        }
        if let pending = self.pending {
            guard pending.account == account else {
                return .ignore(.busy)
            }
            self.pending = Approval(request: request, account: account)
            return .replaced
        }
        guard now >= self.quietUntil else {
            return .ignore(.declined)
        }
        self.pending = Approval(request: request, account: account)
        return .prompt(account)
    }

    /// The person tapped "Sign in" on the alert shown for `expectedUserId` (nil: any). A different pending account
    /// (the alert is not the one on screen any more) approves nothing. `.expired` when the link ran out meanwhile: the
    /// watch shows a new one and asks again.
    public mutating func confirm(expectedUserId: Int64? = nil, now: TimeInterval) -> Confirmation {
        guard let pending = self.pending, expectedUserId.map({ $0 == pending.account.userId }) ?? true else {
            return .nothingPending
        }
        self.pending = nil
        guard pending.request.isFresh(now: now, reserve: WatchLoginMessage.approvalReserve) else {
            return .expired
        }
        self.lastToken = pending.request.token
        return .approved(pending)
    }

    /// The person tapped "Not now" on the alert shown for `expectedUserId` (nil: any): stay quiet for a few minutes.
    /// False, and nothing changed, when the pending prompt is for another account.
    @discardableResult
    public mutating func decline(expectedUserId: Int64? = nil, now: TimeInterval) -> Bool {
        if let pending = self.pending, let expected = expectedUserId, expected != pending.account.userId {
            return false
        }
        defer {
            self.quietUntil = now + WatchLoginMessage.declineQuietPeriod
        }
        self.lastToken = self.pending?.request.token ?? self.lastToken
        self.pending = nil
        return true
    }
}
