import Foundation
import SwiftSignalKit

/// One live `itemCollectionsView` of a namespace, shared by everything that reads it. Every subscriber of
/// `Postbox.itemCollectionsView(namespaces: [CloudEmojiPacks], count: 10000000)` used to build the view of every pack
/// and decode every item in a Postbox transaction of its own (60-100 ms, thousands of times a day while typing: an emoji
/// suggestion per keystroke, the keyboard opening). Here the first subscriber starts the one view, later subscribers get
/// its latest value at once, and the view is kept for `keepAliveSeconds` after the last subscriber left, so a keystroke
/// after a keystroke does not load it again. The value is always the live view's current one: the Postbox updates it in
/// the transactions that change the namespace.
final class SharedItemCollectionsViewSource {
    static let keepAliveSeconds: Double = 20.0

    private let lock = NSRecursiveLock()
    private let makeSignal: () -> Signal<ItemCollectionsView, NoError>
    private let subscribers = Bag<(ItemCollectionsView) -> Void>()
    private var latest: ItemCollectionsView?
    private var upstream: MetaDisposable?
    private var releaseGeneration: Int = 0
    /// Subscribers are called here, never under `lock` and never on the thread that subscribed: what runs downstream
    /// maps every emoji item. One serial queue keeps the values of one subscriber in order.
    private let deliveryQueue = DispatchQueue(label: "SharedItemCollectionsViewSource.delivery", qos: .userInitiated)

    init(makeSignal: @escaping () -> Signal<ItemCollectionsView, NoError>) {
        self.makeSignal = makeSignal
    }

    var hasUpstream: Bool {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.upstream != nil
    }

    func signal() -> Signal<ItemCollectionsView, NoError> {
        return Signal { [weak self] subscriber in
            guard let self else {
                return EmptyDisposable
            }
            return self.add(subscriber: subscriber)
        }
    }

    private func add(subscriber: Subscriber<ItemCollectionsView, NoError>) -> Disposable {
        var startedUpstream: MetaDisposable?
        self.lock.lock()
        // A pending release is void: somebody is subscribed again.
        self.releaseGeneration += 1
        let index = self.subscribers.add({ value in
            subscriber.putNext(value)
        })
        let replay = self.latest
        if self.upstream == nil {
            let upstream = MetaDisposable()
            self.upstream = upstream
            startedUpstream = upstream
        }
        self.lock.unlock()

        if let replay {
            self.deliveryQueue.async {
                subscriber.putNext(replay)
            }
        }

        if let startedUpstream {
            startedUpstream.set(self.makeSignal().start(next: { [weak self, weak startedUpstream] value in
                if let startedUpstream {
                    self?.receive(value, from: startedUpstream)
                }
            }))
        }

        return ActionDisposable { [weak self] in
            self?.remove(index)
        }
    }

    private func receive(_ value: ItemCollectionsView, from upstream: MetaDisposable) {
        self.lock.lock()
        // A view that was released meanwhile does not bring its value back.
        guard self.upstream === upstream else {
            self.lock.unlock()
            return
        }
        self.latest = value
        let receivers = self.subscribers.copyItems()
        self.lock.unlock()
        self.deliveryQueue.async {
            for receiver in receivers {
                receiver(value)
            }
        }
    }

    private func remove(_ index: Bag<(ItemCollectionsView) -> Void>.Index) {
        self.lock.lock()
        self.subscribers.remove(index)
        var generation: Int?
        if self.subscribers.isEmpty {
            self.releaseGeneration += 1
            generation = self.releaseGeneration
        }
        self.lock.unlock()

        if let generation {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + SharedItemCollectionsViewSource.keepAliveSeconds, execute: { [weak self] in
                self?.release(generation: generation)
            })
        }
    }

    private func release(generation: Int) {
        self.lock.lock()
        if self.releaseGeneration == generation && self.subscribers.isEmpty {
            let upstream = self.upstream
            self.upstream = nil
            self.latest = nil
            upstream?.dispose()
        }
        self.lock.unlock()
    }
}
