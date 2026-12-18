import Foundation

final class StaticGlassCache<Key: Hashable, Value> {
    private struct Entry {
        let value: Value
        let bytes: Int
        var use: UInt64
    }

    private let byteLimit: Int
    private let countLimit: Int
    private var entries: [Key: Entry] = [:]
    private var use: UInt64 = 0
    private(set) var byteCount = 0

    init(byteLimit: Int, countLimit: Int) {
        self.byteLimit = byteLimit
        self.countLimit = countLimit
    }

    func value(for key: Key) -> Value? {
        guard let index = self.entries.index(forKey: key) else {
            return nil
        }
        self.use &+= 1
        self.entries.values[index].use = self.use
        return self.entries.values[index].value
    }

    func insert(_ value: Value, for key: Key, bytes: Int) {
        guard bytes > 0, bytes <= self.byteLimit, self.countLimit > 0 else {
            return
        }
        if let previous = self.entries.removeValue(forKey: key) {
            self.byteCount -= previous.bytes
        }
        while self.byteCount > self.byteLimit - bytes || self.entries.count >= self.countLimit {
            guard let oldest = self.entries.min(by: { $0.value.use < $1.value.use }) else {
                return
            }
            self.entries.removeValue(forKey: oldest.key)
            self.byteCount -= oldest.value.bytes
        }
        self.use &+= 1
        self.entries[key] = Entry(value: value, bytes: bytes, use: self.use)
        self.byteCount += bytes
    }

    func removeAll() {
        self.entries.removeAll()
        self.byteCount = 0
    }
}
