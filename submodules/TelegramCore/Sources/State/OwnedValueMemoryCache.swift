import Foundation

/// An in-memory copy of a stored value that is read on every screen open and rewritten rarely (the emoji search
/// categories: one Postbox item-cache read per chat open, r1215 IOS-IO-2). Entries belong to one owner object (the
/// Postbox) and carry the generation they were read at; every write through `invalidate` bumps the generation, so a
/// copy read before a write is never served after it. The owner is held weakly and compared by identity, so an
/// account that was removed never leaks into another one.
final class OwnedValueMemoryCache<Key: Hashable, Value> {
    private struct Entry {
        weak var owner: AnyObject?
        let generation: Int
        let value: Value?
    }

    private let lock = NSLock()
    private var generation = 0
    private var entries: [Key: [Entry]] = [:]

    init() {
    }

    /// The remembered value for `key` and `owner` (`.some(nil)` is a remembered "nothing stored"), or nil if unknown.
    func lookup(owner: AnyObject, key: Key) -> Value?? {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard let list = self.entries[key] else {
            return nil
        }
        for entry in list where entry.owner === owner && entry.generation == self.generation {
            return .some(entry.value)
        }
        return nil
    }

    /// The generation to read the stored value under; call it inside the storage transaction that reads the value.
    func currentGeneration() -> Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.generation
    }

    /// Remembers `value`, read while the generation was `generation`; dropped when a write happened since.
    func store(owner: AnyObject, key: Key, value: Value?, generation: Int) {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard generation == self.generation else {
            return
        }
        var list = (self.entries[key] ?? []).filter { $0.owner != nil && $0.owner !== owner }
        list.append(Entry(owner: owner, generation: generation, value: value))
        self.entries[key] = list
    }

    /// Call inside the transaction that writes the stored value.
    func invalidate() {
        self.lock.lock()
        self.generation += 1
        self.entries.removeAll()
        self.lock.unlock()
    }
}
