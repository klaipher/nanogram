import SwiftSignalKit

struct FileReferenceProgress {
    private var refreshing = false

    mutating func beginRefresh() -> Bool {
        guard !self.refreshing else { return false }
        self.refreshing = true
        return true
    }

    mutating func received(bytes: Int) {
        if bytes > 0 {
            self.refreshing = false
        }
    }
}

final class QueuedMediaRequest: Disposable {
    private let cancelled = Atomic<Bool>(value: false)
    private let transport = MetaDisposable()

    func start(_ make: () -> Disposable) {
        guard !self.cancelled.with({ $0 }) else { return }
        self.transport.set(make())
    }

    func dispose() {
        let _ = self.cancelled.swap(true)
        self.transport.dispose()
    }
}
