public import Foundation

// One-tap re-login of the watch from the iPhone: what the watch (on its QR login screen) hands the phone, and the
// checks both sides run on it. Compiled into the watch app and the phone's WatchReport module. The token is a login
// secret for a minute: it is never logged and never put in a journal.

public enum WatchLoginMessage {
    /// The watch's sendMessage / application context: marks a login request and carries its fields.
    public static let requestKey = "nanogram.watchLogin.request"
    public static let linkKey = "nanogram.watchLogin.link"
    public static let userIdKey = "nanogram.watchLogin.userId"
    public static let issuedAtKey = "nanogram.watchLogin.issuedAt"
    /// A QR login token lives about 30 s on Telegram's side; the phone ignores a request older than this.
    public static let maximumAge: TimeInterval = 30
    /// The two clocks are synced, but not to the second.
    public static let clockSkew: TimeInterval = 5
    /// After "Not now" the phone stays quiet for this long (the watch refreshes its link every ~30 s).
    public static let declineQuietPeriod: TimeInterval = 5 * 60
}

public struct WatchLoginRequest: Equatable, Sendable {
    public let link: String
    /// The account the watch had signed in before, when it knows.
    public let userId: Int64?
    /// Unix seconds, the watch's clock, when TDLib produced the link.
    public let issuedAt: TimeInterval
    /// The decoded token of `link`.
    public let token: Data

    /// Nil unless `link` is a `tg://login?token=<base64url>` link with a plausible token.
    public init?(link: String, userId: Int64?, issuedAt: TimeInterval) {
        guard issuedAt.isFinite, let token = WatchLoginRequest.token(fromLink: link) else {
            return nil
        }
        if let userId, userId <= 0 {
            return nil
        }
        self.link = link
        self.userId = userId
        self.issuedAt = issuedAt
        self.token = token
    }

    public init?(dictionary: [String: Any]) {
        guard dictionary[WatchLoginMessage.requestKey] != nil,
              let link = dictionary[WatchLoginMessage.linkKey] as? String,
              let issuedAt = dictionary[WatchLoginMessage.issuedAtKey] as? Double else {
            return nil
        }
        self.init(link: link, userId: (dictionary[WatchLoginMessage.userIdKey] as? NSNumber)?.int64Value, issuedAt: issuedAt)
    }

    public var dictionary: [String: Any] {
        var result: [String: Any] = [
            WatchLoginMessage.requestKey: true,
            WatchLoginMessage.linkKey: link,
            WatchLoginMessage.issuedAtKey: issuedAt,
        ]
        if let userId {
            result[WatchLoginMessage.userIdKey] = NSNumber(value: userId)
        }
        return result
    }

    /// Fresh enough to approve: not older than the token's life, not from the future.
    public func isFresh(now: TimeInterval) -> Bool {
        let age = now - issuedAt
        return age <= WatchLoginMessage.maximumAge && age >= -WatchLoginMessage.clockSkew
    }

    /// The token of a `tg://login?token=...` link (base64url), nil for anything else.
    public static func token(fromLink link: String) -> Data? {
        guard link.utf8.count <= 512, let components = URLComponents(string: link),
              components.scheme?.lowercased() == "tg", components.host?.lowercased() == "login",
              let value = components.queryItems?.first(where: { $0.name == "token" })?.value, !value.isEmpty else {
            return nil
        }
        var base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 {
            base64.append("=")
        }
        guard let data = Data(base64Encoded: base64), data.count >= 8, data.count <= 128 else {
            return nil
        }
        return data
    }
}
