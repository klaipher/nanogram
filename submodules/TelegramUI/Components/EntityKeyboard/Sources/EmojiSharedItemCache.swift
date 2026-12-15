import Foundation
import UIKit
import ObjectiveC
import SwiftSignalKit
import TelegramCore

/// Items of installed packs, shared by every chat of one account. Each chat built its own ~22k items for the same packs
/// (202,383 items created for 9 channel opens in one recording, 22,487 alive). An item is a function of its pack entry
/// and its fingerprint (file, icon, tint), so a chat asks here and gets the instance another chat already built whenever
/// the fingerprint is equal; a changed file, icon or tint builds a new one.
///
/// Lifetime: the cache lives while any panel signal is subscribed and for `keepAliveSeconds` after the last one, and is
/// emptied at once on a memory warning. While it lives it keeps only what the last pass of some subscribed signal asked
/// for (the rule `EmojiItemReuseCache` uses), so a variant nobody asks for any more does not stay behind.
/// Everything removed is released off the calling thread: thousands of items are freed on a utility queue, not on main.
///
/// Threads: `removeUser` runs on whatever thread disposes the subscription, often main, so it does O(1) work (it clears the
/// session and schedules the prune on the utility queue). A prune never runs under the lock: it takes copy-on-write
/// snapshots under the lock, computes outside, and locks again only to remove entries that are still unwanted. The full prune
/// waits until every active session has committed a pass once: a signal that has not reached its first pass has not asked
/// for its keys yet, and must not see the entries it would reuse (kept alive from an earlier chat) dropped by another one.
final class EmojiSharedItemCache<Key: Hashable, Fingerprint: Equatable, Value> {
    private struct Entry {
        let fingerprint: Fingerprint
        let value: Value
    }

    /// One per panel signal (one per `emojiInputData` call). It remembers the keys of that signal's last pass.
    final class Session {
        fileprivate var keys = Set<Key>()
        fileprivate var subscriptions = 0
        /// Whether the signal has finished a pass since it was (re)subscribed.
        fileprivate var hasCommitted = false

        init() {
        }
    }

    typealias Schedule = (_ delay: Double, _ work: @escaping () -> Void) -> Void
    typealias Release = (_ work: @escaping () -> Void) -> Void

    private let lock = NSLock()
    private var entries: [Key: Entry] = [:]
    private var activeSessions: [ObjectIdentifier: Session] = [:]
    private var userCount = 0
    private var releaseGeneration = 0
    private var prunePending = false
    private let keepAliveSeconds: Double
    private let schedule: Schedule
    private let release: Release
    private var memoryWarningObserver: NSObjectProtocol?

