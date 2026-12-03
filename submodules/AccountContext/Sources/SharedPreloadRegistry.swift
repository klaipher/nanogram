import Foundation
import SwiftSignalKit

/// One preload per key, however many places want it (owner decision 2026-12-02: a video's preload runs once).
///
/// A chat's prefetcher (`InChatPrefetchManager`, the messages just off screen), the bubble on screen
/// (`ChatMessageInteractiveMediaNode`) and the chat list's prefetcher each ran their own `preloadVideoResource` for the
/// same video: as it scrolled into view the prefetcher's was cancelled and the bubble's started over (a second FFmpeg
/// source and thread, the header probed again, a part in progress dropped), and where the two ranges overlap both ran.
/// Here the first holder starts the preload, later holders join it, and it stops `releaseDelay` after the last one
/// leaves, so a hand-off from the prefetcher to the bubble (either one first, in the same or a later layout pass)
/// keeps it running. A holder's signal never completes: a finished preload stays done while anyone holds it, and a
/// holder taking over does not run it again.
public final class SharedPreloadRegistry<Key: Hashable> {
    private final class Entry {
        var holders = 0
        var disposable: Disposable?
        /// Bumped by every acquire and release; a scheduled stop runs only if nothing happened since.
        var generation = 0
    }

    private let queue: Queue
    private let releaseDelay: Double
    private var entries: [Key: Entry] = [:]

    public init(queue: Queue, releaseDelay: Double) {
        self.queue = queue
        self.releaseDelay = releaseDelay
    }

    /// While subscribed, the preload `start` makes runs for `key`, one for all subscribers (the first one's `start`).
    public func preload(key: Key, start: @escaping () -> Signal<Never, NoError>) -> Signal<Never, NoError> {
        return Signal { [weak self] _ in
            guard let self else {
                return EmptyDisposable
            }
            let queue = self.queue
            queue.async {
                self.acquire(key: key, start: start)
            }
            return ActionDisposable { [weak self] in
                queue.async {
                    self?.release(key: key)
                }
            }
        }
    }

    /// The keys with a preload running or held. Waits for the calls before it: for tests.
    public func activeKeyCount() -> Int {
        var count = 0
        self.queue.sync {
            count = self.entries.count
        }
        return count
    }

    private func acquire(key: Key, start: () -> Signal<Never, NoError>) {
        let entry: Entry
        if let current = self.entries[key] {
            entry = current
        } else {
            entry = Entry()
            self.entries[key] = entry
        }
        entry.holders += 1
        entry.generation += 1
        if entry.disposable == nil {
            entry.disposable = start().start()
        }
    }

    private func release(key: Key) {
        guard let entry = self.entries[key], entry.holders > 0 else {
            return
        }
        entry.holders -= 1
        entry.generation += 1
        if entry.holders > 0 {
            return
        }
        let generation = entry.generation
        self.queue.after(self.releaseDelay, { [weak self] in
            guard let self, let entry = self.entries[key], entry.holders == 0, entry.generation == generation else {
                return
            }
            self.entries.removeValue(forKey: key)
            entry.disposable?.dispose()
        })
    }
}
