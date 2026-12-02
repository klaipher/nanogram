import Foundation

/// A post's age as the feed shows it: "now", "30s", "6m", "1h", "3d", then a date.
public enum NewsCompactTime: Equatable {
    /// Under a second, or a timestamp ahead of the clock.
    case now
    case seconds(Int32)
    case minutes(Int32)
    case hours(Int32)
    case days(Int32)
    /// Older than a week: the date of `timestamp`.
    case date(Int32)
}

/// The first second after `now` at which `newsCompactTime(timestamp:now:)` reads differently, so a row can sleep until
/// then instead of polling: the next second under a minute, the next whole minute, hour or day after that; nil once
/// it shows a date (or when the moment is past the end of Int32 time).
public func newsCompactTimeNextChange(timestamp: Int32, now: Int32) -> Int32? {
    let timestampValue = Int64(timestamp)
    let nowValue = Int64(now)
    let delta = nowValue - timestampValue
    let next: Int64
    if delta < 60 {
        // "now" (also for a timestamp ahead of the clock) lasts until a second has passed; then every second counts.
        next = max(nowValue, timestampValue) + 1
    } else if delta < 60 * 60 {
        next = timestampValue + (delta / 60 + 1) * 60
    } else if delta < 24 * 60 * 60 {
        next = timestampValue + (delta / (60 * 60) + 1) * 60 * 60
    } else if delta < 7 * 24 * 60 * 60 {
        next = timestampValue + (delta / (24 * 60 * 60) + 1) * 24 * 60 * 60
    } else {
        return nil
    }
    return Int32(exactly: next)
}

public func newsCompactTime(timestamp: Int32, now: Int32) -> NewsCompactTime {
    let delta = max(0, now - timestamp)
    if delta == 0 {
        return .now
    }
    if delta < 60 {
        return .seconds(delta)
    }
    if delta < 60 * 60 {
        return .minutes(delta / 60)
    }
    if delta < 24 * 60 * 60 {
        return .hours(delta / (60 * 60))
    }
    if delta < 7 * 24 * 60 * 60 {
        return .days(delta / (24 * 60 * 60))
    }
    return .date(timestamp)
}
