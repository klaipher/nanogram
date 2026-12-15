import Foundation
import TelegramCore
import TelegramUIPreferences

public let newsFeedAppConfigurationKey = "news_feed"

/// Who may use the feed, as the app config's `news_feed` says (Nanogram does not gate News on it any more, see
/// `isNewsFeedEnabled`; the value is for diagnostics and tests). The server applies the same rule to every `feed.*`
/// method: `premium` answers `PREMIUM_ACCOUNT_REQUIRED` to an account without Telegram Premium, `disabled` answers
/// `ACCESS_DENIED`.
public enum NewsFeedAccess: Equatable {
    /// `enabled`: every account.
    case enabled
    /// `premium`: accounts with Telegram Premium only.
    case premium
    /// `disabled`: no account.
    case disabled
}

/// `news_feed` as the server sent it; nil when it is missing, of another type or an unknown string.
public func newsFeedAccess(appConfiguration: AppConfiguration) -> NewsFeedAccess? {
    guard let data = appConfiguration.data, let value = data[newsFeedAppConfigurationKey] as? String else {
        return nil
    }
    switch value {
    case "enabled":
        return .enabled
    case "premium":
        return .premium
    case "disabled":
        return .disabled
    default:
        return nil
    }
}

/// Whether News is shown (the tab, Add to News) and its feeds (`feed.getFeed`, `feed.getForYou`), the events and the
/// background work are on. Never while the feed API is parked (`newsFeedApiIsAvailable`). Nanogram (owner decision
/// 2026-12-15): News is for EVERY account, whatever the server's `news_feed` says (`enabled`, `premium`, `disabled`,
/// missing) and Premium or not; the one switch is Settings ▸ Nanogram Features ▸ News (`NanogramFeaturesSettings.news`,
/// on by default). Off, the tab is not built, nothing is requested or reported and no background run touches the feed;
/// the feed's caches stay as they are. A server that does refuse an account (`PREMIUM_ACCOUNT_REQUIRED`,
/// `ACCESS_DENIED`) is met by News's own error states, not by hiding it. `apiIsAvailable` and `isSwitchedOn` are
/// parameters only so tests can pin either input.
public func isNewsFeedEnabled(apiIsAvailable: Bool = newsFeedApiIsAvailable, isSwitchedOn: Bool = NanogramFeaturesSettings.newsIsSwitchedOn) -> Bool {
    return apiIsAvailable && isSwitchedOn
}