    /// `schedule` runs the delayed emptying and `release` frees removed entries; both are injectable so tests need no
    /// clock and no queue.
    init(
        keepAliveSeconds: Double = 20.0,
        observesMemoryWarnings: Bool = true,
        schedule: @escaping Schedule = { delay, work in
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay, execute: work)
        },
        release: @escaping Release = { work in
            DispatchQueue.global(qos: .utility).async(execute: work)
        }
    ) {
        self.keepAliveSeconds = keepAliveSeconds
        self.schedule = schedule
        self.release = release
        if observesMemoryWarnings {
            self.memoryWarningObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil, using: { [weak self] _ in
                self?.removeAll()
            })
        }
    }

    deinit {
        if let memoryWarningObserver = self.memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    var count: Int {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.entries.count
    }

    var currentUserCount: Int {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.userCount
    }

    /// Holds what is to be freed, so that the release closure is the only owner once the caller's variable is emptied.
    private final class ReleaseBox<T> {
        var value: T?

        init(_ value: T) {
            self.value = value
        }
    }

    /// Moves `value` into the release closure (the caller's variable is set to `empty`), so the last reference is dropped by
    /// the closure on the release queue and never by the calling thread.
    private func releaseOffCaller<T>(_ value: inout T, empty: T) {
        let box = ReleaseBox(value)
        value = empty
        self.release({
            box.value = nil
        })
    }

    func removeAll() {
        self.lock.lock()
        var removed = self.entries
        self.entries = [:]
        self.lock.unlock()
        if !removed.isEmpty {
            self.releaseOffCaller(&removed, empty: [:])
        }
    }

    /// The shared value for the key when its fingerprint is equal, otherwise a new one (which replaces the old entry).
    /// The key counts as asked for by `session` at once, so a pass in progress is not pruned by another signal's commit.
    func value(for key: Key, fingerprint: Fingerprint, session: Session, make: () -> Value) -> Value {
        self.lock.lock()
        session.keys.insert(key)
        if let entry = self.entries[key], entry.fingerprint == fingerprint {
            let value = entry.value
            self.lock.unlock()
            return value
        }
        self.lock.unlock()
        let value = make()
        self.lock.lock()
        self.entries[key] = Entry(fingerprint: fingerprint, value: value)
        self.lock.unlock()
        return value
    }

    func addUser(_ session: Session) {
        self.lock.lock()
        session.subscriptions += 1
        self.activeSessions[ObjectIdentifier(session)] = session
        self.userCount += 1
        self.releaseGeneration += 1
        self.lock.unlock()
    }

    /// O(1): no entry is looked at here. The session's keys are cleared and moved to the release queue, and the prune of what
    /// nobody wants any more runs on the utility queue, or with the next pass of another signal.
    func removeUser(_ session: Session) {
        self.lock.lock()
        var droppedKeys = Set<Key>()
        var needsPrune = false
        if session.subscriptions > 0 {
            session.subscriptions -= 1
            self.userCount = max(0, self.userCount - 1)
            if session.subscriptions == 0 {
                swap(&droppedKeys, &session.keys)
                session.hasCommitted = false
                self.activeSessions[ObjectIdentifier(session)] = nil
                if !self.activeSessions.isEmpty && !self.prunePending {
                    self.prunePending = true
                    needsPrune = true
                }
            }
        }
        var generation: Int?
        if self.userCount == 0 {
            self.releaseGeneration += 1
            generation = self.releaseGeneration
        }
        self.lock.unlock()
        if !droppedKeys.isEmpty {
            self.releaseOffCaller(&droppedKeys, empty: [])
        }

        if needsPrune {
            self.schedule(0.0, { [weak self] in
                self?.runScheduledPrune()
            })
        }
        if let generation {
            self.schedule(self.keepAliveSeconds, { [weak self] in
                self?.releaseIfUnused(generation: generation)
            })
        }
    }

    /// The pass of `session` is complete: `keys` are what it asked for. Entries that no subscribed signal's last pass
    /// asked for are dropped, once every active signal has committed a pass; before that only what this session itself
    /// stopped asking for is dropped.
    func commitPass(_ session: Session, keys: Set<Key>) {
        self.lock.lock()
        guard session.subscriptions > 0 else {
            self.lock.unlock()
            return
        }
        let previousKeys = session.keys
        session.keys = keys
        session.hasCommitted = true
        self.lock.unlock()
        self.prune(own: (previousKeys, keys))
    }

    private func runScheduledPrune() {
        self.lock.lock()
        self.prunePending = false
        self.lock.unlock()
        self.prune(own: nil)
    }

    /// Never holds the lock for more than the snapshots and the removal itself.
    private func prune(own: (old: Set<Key>, new: Set<Key>)?) {
        self.lock.lock()
        if self.activeSessions.isEmpty {
            // Nobody subscribed any more: the entries wait for the keep-alive release.
            self.lock.unlock()
            return
        }
        // Copy-on-write snapshots: O(1) per set, the work below happens outside the lock.
        var sessionKeys: [Set<Key>] = []
        var allCommitted = true
        for session in self.activeSessions.values {
            sessionKeys.append(session.keys)
            if !session.hasCommitted {
                allCommitted = false
            }
        }
        var entriesSnapshot = allCommitted ? self.entries : [:]
        self.lock.unlock()

        var wanted = Set<Key>()
        for keys in sessionKeys {
            wanted.formUnion(keys)
        }
        var candidates: [Key] = []
        if allCommitted {
            for key in entriesSnapshot.keys where !wanted.contains(key) {
                candidates.append(key)
            }
        } else if let own {
            for key in own.old where !own.new.contains(key) && !wanted.contains(key) {
                candidates.append(key)
            }
        }
        // The snapshot must not outlive the scan: if it were the last owner of an entry removed below, the calling thread
        // would free it.
        entriesSnapshot = [:]
        if candidates.isEmpty {
            return
        }

        self.lock.lock()
        var removed: [Key: Entry] = [:]
        for key in candidates {
            guard self.entries[key] != nil else {
                continue
            }
            // A pass that started after the snapshot asked for it: it stays.
            var isWanted = false
            for session in self.activeSessions.values where session.keys.contains(key) {
                isWanted = true
                break
            }
            if !isWanted {
                removed[key] = self.entries.removeValue(forKey: key)
            }
        }
        self.lock.unlock()
        if !removed.isEmpty {
            self.releaseOffCaller(&removed, empty: [:])
        }
    }

    private func releaseIfUnused(generation: Int) {
        self.lock.lock()
        var removed: [Key: Entry] = [:]
        if self.releaseGeneration == generation && self.userCount == 0 {
            removed = self.entries
            self.entries = [:]
        }
        self.lock.unlock()
        if !removed.isEmpty {
            self.releaseOffCaller(&removed, empty: [:])
        }
    }
}

/// Counts a subscription as a user of the shared item cache for as long as it is subscribed.
func usingSharedItemCache<Key: Hashable, Fingerprint: Equatable, Value, T, E>(_ cache: EmojiSharedItemCache<Key, Fingerprint, Value>, session: EmojiSharedItemCache<Key, Fingerprint, Value>.Session) -> (Signal<T, E>) -> Signal<T, E> {
    return { signal in
        return Signal<T, E> { subscriber in
            cache.addUser(session)
            let disposable = signal.start(next: { value in
                subscriber.putNext(value)
            }, error: { error in
                subscriber.putError(error)
            }, completed: {
                subscriber.putCompletion()
            })
            return ActionDisposable {
                disposable.dispose()
                cache.removeUser(session)
            }
        }
    }
}

// ---- Account binding (the part above has no dependency on TelegramCore)

typealias EmojiPanelSharedItemCache = EmojiSharedItemCache<EmojiPanelItemKey, EmojiPanelItemFingerprint, EmojiPagerContentComponent.Item>

private var emojiPanelSharedItemCacheKey: UInt8 = 0

extension Account {
    /// One cache per account: it lives as long as the account object.
    var emojiPanelSharedItemCache: EmojiPanelSharedItemCache {
        let holder = self
        objc_sync_enter(holder)
        defer {
            objc_sync_exit(holder)
        }
        if let current = objc_getAssociatedObject(holder, &emojiPanelSharedItemCacheKey) as? EmojiPanelSharedItemCache {
            return current
        }
        let created = EmojiPanelSharedItemCache()
        objc_setAssociatedObject(holder, &emojiPanelSharedItemCacheKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }
}

func usingEmojiPanelSharedItemCache<T, E>(_ cache: EmojiPanelSharedItemCache, session: EmojiPanelSharedItemCache.Session) -> (Signal<T, E>) -> Signal<T, E> {
    return usingSharedItemCache(cache, session: session)
}
