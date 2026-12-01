import Foundation

/// Formats a chat-list row's last-message timestamp, Telegram-style. Pure: the caller passes
/// `now` (the view passes `Date()`), so the result is deterministic in tests.
///
/// - same calendar day as `now` (or future) → locale short time ("9:45 AM" / "09:45")
/// - yesterday → "Yesterday"
/// - 2–6 days ago → short weekday ("Mon")
/// - 7+ days ago → locale short date ("5/12/26")
func chatListTimestamp(_ unixSeconds: Int, now: Date, calendar: Calendar = .current) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(unixSeconds))
    let startOfDate = calendar.startOfDay(for: date)
    let startOfNow = calendar.startOfDay(for: now)
    let dayDiff = calendar.dateComponents([.day], from: startOfDate, to: startOfNow).day ?? 0

    let locale = calendar.locale ?? .current
    switch dayDiff {
    case ...0:
        return CachedFormatters.date(.shortTime, calendar: calendar, locale: locale).string(from: date)
    case 1:
        return "Yesterday"
    case 2...6:
        return CachedFormatters.date(.template("EEE"), calendar: calendar, locale: locale).string(from: date)
    default:
        return CachedFormatters.date(.shortDate, calendar: calendar, locale: locale).string(from: date)
    }
}

/// Compact relative age for the chat-list row corner, WhatsApp-style, so a long name keeps
/// its width: "now", "12m", "3h", "2d", "3w", then a short month/day for anything older.
/// Pure: the caller passes `now`.
func chatListCornerTimestamp(_ unixSeconds: Int, now: Date, calendar: Calendar = .current) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(unixSeconds))
    let seconds = max(0, Int(now.timeIntervalSince(date)))
    if seconds < 60 { return "now" }
    if seconds < 3600 { return "\(seconds / 60)m" }
    if seconds < 86400 { return "\(seconds / 3600)h" }
    let days = seconds / 86400
    if days < 7 { return "\(days)d" }
    if days < 28 { return "\(days / 7)w" }
    // Nanogram: the shared formatter cache (47e287a01), not a new DateFormatter per row.
    return CachedFormatters.date(.template("MMMd"), calendar: calendar, locale: calendar.locale ?? .current).string(from: date)
}
