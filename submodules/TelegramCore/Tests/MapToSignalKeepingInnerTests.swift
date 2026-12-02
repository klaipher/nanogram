import Foundation
import XCTest
import SwiftSignalKit
@testable import TelegramCore

/// The chat list's collapsed communities subscribed their summaries (three Postbox views) again on every update of the
/// list (`mapToSignal`). `mapToSignalKeepingInner` keeps them while the updates name the same communities. With inner
/// signals that give their current value on subscription, as Postbox views do, its output must be `mapToSignal`'s.
final class MapToSignalKeepingInnerTests: XCTestCase {
    /// An outer value: an id, and the key of the inner signal it needs (nil: none).
    private struct Value: Equatable {
        let id: Int
        let key: Int?
    }

    /// A store per key whose signal gives its current value, then each change, counting its subscriptions.
    private final class Stores {
        let promises: [ValuePromise<Int>]
        private(set) var subscriptions = 0

        init(count: Int) {
            self.promises = (0 ..< count).map { ValuePromise<Int>($0 * 100, ignoreRepeated: false) }
        }

        func signal(_ key: Int) -> Signal<Int, NoError> {
            return Signal { subscriber in
                self.subscriptions += 1
                return self.promises[key].get().start(next: { value in
                    subscriber.putNext(value)
                })
            }
        }
    }

    private func describe(_ value: Value, _ inner: Int?, _ isFirst: Bool) -> String {
        return "\(value.id):\(inner.map(String.init) ?? "-"):\(isFirst ? "first" : "later")"
    }

    /// The old composition: a fresh inner signal for every value.
    private func remade(_ values: Signal<Value, NoError>, stores: Stores) -> Signal<String, NoError> {
        return values
        |> mapToSignal { value -> Signal<String, NoError> in
            guard let key = value.key else {
                return .single(self.describe(value, nil, true))
            }
            var isFirst = true
            return stores.signal(key)
            |> map { inner -> String in
                let first = isFirst
                isFirst = false
                return self.describe(value, inner, first)
            }
        }
    }

    private func kept(_ values: Signal<Value, NoError>, stores: Stores) -> Signal<String, NoError> {
        return values
        |> mapToSignalKeepingInner(key: { value in
            return value.key
        }, inner: { key in
            return stores.signal(key)
        }, withoutInner: { value in
            return self.describe(value, nil, true)
        }, combine: { value, inner, isFirst in
            return self.describe(value, inner, isFirst)
        })
    }

    func testValuesWithTheSameKeySubscribeTheInnerSignalOnce() {
        let pipe = ValuePipe<Value>()
        let remadeStores = Stores(count: 1)
        let keptStores = Stores(count: 1)
        var remadeOutput: [String] = []
        var keptOutput: [String] = []
        let remadeDisposable = self.remade(pipe.signal(), stores: remadeStores).start(next: { remadeOutput.append($0) })
        let keptDisposable = self.kept(pipe.signal(), stores: keptStores).start(next: { keptOutput.append($0) })
        defer {
            remadeDisposable.dispose()
            keptDisposable.dispose()
        }

        pipe.putNext(Value(id: 1, key: 0))
        pipe.putNext(Value(id: 2, key: 0))
        remadeStores.promises[0].set(5)
        keptStores.promises[0].set(5)
        pipe.putNext(Value(id: 3, key: 0))

        XCTAssertEqual(keptOutput, ["1:0:first", "2:0:first", "2:5:later", "3:5:first"])
        XCTAssertEqual(keptOutput, remadeOutput)
        XCTAssertEqual(remadeStores.subscriptions, 3, "made again for every value")
        XCTAssertEqual(keptStores.subscriptions, 1)
    }

