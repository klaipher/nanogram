import Foundation
import UIKit
import ObjectiveC
import SwiftSignalKit
import Postbox

/// Items of installed packs, shared by every chat of one account. Each chat built its own ~22k items for the same packs
/// (202,383 items created for 9 channel opens in one recording, 22,487 alive). An item is a function of its pack entry
/// and its fingerprint (file, icon, tint), so a chat asks here and gets the instance another chat already built whenever
/// the fingerprint is equal; a changed file, icon or tint builds a new one. The cache lives while any panel signal is
/// subscribed and for `keepAliveSeconds` after the last one, and is emptied at once on a memory warning.
final class EmojiSharedItemCache<Key: Hashable, Fingerprint: Equatable, Value> {
    private struct Entry {
        let fingerprint: Fingerprint
        let value: Value
    }

    private let lock = NSLock()
    private var entries: [Key: Entry] = [:]
    private var userCount = 0
    private var releaseGeneration = 0
    private let keepAliveSeconds: Double
    private var memoryWarningObserver: NSObjectProtocol?

    init(keepAliveSeconds: Double = 20.0, observesMemoryWarnings: Bool = true) {
        self.keepAliveSeconds = keepAliveSeconds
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

    func removeAll() {
        self.lock.lock()
        let removed = self.entries
        self.entries = [:]
        self.lock.unlock()
        withExtendedLifetime(removed) {
        }
    }

    /// The shared value for the key when its fingerprint is equal, otherwise a new one (which replaces the old entry).
    func value(for key: Key, fingerprint: Fingerprint, make: () -> Value) -> Value {
        self.lock.lock()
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

    func addUser() {
        self.lock.lock()
        self.userCount += 1
        self.releaseGeneration += 1
        self.lock.unlock()
    }

    func removeUser() {
        self.lock.lock()
        self.userCount = max(0, self.userCount - 1)
        var generation: Int?
        if self.userCount == 0 {
            self.releaseGeneration += 1
            generation = self.releaseGeneration
        }
        self.lock.unlock()

        if let generation {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + self.keepAliveSeconds, execute: { [weak self] in
                self?.releaseIfUnused(generation: generation)
            })
        }
    }

    private func releaseIfUnused(generation: Int) {
        self.lock.lock()
        var removed: [Key: Entry]?
        if self.releaseGeneration == generation && self.userCount == 0 {
            removed = self.entries
            self.entries = [:]
        }
        self.lock.unlock()
        withExtendedLifetime(removed) {
        }
    }
}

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

/// Counts a subscription as a user of the account's shared item cache for as long as it is subscribed.
func usingEmojiPanelSharedItemCache<T, E>(_ cache: EmojiPanelSharedItemCache) -> (Signal<T, E>) -> Signal<T, E> {
    return { signal in
        return Signal<T, E> { subscriber in
            cache.addUser()
            let disposable = signal.start(next: { value in
                subscriber.putNext(value)
            }, error: { error in
                subscriber.putError(error)
            }, completed: {
                subscriber.putCompletion()
            })
            return ActionDisposable {
                disposable.dispose()
                cache.removeUser()
            }
        }
    }
}
