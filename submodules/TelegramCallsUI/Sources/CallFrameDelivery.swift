import Foundation

// Only unpresented call frames can be superseded. A submitted GPU command owns its input until completion.
final class LatestCallFrame<Value> {
    private let lock = NSLock()
    private var pending: Value?

    func submit(_ value: Value) -> Bool {
        self.lock.lock()
        let previous = self.pending
        self.pending = value
        self.lock.unlock()
        return previous == nil
    }

    func take() -> Value? {
        self.lock.lock()
        let value = self.pending
        self.pending = nil
        self.lock.unlock()
        return value
    }
}

// The stream sheet's background only. Preserve both ends of the live window under memory pressure.
struct StreamPreviews<Frame> {
    static var budget: Int { 12 * 1024 * 1024 }

    private var frames: [(pts: Double, value: Frame, bytes: Int)] = []
    private(set) var bytes = 0
    private(set) var generation = 0
    private(set) var stopped = false

    mutating func reset(stop: Bool = false) {
        self.frames.removeAll()
        self.bytes = 0
        self.generation &+= 1
        self.stopped = self.stopped || stop
    }

    mutating func append(_ value: Frame, pts: Double, bytes: Int) {
        guard !self.stopped, pts.isFinite, bytes > 0, bytes <= Self.budget else { return }
        if let last = self.frames.last, pts < last.pts {
            self.reset()
        }
        while let first = self.frames.first, pts - first.pts > 2.0 {
            self.bytes -= self.frames.removeFirst().bytes
        }
        self.frames.append((pts, value, bytes))
        self.bytes += bytes
        while self.bytes > Self.budget || self.frames.count > 30 {
            var index = 0
            var closest = Double.infinity
            if self.frames.count > 2 {
                for i in 1 ..< (self.frames.count - 1) {
                    let gap = self.frames[i + 1].pts - self.frames[i - 1].pts
                    if gap < closest {
                        index = i
                        closest = gap
                    }
                }
            }
            self.bytes -= self.frames.remove(at: index).bytes
        }
    }

    mutating func take(at now: Double) -> Frame? {
        guard let index = self.frames.lastIndex(where: { $0.pts <= now }) else { return nil }
        let value = self.frames[index].value
        for item in self.frames.prefix(index + 1) {
            self.bytes -= item.bytes
        }
        self.frames.removeFirst(index + 1)
        return value
    }
}
