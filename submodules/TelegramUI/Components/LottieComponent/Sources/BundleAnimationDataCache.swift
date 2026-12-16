import Foundation
import UIKit

/// Keeps the bytes of small bundled animations in memory. A chat open rebuilt the record button's `anim_videoToMic`
/// from the bundle every time (8 reads in an 80 s device trace, r1215 IOS-IO-2). Only animations up to
/// `maximumEntrySize` bytes are kept and at most `maximumEntryCount` of them, so large stickers never stay resident.
final class BundleAnimationDataCache {
    static let shared = BundleAnimationDataCache()

    let maximumEntrySize: Int
    let maximumEntryCount: Int
    private let lock = NSLock()
    private var entries: [String: Data] = [:]
    /// Keys from the least to the most recently used.
    private var order: [String] = []
    private var memoryWarningObserver: NSObjectProtocol?

    init(maximumEntrySize: Int = 128 * 1024, maximumEntryCount: Int = 16) {
        self.maximumEntrySize = maximumEntrySize
        self.maximumEntryCount = maximumEntryCount
        self.memoryWarningObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil, using: { [weak self] _ in
            self?.removeAll()
        })
    }

    deinit {
        if let observer = self.memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// The cached bytes for `key`, or the result of `load` (kept when small enough; the least recently used entry goes first when full; all go on a memory warning). A nil result is not remembered.
    func data(forKey key: String, load: () -> Data?) -> Data? {
        self.lock.lock()
        let cached = self.entries[key]
        if cached != nil, let index = self.order.firstIndex(of: key) {
            self.order.remove(at: index)
            self.order.append(key)
        }
        self.lock.unlock()
        if let cached = cached {
            return cached
        }
        guard let loaded = load() else {
            return nil
        }
        if loaded.count <= self.maximumEntrySize {
            self.lock.lock()
            if self.entries[key] == nil, self.entries.count >= self.maximumEntryCount, let oldest = self.order.first {
                self.order.removeFirst()
                self.entries[oldest] = nil
            }
            self.entries[key] = loaded
            self.order.removeAll(where: { $0 == key })
            self.order.append(key)
            self.lock.unlock()
        }
        return loaded
    }

    func removeAll() {
        self.lock.lock()
        self.entries.removeAll()
        self.order.removeAll()
        self.lock.unlock()
    }
}
