import Foundation
import SwiftSignalKit

/// How a chat's online count (`messages.getOnlines`, groups of more than 50 members) is asked: every `interval` while
/// something shows it, and not at all while nothing does (owner decision 2026-12-02: a forum list asked it every 30 s for
/// as long as the screen existed, under a chat, in the background). Foundation and SwiftSignalKit only, so its rules run in
/// the host tests (`TemporaryCachedPeerDataManagerHostTests`).
public enum RecentOnlinePolling {
    /// The wait between an answer and the next request while the count is shown.
    public static let interval: Double = 30.0

    /// The wait before the first request when the count is shown again: none for a count never asked, asked `interval`
    /// or longer ago, or asked "later" than `now` (the clock went back); otherwise what is left of the interval, so a
    /// return within it asks nothing new until the interval ends. Times in seconds of one clock (the manager's
    /// `CFAbsoluteTimeGetCurrent`).
    public static func delayBeforeNextRequest(lastRequestTime: Double?, now: Double) -> Double {
        guard let lastRequestTime else {
            return 0.0
        }
        let elapsed = now - lastRequestTime
        if elapsed < 0.0 || elapsed >= interval {
            return 0.0
        }
        return interval - elapsed
    }

    /// `fetch` after `initialDelay` (at once for 0), then again `interval` after each answer, until disposed.
    public static func poll<T>(_ fetch: Signal<T, NoError>, initialDelay: Double, interval: Double, queue: Queue) -> Signal<T, NoError> {
        let cycle = (fetch |> then(Signal<T, NoError>.complete() |> delay(interval, queue: queue))) |> restart
        if initialDelay <= 0.0 {
            return cycle
        }
        return Signal<T, NoError>.complete() |> delay(initialDelay, queue: queue) |> then(cycle)
    }

    /// `source` (the count, nil while unknown) subscribed only while `isShown` is true, so its requests stop while hidden.
    /// Nil first, so a title combined with it draws before it is shown; then the known counts while shown. Hidden, the
    /// last count stays (nothing is emitted), and a new subscription's unknown first value does not blank it.
    public static func whileShown<T>(_ source: Signal<T?, NoError>, isShown: Signal<Bool, NoError>) -> Signal<T?, NoError> {
        return Signal<T?, NoError>.single(nil)
        |> then(
            isShown
            |> distinctUntilChanged
            |> mapToSignal { isShown -> Signal<T?, NoError> in
                if isShown {
                    return source |> filter { $0 != nil }
                } else {
                    return .never()
                }
            }
        )
    }
}
