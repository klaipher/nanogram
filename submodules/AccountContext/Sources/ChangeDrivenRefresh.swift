import Foundation
import SwiftSignalKit

/// Runs `compute` when `changes` emits (its first value starts it) and every `heartbeat` seconds in between, but never
/// more often than once per `minimumInterval`: triggers that come during an interval collapse into one run after it,
/// with the state current then. Each run's values are forwarded as they arrive.
///
/// For state that used to be polled every second although it only moves when something it reads changes (the next
/// unread channel or topic offered at the bottom of a chat). `changes` must emit its current state on subscription, as
/// a Postbox view does, and afterwards only on real changes (`distinctUntilChanged` on a value); the heartbeat covers
/// inputs it does not see.
public func changeDrivenRefresh<T>(changes: Signal<Void, NoError>, minimumInterval: Double, heartbeat: Double, queue: Queue, compute: @escaping () -> Signal<T, NoError>) -> Signal<T, NoError> {
    let heartbeatSignal: Signal<Void, NoError> = (Signal<Void, NoError>.single(Void()) |> then(Signal<Void, NoError>.complete() |> delay(heartbeat, queue: queue))) |> restart
    return combineLatest(queue: queue, changes, heartbeatSignal)
    |> map { _ -> Signal<T, NoError> in
        return compute() |> then(Signal<T, NoError>.complete() |> delay(minimumInterval, queue: queue))
    }
    |> throttled
}
