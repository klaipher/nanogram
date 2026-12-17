import Foundation

/// Bounds the bytes all uploads of the process hold in flight at once. Nanogram-only.
///
/// Every part in flight holds about three copies of its bytes (the request closure, the request buffer, the engine's
/// copy), so an album of ten big videos with a window of 8 x 512 KB each would pin about 120 MB. The budget is the size
/// of the shared multiplexer pool (12 x 512 KB). An upload asks before it starts a part; one that holds nothing in flight
/// always gets its first part (never starved, never deadlocked), whatever the budget says. An upload refused a part
/// leaves a wake-up, called when any bytes are released.
// The lock guards every mutable field. Wake callbacks only dispatch onto the owning upload queue.
final class UploadByteBudget: @unchecked Sendable {
    static let defaultLimit = 12 * 512 * 1024
    static let shared = UploadByteBudget(limit: UploadByteBudget.defaultLimit)

    private let limit: Int
    private let lock = NSLock()
    private var used = 0
    private var nextWaiterId: Int64 = 0
    private var waiters: [Int64: () -> Void] = [:]

    init(limit: Int) {
        self.limit = limit
    }

    var usedBytes: Int {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.used
    }

    func newWaiterId() -> Int64 {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        self.nextWaiterId += 1
        return self.nextWaiterId
    }

    /// Takes `bytes` if they fit, or always when the caller holds no bytes yet (`holdsNothing`). When refused, `wake`
    /// is kept for `waiterId` (replacing an earlier one) and called once, outside the lock, after the next release.
    func reserve(bytes: Int, holdsNothing: Bool, waiterId: Int64, wake: @escaping () -> Void) -> Bool {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        if holdsNothing || self.used + bytes <= self.limit {
            self.used += bytes
            self.waiters.removeValue(forKey: waiterId)
            return true
        }
        self.waiters[waiterId] = wake
        return false
    }

    func release(bytes: Int) {
        if bytes <= 0 {
            return
        }
        self.lock.lock()
        self.used = max(0, self.used - bytes)
        let wakes = Array(self.waiters.values)
        self.waiters.removeAll()
        self.lock.unlock()
        for wake in wakes {
            wake()
        }
    }

    func forget(waiterId: Int64) {
        self.lock.lock()
        self.waiters.removeValue(forKey: waiterId)
        self.lock.unlock()
    }
}
