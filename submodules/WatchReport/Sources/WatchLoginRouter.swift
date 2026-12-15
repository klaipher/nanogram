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

    private var pending: Approval?
    private var lastToken: Data?
    private var quietUntil: TimeInterval = 0

    public init() {
    }

    public var hasPrompt: Bool {
        return self.pending != nil
    }

    /// A prompt whose link has expired is dropped; true when there was one. The caller takes its alert down.
    @discardableResult
    public mutating func expire(now: TimeInterval) -> Bool {
        guard let pending = self.pending, !pending.request.isFresh(now: now) else {
            return false
        }
        self.pending = nil
        return true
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
        // A prompt that outlived its link must not block the new one.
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

    /// The person tapped "Sign in". `.expired` when the link ran out meanwhile: the watch shows a new one and asks again.
    public mutating func confirm(now: TimeInterval) -> Confirmation {
        guard let pending = self.pending else {
            return .nothingPending
        }
        self.pending = nil
        guard pending.request.isFresh(now: now) else {
            return .expired
        }
        self.lastToken = pending.request.token
        return .approved(pending)
    }

    /// The person tapped "Not now" (or the alert went away): stay quiet for a few minutes.
    public mutating func decline(now: TimeInterval) {
        self.lastToken = self.pending?.request.token ?? self.lastToken
        self.pending = nil
        self.quietUntil = now + WatchLoginMessage.declineQuietPeriod
    }
}