    func testAnotherKeyOrNoKeyDropsTheInnerSignal() {
        let pipe = ValuePipe<Value>()
        let stores = Stores(count: 2)
        var output: [String] = []
        let disposable = self.kept(pipe.signal(), stores: stores).start(next: { output.append($0) })
        defer {
            disposable.dispose()
        }

        pipe.putNext(Value(id: 1, key: 0))
        pipe.putNext(Value(id: 2, key: 1))
        // The first key's store changes: nothing for value 2, which needs the second.
        stores.promises[0].set(7)
        pipe.putNext(Value(id: 3, key: nil))
        stores.promises[1].set(8)
        pipe.putNext(Value(id: 4, key: 1))
        XCTAssertEqual(output, ["1:0:first", "2:100:first", "3:-:first", "4:8:first"])
        XCTAssertEqual(stores.subscriptions, 3)
    }

    func testAKeptInnerSignalIsDisposedWithTheSubscription() {
        let pipe = ValuePipe<Value>()
        var disposed = false
        let disposable = (pipe.signal()
        |> mapToSignalKeepingInner(key: { (value: Value) -> Int? in
            return value.key
        }, inner: { _ -> Signal<Int, NoError> in
            return Signal { subscriber in
                subscriber.putNext(1)
                return ActionDisposable {
                    disposed = true
                }
            }
        }, withoutInner: { _ in
            return 0
        }, combine: { _, inner, _ in
            return inner
        })).start()
        pipe.putNext(Value(id: 1, key: 0))
        XCTAssertFalse(disposed)
        disposable.dispose()
        XCTAssertTrue(disposed)
    }

    func testAnInnerSignalThatCompletedIsMadeAgain() {
        let pipe = ValuePipe<Value>()
        var subscriptions = 0
        var output: [Int] = []
        let disposable = (pipe.signal()
        |> mapToSignalKeepingInner(key: { (value: Value) -> Int? in
            return value.key
        }, inner: { _ -> Signal<Int, NoError> in
            subscriptions += 1
            return .single(subscriptions)
        }, withoutInner: { _ in
            return 0
        }, combine: { value, inner, _ in
            return value.id * 10 + inner
        })).start(next: { output.append($0) })
        defer {
            disposable.dispose()
        }
        pipe.putNext(Value(id: 1, key: 0))
        pipe.putNext(Value(id: 2, key: 0))
        XCTAssertEqual(output, [11, 22])
        XCTAssertEqual(subscriptions, 2)
    }

    /// Random values and store changes, the old composition and the new one side by side: the same output after every
    /// step, never more subscriptions.
    func testRandomSequencesGiveTheSameOutputAsMakingTheInnerSignalEveryTime() {
        for seed: UInt64 in 1 ... 20 {
            var state = seed
            func next(_ upperBound: Int) -> Int {
                state &+= 0x9E3779B97F4A7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
                z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
                return Int(truncatingIfNeeded: (z ^ (z >> 31)) % UInt64(truncatingIfNeeded: upperBound))
            }

            let pipe = ValuePipe<Value>()
            let remadeStores = Stores(count: 3)
            let keptStores = Stores(count: 3)
            var remadeOutput: [String] = []
            var keptOutput: [String] = []
            let remadeDisposable = self.remade(pipe.signal(), stores: remadeStores).start(next: { remadeOutput.append($0) })
            let keptDisposable = self.kept(pipe.signal(), stores: keptStores).start(next: { keptOutput.append($0) })

            for step in 0 ..< 300 {
                if next(3) == 0 {
                    let key = next(3)
                    let value = next(1000)
                    remadeStores.promises[key].set(value)
                    keptStores.promises[key].set(value)
                } else {
                    // Runs of one key, as a chat list's updates mostly are.
                    let roll = next(10)
                    let key: Int? = roll < 6 ? 0 : (roll < 8 ? 1 + next(2) : nil)
                    pipe.putNext(Value(id: step, key: key))
                }
                if keptOutput != remadeOutput {
                    XCTFail("seed \(seed) step \(step):\nkept:   \(keptOutput.suffix(6))\nremade: \(remadeOutput.suffix(6))")
                    break
                }
            }
            XCTAssertLessThanOrEqual(keptStores.subscriptions, remadeStores.subscriptions)
            remadeDisposable.dispose()
            keptDisposable.dispose()
            if keptOutput != remadeOutput {
                break
            }
        }
    }
}
