import Foundation

// Keeps the values built by the previous pass of a rebuild loop, so the next pass hands out the same instances for
// entries that did not change. The emoji panel rebuilds every item of every installed pack whenever any of its inputs
// emits (384,445 items over 52 rebuilds in one recording); a reused item also makes the later `===` shortcut in
// `Item.==` hit, so comparing two panel contents does not walk the items.
//
// An entry is reused only when its fingerprint is equal, so a changed file, icon or tint builds a new value. Only the
// last pass is kept: entries that a pass did not ask for are dropped when it is committed.
final class EmojiItemReuseCache<Key: Hashable, Fingerprint: Equatable, Value> {
    struct Entry {
        let fingerprint: Fingerprint
        let value: Value
    }

    struct Pass {
        private let previous: [Key: Entry]
        private var next: [Key: Entry] = [:]
        private(set) var reusedCount = 0
        private(set) var builtCount = 0

        fileprivate init(previous: [Key: Entry]) {
            self.previous = previous
            self.next.reserveCapacity(previous.count)
        }

        fileprivate var entries: [Key: Entry] {
            return self.next
        }

        /// The keys this pass asked for.
        var keys: Set<Key> {
            return Set(self.next.keys)
        }

        mutating func value(for key: Key, fingerprint: Fingerprint, make: () -> Value) -> Value {
            if let entry = self.next[key], entry.fingerprint == fingerprint {
                // The same key twice in a pass (a duplicate entry): share the value.
                self.reusedCount += 1
                return entry.value
            }
            if let entry = self.previous[key], entry.fingerprint == fingerprint {
                self.next[key] = entry
                self.reusedCount += 1
                return entry.value
            }
            let value = make()
            self.next[key] = Entry(fingerprint: fingerprint, value: value)
            self.builtCount += 1
            return value
        }
    }

    private let lock = NSLock()
    private var entries: [Key: Entry] = [:]

    func beginPass() -> Pass {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return Pass(previous: self.entries)
    }

    func commit(_ pass: Pass) {
        let entries = pass.entries
        self.lock.lock()
        self.entries = entries
        self.lock.unlock()
    }

    var count: Int {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.entries.count
    }
}

// Fingerprint for a value that holds shared child objects (an emoji group and its items). Equal only when the values
// compare equal AND every child is the same instance. `ItemGroup.==` compares items with `Item.==`, which checks the
// file id but not the whole file, so a group fingerprinted by value alone could hand back a previous group whose items
// the item cache has just rebuilt for a changed file.
struct EmojiReuseIdentityFingerprint<Value: Equatable, Child: AnyObject>: Equatable {
    let value: Value
    let children: [Child]

    static func ==(lhs: EmojiReuseIdentityFingerprint, rhs: EmojiReuseIdentityFingerprint) -> Bool {
        if lhs.children.count != rhs.children.count {
            return false
        }
        for i in 0 ..< lhs.children.count {
            if lhs.children[i] !== rhs.children[i] {
                return false
            }
        }
        return lhs.value == rhs.value
    }
}
