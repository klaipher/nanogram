import Foundation

/// The frames of the current clock tick waiting for one command buffer. Frames of one tick join the open batch; the
/// batch is committed once, when the tick's work is done (`flush`) or earlier when a second frame of the same
/// `key` arrives (such frames share a resource that the first one's pass must finish with).
///
/// Every frame gets a sequence number when it is added, in the order the frames were made. Batches can be committed
/// and completed on different threads in any order; a presenter that drops a frame whose number is lower than the
/// last one it showed never shows an older frame after a newer one.
final class FrameBatchQueue<Item> {
    private let key: (Item) -> ObjectIdentifier
    private let lock = NSLock()
    private var open: [(item: Item, sequence: UInt64)] = []
    private var nextSequence: UInt64 = 1
    
    init(key: @escaping (Item) -> ObjectIdentifier) {
        self.key = key
    }
    
    /// `opened`: this frame opened a batch, its adder must make sure `flush` runs after the tick's other frames.
    /// `flushed`: a batch to commit now (the open one, when this frame's key was already in it).
    func add(_ item: Item) -> (opened: Bool, sequence: UInt64, flushed: [(item: Item, sequence: UInt64)]) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        var flushed: [(item: Item, sequence: UInt64)] = []
        let itemKey = self.key(item)
        if self.open.contains(where: { self.key($0.item) == itemKey }) {
            flushed = self.open
            self.open = []
        }
        let opened = self.open.isEmpty
        let sequence = self.nextSequence
        self.nextSequence += 1
        self.open.append((item, sequence))
        return (opened, sequence, flushed)
    }
    
    func takeOpen() -> [(item: Item, sequence: UInt64)] {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        let entries = self.open
        self.open = []
        return entries
    }
}
