import Foundation
import UserNotifications

/// The one short-log line that ends every notification request: what was handed back, whether it was a call, how
/// long the request took and whether the system's time ran out. The short log (`critlog-*.txt`) is kept in every
/// build, the full log only when logging to file is on, so without this line the extension's short log never said
/// how a push ended. No content and no ids beyond the random episode.
enum NotificationServiceOutcome {
    enum Ending {
        case completed
        case timeExpired
    }

    enum Delivered: String {
        /// Nothing was handed back.
        case nothing
        /// The extension produced nothing; the server's own alert went out.
        case serverAlert = "server alert"
        /// Empty content, which iOS drops (notification filtering entitlement): a service push, or a
        /// call handed to CallKit or not rung.
        case silent
        /// Content the extension made.
        case alert
    }

    static func delivered(generated: Bool, result: UNNotificationContent?) -> Delivered {
        guard let result else {
            return .nothing
        }
        if !generated {
            return .serverAlert
        }
        if isEmpty(result) {
            return .silent
        }
        return .alert
    }

    static func isEmpty(_ content: UNNotificationContent) -> Bool {
        return content.title.isEmpty && content.subtitle.isEmpty && content.body.isEmpty
    }

    /// Whether what was handed back is a ringing call. A call handed to CallKit or not rung hands back empty
    /// content without the marker; the handler reports those itself (`NotificationContent.isCallPush`).
    static func isCall(deliveredUserInfo: [AnyHashable: Any]?) -> Bool {
        guard let deliveredUserInfo else {
            return false
        }
        return IncomingCallPushPresentation.isIncomingCall(userInfo: deliveredUserInfo)
    }

    /// The short-log line that starts every request, before its databases are opened. A report pairs it with the
    /// outcome line by the episode: a start with no outcome is a request whose process was killed or crashed first.
    /// The database opens that used to mark a request's start are counted, not written, in the extension's short log.
    static func startLine(episode: String) -> String {
        return "NotificationService \(episode) started"
    }

    static func line(episode: String, ending: Ending, delivered: Delivered, isCall: Bool, duration: Double) -> String {
        var line = "NotificationService \(episode) outcome: \(delivered.rawValue)"
        if isCall {
            line += ", call"
        }
        line += " after " + String(format: "%.2f", duration) + " s"
        if case .timeExpired = ending {
            line += ", time expired"
        }
        return line
    }
}
