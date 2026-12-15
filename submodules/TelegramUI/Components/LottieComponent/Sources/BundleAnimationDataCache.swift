import Foundation

/// Keeps the bytes of small bundled animations in memory. A chat open rebuilt the record button's `anim_videoToMic`
/// from the bundle every time (8 reads in an 80 s device trace, r1215 IOS-IO-2). Only animations up to
/// `maximumEntrySize` bytes are kept and at most `maximumEntryCount` of them, so large stickers never stay resident.
final class BundleAnimationDataCache {
    static let shared = BundleAnimationDataCache()

    let maximumEntrySize: Int
    let maximumEntryCount: Int
    private let lock = NSLock()
    private var entries: [String: Data] = [:]

    init(maximumEntrySize: Int = 128 * 1024, maximumEntryCount: Int = 16) {
        self.maximumEntrySize = maximumEntrySize
        self.maximumEntryCount = maximumEntryCount
    }

    /// The cached bytes for `key`, or the result of `load` (kept when small enough). A nil result is not remembered.
    func data(forKey key: String, load: () -> Data?) -> Data? {
        self.lock.lock()
        let cached = self.entries[key]
        self.lock.unlock()
        if let cached = cached {
            return cached
        }
        guard let loaded = load() else {
            return nil
        }
        if loaded.count <= self.maximumEntrySize {
            self.lock.lock()
            if self.entries.count < self.maximumEntryCount || self.entries[key] != nil {
                self.entries[key] = loaded
            }
            self.lock.unlock()
        }
        return loaded
    }

    func removeAll() {
        self.lock.lock()
        self.entries.removeAll()
        self.lock.unlock()
    }
}
