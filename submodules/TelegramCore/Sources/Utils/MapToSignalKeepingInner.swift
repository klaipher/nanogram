import Foundation
import SwiftSignalKit

/// `mapToSignal` for an inner signal that depends only on a key of each value. While consecutive values have the same
/// key, the inner signal made for it stays subscribed, and a new value is combined at once with its latest output
/// instead of making and subscribing the inner signal again. A value without a key (nil) drops the inner signal and gives
/// `withoutInner`. `combine`'s flag is true for a value's first output, as it is for a fresh inner signal's first value.
///
/// Meant for inner signals that give their current value on subscription and every change after it, as Postbox views
/// do: the output is then what `mapToSignal` gave, without the inner views being made again for every value (the chat
/// list's collapsed communities made three per update of the list). An inner signal that completes is made again for
/// the next value. Outputs are delivered under a recursive lock, so an output for an older value never follows one for a
/// newer value, and a subscriber that makes the source emit again on its own thread does not deadlock.
public func mapToSignalKeepingInner<T, Key: Equatable, Inner, Result>(
    key: @escaping (T) -> Key?,
    inner: @escaping (Key) -> Signal<Inner, NoError>,
    withoutInner: @escaping (T) -> Result,
    combine: @escaping (T, Inner, Bool) -> Result
) -> (Signal<T, NoError>) -> Signal<Result, NoError> {
    return { signal in
        return Signal { subscriber in
            let lock = NSRecursiveLock()
            var currentKey: Key?
            var currentValue: T?
            var latestInner: Inner?
            var deliveredCurrentValue = false
            // Moves whenever the inner signal is replaced or dropped, so a late output of the old one is ignored.
            var generation = 0
            var innerActive = false
            var outerCompleted = false
            let innerDisposable = MetaDisposable()

            let outerDisposable = signal.start(next: { value in
                lock.lock()
                defer {
                    lock.unlock()
                }
                guard let valueKey = key(value) else {
                    generation += 1
                    currentKey = nil
                    currentValue = nil
                    latestInner = nil
                    innerActive = false
                    innerDisposable.set(nil)
                    subscriber.putNext(withoutInner(value))
                    return
                }
                currentValue = value
                deliveredCurrentValue = false
                if let currentKey, currentKey == valueKey {
                    if let latestInner {
                        deliveredCurrentValue = true
                        subscriber.putNext(combine(value, latestInner, true))
                    }
                    return
                }

                generation += 1
                let innerGeneration = generation
                currentKey = valueKey
                latestInner = nil
                innerActive = true
                innerDisposable.set(inner(valueKey).start(next: { output in
                    lock.lock()
                    defer {
                        lock.unlock()
                    }
                    if generation != innerGeneration {
                        return
                    }
                    latestInner = output
                    if let currentValue {
                        let isFirst = !deliveredCurrentValue
                        deliveredCurrentValue = true
                        subscriber.putNext(combine(currentValue, output, isFirst))
                    }
                }, completed: {
                    lock.lock()
                    var complete = false
                    if generation == innerGeneration {
                        // The next value makes it again, as `mapToSignal` would.
                        currentKey = nil
                        latestInner = nil
                        innerActive = false
                        complete = outerCompleted
                    }
                    lock.unlock()
                    if complete {
                        subscriber.putCompletion()
                    }
                }))
            }, completed: {
                lock.lock()
                outerCompleted = true
                let complete = !innerActive
                lock.unlock()
                if complete {
                    subscriber.putCompletion()
                }
            })

            return ActionDisposable {
                outerDisposable.dispose()
                innerDisposable.dispose()
            }
        }
    }
}
