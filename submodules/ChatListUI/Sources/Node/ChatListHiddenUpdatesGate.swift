import Foundation
import SwiftSignalKit

/// Passes `signal` through, but while `isHidden` is true keeps only the newest value and hands it over when the list is
/// shown again (r1215 trace CPU-2: the chat list under another tab built entries and rows for every live update). The
/// first value is never held back, so a list that was hidden before its first load still reports itself ready. A held
/// value is handed over once, on becoming visible or when the signal completes. Pure value forwarding: the chat list's
/// diffing runs from the last applied view to the latest one, so the skipped intermediate values need no replay.
func chatListDeferringWhileHidden<T>(_ signal: Signal<T, NoError>, isHidden: Signal<Bool, NoError>) -> Signal<T, NoError> {
    return Signal { subscriber in
        let state = ChatListHiddenUpdatesGateState<T>()
        let disposable = MetaDisposable()
        disposable.set(isHidden.start(next: { value in
            if let held = state.setHidden(value) {
                subscriber.putNext(held)
            }
        }))
        let valueDisposable = signal.start(next: { value in
            if state.shouldDeliver(value) {
                subscriber.putNext(value)
            }
        }, completed: {
            if let held = state.takeHeld() {
                subscriber.putNext(held)
            }
            subscriber.putCompletion()
        })
        return ActionDisposable {
            disposable.dispose()
            valueDisposable.dispose()
        }
    }
}

private final class ChatListHiddenUpdatesGateState<T> {
    private let lock = NSLock()
    private var isHidden = false
    private var hasDelivered = false
    private var held: T?

    /// True when `value` goes on now; otherwise it is kept as the newest held value.
    func shouldDeliver(_ value: T) -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        if self.isHidden && self.hasDelivered {
            self.held = value
            return false
        }
        self.hasDelivered = true
        self.held = nil
        return true
    }

    /// The held value to hand over when the list becomes visible.
    func setHidden(_ value: Bool) -> T? {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.isHidden = value
        if !value, let held = self.held {
            self.held = nil
            self.hasDelivered = true
            return held
        }
        return nil
    }

    func takeHeld() -> T? {
        self.lock.lock()
        defer { self.lock.unlock() }
        let held = self.held
        self.held = nil
        return held
    }
}
