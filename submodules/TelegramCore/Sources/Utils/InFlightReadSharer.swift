import Foundation
import SwiftSignalKit

/// Joins identical reads that are on their way at the same moment (r1215, iPhone log of 202612160518:
/// three `account.getPassword` in the first second after launch, two of them concurrent, one answered
/// `420 FLOOD_WAIT_10`).
///
/// A caller that asks while the same read (same key) is in flight gets that read's answer, value or error,
/// instead of sending a second request. The answer is never kept: once the read has finished the next caller
/// sends a fresh request (`RequestCoalescer` with a lifetime of 0), so nothing goes stale after the data
/// changed. A caller that disposes does not cancel the request for the others; it is cancelled only when
/// every caller has disposed.
final class InFlightReadSharer<Key: Hashable, Value, Failure>: @unchecked Sendable {
    enum Outcome {
        case value(Value)
        case failure(Failure)
        /// The read ended without an answer.
        case ended
    }

    private let coalescer: RequestCoalescer<Key, Outcome>

    init(now: @escaping () -> Double = requestCoalescerCurrentTime) {
        self.coalescer = RequestCoalescer(lifetime: 0.0, now: now)
    }

    func signal(key: Key, fetch: Signal<Value, Failure>) -> Signal<Value, Failure> {
        let wrapped: Signal<(value: Outcome?, retryAfter: Double), NoError> = fetch
        |> map { value -> (value: Outcome?, retryAfter: Double) in
            return (value: Outcome.value(value), retryAfter: 0.0)
        }
        |> `catch` { error -> Signal<(value: Outcome?, retryAfter: Double), NoError> in
            return .single((value: Outcome.failure(error), retryAfter: 0.0))
        }
        return self.coalescer.signal(key: key, fallback: .ended, fetch: wrapped)
        |> castError(Failure.self)
        |> mapToSignal { outcome -> Signal<Value, Failure> in
            switch outcome {
            case let .value(value):
                return .single(value)
            case let .failure(error):
                return .fail(error)
            case .ended:
                return .complete()
            }
        }
    }
}
