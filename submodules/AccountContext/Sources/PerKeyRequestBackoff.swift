import Foundation

/// One request at a time per key, and a wait between attempts for the same key that doubles: for requests a screen
/// sends again whenever it is laid out or scrolled while their answer has not arrived yet (a chat's message translations
/// and fact-checks, owner decision 2026-12-02).
///
/// A key is in flight from `begin` to `finish`, and `begin` leaves it out meanwhile. Each finished attempt that did not
/// help makes the next one for the same key wait `initialDelay`, then twice that, up to `maximumDelay`: the callers'
/// requests swallow their errors, and an answer that left the message as it was (a fact-check still pending, a
/// translation the server did not return) must not be asked again at once. An attempt that helped (`finish`'s `helped`)
/// forgets the key's attempts: when the key is wanted again later (a translation dropped and asked for again, the
/// language switched away and back) that is a new start, not a retry. A key also names the content it asks about
/// (`ChatTranslationRequestKey`, `ChatFactCheckRequestKey`), so an edited message is another key and never waits for the
/// attempts made for its old content (review 2026-12-03). Pure: the clock is a parameter.
public struct PerKeyRequestBackoff<Key: Hashable> {
    private struct Attempts {
        var count: Int
        var finishedAt: Double
    }

    public let initialDelay: Double
    public let maximumDelay: Double
    private var inFlight = Set<Key>()
    private var attempts: [Key: Attempts] = [:]

    public init(initialDelay: Double, maximumDelay: Double) {
        self.initialDelay = initialDelay
        self.maximumDelay = max(initialDelay, maximumDelay)
    }

    public var recordCount: Int {
        return self.attempts.count
    }

    public func isInFlight(_ key: Key) -> Bool {
        return self.inFlight.contains(key)
    }

    /// When the next attempt for `key` may start, if it has to wait for one.
    public func retryTime(for key: Key) -> Double? {
        guard let attempts = self.attempts[key] else {
            return nil
        }
        return attempts.finishedAt + self.delay(afterAttempts: attempts.count)
    }

    /// `initialDelay * 2^(count - 1)`, at most `maximumDelay`; 0 before the first attempt.
    public func delay(afterAttempts count: Int) -> Double {
        if count <= 0 {
            return 0.0
        }
        var delay = self.initialDelay
        var doublings = count - 1
        while doublings > 0 && delay < self.maximumDelay {
            delay *= 2.0
            doublings -= 1
        }
        return min(delay, self.maximumDelay)
    }

    private func canBegin(_ key: Key, now: Double) -> Bool {
        if self.inFlight.contains(key) {
            return false
        }
        guard let attempts = self.attempts[key] else {
            return true
        }
        if now < attempts.finishedAt {
            // The clock went back: nothing to compare with.
            return true
        }
        return now - attempts.finishedAt >= self.delay(afterAttempts: attempts.count)
    }

    /// The keys that may be requested now, in order and once each, marked in flight.
    public mutating func begin(_ keys: [Key], now: Double) -> [Key] {
        var result: [Key] = []
        for key in keys {
            if self.canBegin(key, now: now) {
                self.inFlight.insert(key)
                result.append(key)
            }
        }
        return result
    }

    /// The request for `keys` (from one `begin`) finished; keys not in flight are ignored. A key in `helped` got what it
    /// asked for, or no longer needs it, and leaves no wait behind; each of the others waits before its next attempt.
    public mutating func finish(_ keys: [Key], helped: Set<Key> = [], now: Double) {
        for key in keys {
            guard self.inFlight.remove(key) != nil else {
                continue
            }
            if helped.contains(key) {
                self.attempts.removeValue(forKey: key)
                continue
            }
            let count = (self.attempts[key]?.count ?? 0) + 1
            self.attempts[key] = Attempts(count: count, finishedAt: now)
        }
        if self.attempts.count > 512 {
            // A record whose wait ended long ago no longer holds anything back; a key that needs asking again after
            // that starts over at `initialDelay`.
            let horizon = 2.0 * self.maximumDelay
            self.attempts = self.attempts.filter { _, attempts in
                return now >= attempts.finishedAt && now - attempts.finishedAt < horizon
            }
        }
    }
}
