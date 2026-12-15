import Foundation
import UIKit
import ObjectiveC
import SwiftSignalKit
import Postbox

/// Items of installed packs, shared by every chat of one account. Each chat built its own ~22k items for the same packs
/// (202,383 items created for 9 channel opens in one recording, 22,487 alive). An item is a function of its pack entry
/// and its fingerprint (file, icon, tint), so a chat asks here and gets the instance another chat already built whenever
/// the fingerprint is equal; a changed file, icon or tint builds a new one.
///
/// Lifetime: the cache lives while any panel signal is subscribed and for `keepAliveSeconds` after the last one, and is
/// emptied at once on a memory warning. While it lives it keeps only what the last pass of some subscribed signal asked
/// for (the rule `EmojiItemReuseCache` uses), so a variant nobody asks for any more does not stay behind.
/// Everything removed is released off the calling thread: thousands of items are freed on a utility queue, not on main.
final class EmojiSharedItemCache<Key: Hashable, Fingerprint: Equatable, Value> {
    private struct Entry {
        let fingerprint: Fingerprint
        let value: Value
    }

    /// One per panel signal (one per `emojiInputData` call). It remembers the keys of that signal's last pass.
    final class Session {
        fileprivate var keys = Set<Key>()
        fileprivate var subscriptions = 0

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

    private func releaseOffCaller(_ removed: [Key: Entry]) {
        if removed.isEmpty {
            return
        }
        self.release({
            withExtendedLifetime(removed) {
            }
        })
    }

    func removeAll() {
        self.lock.lock()
        let removed = self.entries
        self.entries = [:]
        self.lock.unlock()
        self.releaseOffCaller(removed)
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

    func removeUser(_ session: Session) {
        self.lock.lock()
        var removed: [Key: Entry] = [:]
        if session.subscriptions > 0 {
            session.subscriptions -= 1
            self.userCount = max(0, self.userCount - 1)
            if session.subscriptions == 0 {
                session.keys = []
                self.activeSessions[ObjectIdentifier(session)] = nil
                if !self.activeSessions.isEmpty {
                    removed = self.pruneLocked()
                }
            }
        }
        var generation: Int?
        if self.userCount == 0 {
            self.releaseGeneration += 1
            generation = self.releaseGeneration
        }
        self.lock.unlock()
        self.releaseOffCaller(removed)

        if let generation {
            self.schedule(self.keepAliveSeconds, { [weak self] in
                self?.releaseIfUnused(generation: generation)
            })
        }
    }

    /// The pass of `session` is complete: `keys` are what it asked for. Entries that no subscribed signal's last pass
    /// asked for are dropped.
    func commitPass(_ session: Session, keys: Set<Key>) {
        self.lock.lock()
        var removed: [Key: Entry] = [:]
        if session.subscriptions > 0 {
            session.keys = keys
            removed = self.pruneLocked()
        }
        self.lock.unlock()
        self.releaseOffCaller(removed)
    }

    // The lock must be held.
    private func pruneLocked() -> [Key: Entry] {
        var wanted = Set<Key>()
        for session in self.activeSessions.values {
            wanted.formUnion(session.keys)
        }
        var removed: [Key: Entry] = [:]
        for key in self.entries.keys where !wanted.contains(key) {
            removed[key] = self.entries[key]
        }
        for key in removed.keys {
            self.entries[key] = nil
        }
        return removed
    }

    private func releaseIfUnused(generation: Int) {
        self.lock.lock()
        var removed: [Key: Entry] = [:]
        if self.releaseGeneration == generation && self.userCount == 0 {
            removed = self.entries
            self.entries = [:]
        }
        self.lock.unlock()
        self.releaseOffCaller(removed)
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

// ---- Postbox binding (the part above has no dependency on Postbox)

typealias EmojiPanelSharedItemCache = EmojiSharedItemCache<EmojiPanelItemKey, EmojiPanelItemFingerprint, EmojiPagerContentComponent.Item>

private var emojiPanelSharedItemCacheKey: UInt8 = 0

extension Postbox {
    /// One cache per account: it goes with the account's database.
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
