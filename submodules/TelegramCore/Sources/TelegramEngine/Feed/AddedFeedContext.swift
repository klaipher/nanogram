import Foundation
import Postbox
import SwiftSignalKit
import MtProtoKit
internal import TelegramApi

private let addedFeedPageLimit: Int32 = 40
/// The first page, around the read mark, is larger so the feed opens with plenty to scroll.
private let addedFeedInitialPageLimit: Int32 = 100
private let addedFeedSnapshotLimit = 200
/// Nanogram (owner decision 2026-12-02): while the user reads Added, its read mark goes out (`feed.readFeed`, and the
/// stored read state) at most once every 3 s, as the highest mark read meanwhile. Upstream sent it every 0.5 s. The screen
/// sends what is pending at once when the reading stops (`flushRead`: another page, News left or covered, the app in
/// the background), so leaving never waits for the timer.
let addedFeedReadCommitInterval: Double = 3.0

private struct AddedFeedPage {
    let entries: [EngineFeedEntry]
    let readMaxPosition: EngineFeedPosition?
}

/// What the server's Added feed uses of its account, passed apart so that a test can drive the feed on a fixture's
/// Postbox and scripted network.
struct AddedFeedServices {
    let postbox: Postbox
    let network: Network
    let accountPeerId: PeerId
    /// The updates a read's answer carries (`AccountStateManager.addUpdates`).
    let addUpdates: (Api.Updates) -> Void

    init(postbox: Postbox, network: Network, accountPeerId: PeerId, addUpdates: @escaping (Api.Updates) -> Void) {
        self.postbox = postbox
        self.network = network
        self.accountPeerId = accountPeerId
        self.addUpdates = addUpdates
    }

    init(account: Account) {
        self.init(postbox: account.postbox, network: account.network, accountPeerId: account.peerId, addUpdates: { updates in
            account.stateManager.addUpdates(updates)
        })
    }
}

/// Stores `position` as the feed's read state, then sends it (`feed.readFeed`); the answer's updates (the channels' read
/// states) go to the account. Nanogram: nothing disposes the commit, neither a later commit nor the feed's end (an account
/// switch, a logout), so a read still waiting for the connection when the feed goes reaches the server later. Leaving
/// Added flushes the mark, so a feed usually ends with its last mark in flight rather than pending.
private func sendAddedFeedRead(services: AddedFeedServices, filterId: Int32, position: EngineFeedPosition) {
    let applyLocally = services.postbox.transaction { transaction -> Void in
        applyFeedReadState(transaction: transaction, filterId: filterId, maxPosition: position)
    }
#if TELEGRAM_NEWS_FEED_API
    let _ = (applyLocally
    |> mapToSignal { _ -> Signal<Api.Updates?, NoError> in
        return services.network.request(Api.functions.feed.readFeed(filterId: filterId, maxPosition: position.apiPosition))
        |> map(Optional.init)
        |> `catch` { _ -> Signal<Api.Updates?, NoError> in
            return .single(nil)
        }
    }).start(next: { updates in
        if let updates {
            services.addUpdates(updates)
        }
    })
#else
    // Parked (TELEGRAM_NEWS_FEED_API off): the read mark stays local.
    let _ = applyLocally.start()
#endif
}

/// One `feed.getFeed` page, stored and grouped (newest first). nil on a network error.
private func fetchAddedFeedPage(services: AddedFeedServices, filterId: Int32, offsetToMaxRead: Bool, offsetPosition: EngineFeedPosition?, addOffset: Int32, limit: Int32) -> Signal<AddedFeedPage?, NoError> {
#if TELEGRAM_NEWS_FEED_API
    var flags: Int32 = 0
    if offsetPosition != nil {
        flags |= 1 << 0
    }
    if offsetToMaxRead {
        flags |= 1 << 3
    }
    // Pages never pass `settings` (which would rewrite the archive's exclusion): the sources are saved on their own
    // (`_internal_saveFeedSources`). Every answer carries the whole settings, stored.
    return services.network.request(Api.functions.feed.getFeed(flags: flags, filterId: filterId, settings: nil, offsetPosition: offsetPosition?.apiPosition, addOffset: addOffset, limit: limit, maxPosition: nil, minPosition: nil, hash: 0))
    |> map(Optional.init)
    |> `catch` { error -> Signal<Api.feed.FeedMessages?, NoError> in
        Logger.shared.log("AddedFeed", "getFeed(limit: \(limit)): \(error.errorDescription ?? "error")")
        return .single(nil)
    }
    |> mapToSignal { result -> Signal<AddedFeedPage?, NoError> in
        guard let result else {
            return .single(nil)
        }
        switch parseFeedMessages(result) {
        case let .notModified(settings):
            Logger.shared.log("AddedFeed", "getFeed(limit: \(limit)): not modified")
            return services.postbox.transaction { transaction -> AddedFeedPage? in
                storeFeedSettings(transaction: transaction, settings)
                return AddedFeedPage(entries: [], readMaxPosition: nil)
            }
        case let .page(page):
            return services.postbox.transaction { transaction -> AddedFeedPage? in
                storeFeedSettings(transaction: transaction, page.settings)
                let stored = storeFeedMessages(transaction: transaction, accountPeerId: services.accountPeerId, messages: page.messages, chats: page.chats, users: page.users)
                let entries = groupFeedMessages(stored).sorted(by: { $0.position > $1.position })
                Logger.shared.log("AddedFeed", "getFeed(limit: \(limit)): \(entries.count) entries")
                return AddedFeedPage(entries: entries, readMaxPosition: page.readMaxPosition)
            }
        }
    }
#else
    // Parked (TELEGRAM_NEWS_FEED_API off): an empty page with no read mark, nothing sent.
    return .single(AddedFeedPage(entries: [], readMaxPosition: nil))
#endif
}

final class AddedFeedContextImpl {
    private let queue: Queue
    private let services: AddedFeedServices
    private let filterId: Int32

    private var state: AddedFeedContext.State
    private let statePromise = Promise<AddedFeedContext.State>()

    private let cacheDisposable = MetaDisposable()
    private let initialDisposable = MetaDisposable()
    private let newestDisposable = MetaDisposable()
    private let newerDisposable = MetaDisposable()
    private let olderDisposable = MetaDisposable()
    private let readStateDisposable = MetaDisposable()
    // Nanogram: no disposable for the read commits (`sendAddedFeedRead`). Upstream kept them in a set that only the
    // deinit disposed, which cancelled a read still in flight (waiting for the connection): its mark never reached the
    // server and the channels' read states its answer carries were lost.
    private var readTimer: SwiftSignalKit.Timer?
    /// The highest mark read since the last commit, sent when `readTimer` fires or at `flushRead`.
    private var pendingReadPosition: EngineFeedPosition?
    private let readCommitInterval: Double
    /// News loaded before it is shown: no request leaves until `releaseRequests()`.
    private let hold: FeedRequestHold

    var stateSignal: Signal<AddedFeedContext.State, NoError> {
        return self.statePromise.get()
    }

    /// `readCommitInterval`: how long reads gather into one commit (`addedFeedReadCommitInterval`; tests shorten it).
    init(queue: Queue, services: AddedFeedServices, filterId: Int32, requestsHeld: Bool, readCommitInterval: Double = addedFeedReadCommitInterval) {
        self.queue = queue
        self.services = services
        self.filterId = filterId
        self.readCommitInterval = readCommitInterval
        self.hold = FeedRequestHold(isHeld: requestsHeld)
        self.state = AddedFeedContext.State(entries: [], hasNewer: false, hasOlder: true, readMaxPosition: nil, newestKnownPosition: nil, isLoadingInitial: true, isLoadingNewer: false, isLoadingOlder: false, hasError: false, windowGeneration: 0, windowAnchor: .readMark, windowReadMarkPosition: nil, didLoadSnapshot: false)
        self.pushState()

        let cacheEntryId = addedFeedCacheEntryId(filterId: filterId)
        let readStateEntryId = feedReadStateEntryId(filterId: filterId)
        self.cacheDisposable.set((services.postbox.transaction { transaction -> CachedAddedFeed? in
            guard var cached = transaction.retrieveItemCacheEntry(id: cacheEntryId)?.get(CachedAddedFeed.self) else {
                return nil
            }
            // Nanogram: a read commit stores only the read state (`commitRead`), so the window's mark is the later of
            // the two, as the window rewritten at every commit used to carry.
            cached.readMaxPosition = addedFeedSnapshotReadMark(cached: cached.readMaxPosition, readState: transaction.retrieveItemCacheEntry(id: readStateEntryId)?.get(FeedReadState.self)?.maxPosition)
            return cached
        }
        |> deliverOn(queue)).start(next: { [weak self] cached in
            guard let self else {
                return
            }
            // Pushed below with the cached window, or by `loadInitial` without one. Held, `loadInitial` waits for the
            // release: the read is pushed now, so the page shows its loading placeholders meanwhile.
            self.state.didLoadSnapshot = true
            if let cached, self.state.entries.isEmpty {
                self.state.entries = cached.entries
                // Never back: the read state's view may have delivered a later mark already.
                self.state.readMaxPosition = addedFeedSnapshotReadMark(cached: cached.readMaxPosition, readState: self.state.readMaxPosition)
                self.state.windowGeneration += 1
                self.state.windowAnchor = .readMark
                self.state.windowReadMarkPosition = cached.readMaxPosition
                self.pushState()
            } else if self.hold.isHeld {
                self.pushState()
            }
            self.loadInitial()
        }))

        let readStateKey = PostboxViewKey.cachedItem(feedReadStateEntryId(filterId: filterId))
        self.readStateDisposable.set((services.postbox.combinedView(keys: [readStateKey])
        |> deliverOn(queue)).start(next: { [weak self] views in
            guard let self, let readState = (views.views[readStateKey] as? CachedItemView)?.value?.get(FeedReadState.self) else {
                return
            }
            if let advanced = advancedFeedReadPosition(current: self.state.readMaxPosition, candidate: readState.maxPosition) {
                self.state.readMaxPosition = advanced
                self.pushState()
            }
        }))
    }

    deinit {
        self.cacheDisposable.dispose()
        self.initialDisposable.dispose()
        self.newestDisposable.dispose()
        self.newerDisposable.dispose()
        self.olderDisposable.dispose()
        self.readStateDisposable.dispose()
        self.readTimer?.invalidate()
        // Nanogram: a mark still waiting for its commit (reads gather for up to 3 s) goes out now rather than being lost
        // with the feed (an account switch, a logout); a commit already under way runs on.
        if let pending = self.pendingReadPosition, let position = addedFeedReadCommitPosition(pending: pending, current: self.state.readMaxPosition) {
            sendAddedFeedRead(services: self.services, filterId: self.filterId, position: position)
        }
    }

    private func pushState() {
        self.statePromise.set(.single(self.state))
    }

    private func computeHasNewer() -> Bool {
        guard let top = self.state.entries.first?.position else {
            return false
        }
        // Unknown until the limit-1 probe returns; saying "newer" before then would flash the pill on
        // every open. The probe's completion re-evaluates this.
        guard let newest = self.state.newestKnownPosition else {
            return false
        }
        return top < newest
    }

    private func noteNewest(_ position: EngineFeedPosition?) {
        guard let position else {
            return
        }
        if let current = self.state.newestKnownPosition, position <= current {
            return
        }
        self.state.newestKnownPosition = position
    }

    func loadInitial() {
        if self.hold.keepIfHeld({ [weak self] in self?.loadInitial() }) {
            return
        }
        self.state.isLoadingInitial = true
        self.state.hasError = false
        self.pushState()
        let limit = addedFeedInitialPageLimit
        self.initialDisposable.set((fetchAddedFeedPage(services: self.services, filterId: self.filterId, offsetToMaxRead: true, offsetPosition: nil, addOffset: -limit / 2, limit: limit)
        |> deliverOn(self.queue)).start(next: { [weak self] page in
            guard let self else {
                return
            }
            self.state.isLoadingInitial = false
            guard let page else {
                self.state.hasError = true
                self.pushState()
                return
            }
            self.newerDisposable.set(nil)
            self.olderDisposable.set(nil)
            self.state.isLoadingNewer = false
            self.state.isLoadingOlder = false
            self.state.entries = page.entries
            // The server's mark, not the local one: reading the snapshot may have advanced it already, and
            // the separator must not jump past the posts just read.
            self.state.windowReadMarkPosition = page.readMaxPosition ?? self.state.readMaxPosition
            if let readMaxPosition = page.readMaxPosition, let advanced = advancedFeedReadPosition(current: self.state.readMaxPosition, candidate: readMaxPosition) {
                self.state.readMaxPosition = advanced
            }
            // Nanogram: the local mark is ahead of the server's, so a commit never reached it (the window stored by a
            // page's answer carries the mark before its commit, then a kill or a crash; a `feed.readFeed` that failed).
            // It goes out now: re-reading those posts would send nothing, as the local mark never moves back.
            if let position = addedFeedReadMarkToResend(local: self.state.readMaxPosition, server: page.readMaxPosition, isCommitPending: self.pendingReadPosition != nil) {
                sendAddedFeedRead(services: self.services, filterId: self.filterId, position: position)
            }
            self.state.hasOlder = !page.entries.isEmpty
            self.state.hasNewer = self.computeHasNewer()
            self.state.windowGeneration += 1
            self.state.windowAnchor = .readMark
            self.pushState()
            self.persist()
        }))
        self.refreshNewestKnown()
    }

    private func refreshNewestKnown() {
        self.newestDisposable.set((fetchAddedFeedPage(services: self.services, filterId: self.filterId, offsetToMaxRead: false, offsetPosition: nil, addOffset: 0, limit: 1)
        |> deliverOn(self.queue)).start(next: { [weak self] page in
            guard let self, let page else {
                return
            }
            self.noteNewest(page.entries.first?.position)
            self.state.hasNewer = self.computeHasNewer()
            self.pushState()
        }))
    }

    func loadNewer(force: Bool) {
        if self.hold.keepIfHeld({ [weak self] in self?.loadNewer(force: force) }) {
            return
        }
        guard !self.state.isLoadingInitial, !self.state.isLoadingNewer, force || self.state.hasNewer, let top = self.state.entries.first?.position else {
            return
        }
        self.state.isLoadingNewer = true
        self.pushState()
        let limit = addedFeedPageLimit
        self.newerDisposable.set((fetchAddedFeedPage(services: self.services, filterId: self.filterId, offsetToMaxRead: false, offsetPosition: top, addOffset: -limit, limit: limit)
        |> deliverOn(self.queue)).start(next: { [weak self] page in
            guard let self else {
                return
            }
            self.state.isLoadingNewer = false
            guard let page else {
                self.pushState()
                return
            }
            let previousCount = self.state.entries.count
            self.state.entries = mergeFeedEntries(self.state.entries, page.entries)
            self.noteNewest(self.state.entries.first?.position)
            self.state.hasNewer = self.state.entries.count > previousCount && self.computeHasNewer()
            self.pushState()
            self.persist()
        }))
    }

    func loadOlder() {
        if self.hold.keepIfHeld({ [weak self] in self?.loadOlder() }) {
            return
        }
        guard !self.state.isLoadingInitial, !self.state.isLoadingOlder, self.state.hasOlder, let bottom = self.state.entries.last?.position else {
            return
        }
        self.state.isLoadingOlder = true
        self.pushState()
        self.olderDisposable.set((fetchAddedFeedPage(services: self.services, filterId: self.filterId, offsetToMaxRead: false, offsetPosition: bottom, addOffset: 0, limit: addedFeedPageLimit)
        |> deliverOn(self.queue)).start(next: { [weak self] page in
            guard let self else {
                return
            }
            self.state.isLoadingOlder = false
            guard let page else {
                self.pushState()
                return
            }
            let previousCount = self.state.entries.count
            self.state.entries = mergeFeedEntries(self.state.entries, page.entries)
            self.state.hasOlder = self.state.entries.count > previousCount
            self.pushState()
            self.persist()
        }))
    }

    func jumpToNewest(completion: @escaping (Bool) -> Void) {
        if self.hold.keepIfHeld({ [weak self] in self?.jumpToNewest(completion: completion) }) {
            return
        }
        self.newerDisposable.set(nil)
        self.olderDisposable.set(nil)
        self.state.isLoadingOlder = false
        self.state.isLoadingNewer = true
        self.pushState()
        self.newerDisposable.set((fetchAddedFeedPage(services: self.services, filterId: self.filterId, offsetToMaxRead: false, offsetPosition: nil, addOffset: 0, limit: addedFeedPageLimit)
        |> deliverOn(self.queue)).start(next: { [weak self] page in
            guard let self else {
                return
            }
            self.state.isLoadingNewer = false
            guard let page else {
                self.pushState()
                completion(false)
                return
            }
            self.state.entries = page.entries
            self.noteNewest(page.entries.first?.position)
            self.state.hasNewer = false
            self.state.hasOlder = !page.entries.isEmpty
            self.state.windowGeneration += 1
            self.state.windowAnchor = .top
            self.state.windowReadMarkPosition = nil
            self.pushState()
            self.persist()
            completion(true)
        }))
    }

    func revalidate() {
        if self.hold.keepIfHeld({ [weak self] in self?.revalidate() }) {
            return
        }
        switch addedFeedRevalidation(hasEntries: !self.state.entries.isEmpty, isLoadingInitial: self.state.isLoadingInitial, hasNewer: self.state.hasNewer) {
        case .none:
            if !self.state.isLoadingInitial {
                self.refreshNewestKnown()
            }
        case .reloadInitial:
            // Probes for the newest itself.
            self.loadInitial()
        case .loadNewer:
            self.refreshNewestKnown()
            self.loadNewer(force: true)
        }
    }

    func markRead(upTo position: EngineFeedPosition) {
        if self.hold.keepIfHeld({ [weak self] in self?.markRead(upTo: position) }) {
            return
        }
        guard let advanced = advancedFeedReadPosition(current: self.state.readMaxPosition, candidate: position) else {
            return
        }
        self.state.readMaxPosition = advanced
        self.pushState()
        self.pendingReadPosition = advanced
        if self.readTimer == nil {
            // Not shown to the user: the default leeway lets the system fire it with other wake-ups.
            let timer = SwiftSignalKit.Timer(timeout: self.readCommitInterval, repeat: false, completion: { [weak self] in
                guard let self else {
                    return
                }
                self.readTimer = nil
                self.commitRead()
            }, queue: self.queue)
            self.readTimer = timer
            timer.start()
        }
    }

    func markAllRead() {
        if self.hold.keepIfHeld({ [weak self] in self?.markAllRead() }) {
            return
        }
        if let position = self.state.newestKnownPosition ?? self.state.entries.first?.position {
            self.markRead(upTo: position)
            // The user's own action: it goes out now, not with the reads' next commit.
            self.flushRead()
        }
    }

    /// Nanogram: commits the pending read mark now, if any (the reading stopped). Not held: nothing is pending while
    /// the feed is, as its reads are held too.
    func flushRead() {
        self.readTimer?.invalidate()
        self.readTimer = nil
        self.commitRead()
    }

    func releaseRequests() {
        self.hold.release()
    }

    private func commitRead() {
        guard let pending = self.pendingReadPosition else {
            return
        }
        self.pendingReadPosition = nil
        // The mark moved past it from elsewhere meanwhile (another session, the server's first page): nothing to send.
        guard let position = addedFeedReadCommitPosition(pending: pending, current: self.state.readMaxPosition) else {
            return
        }
        sendAddedFeedRead(services: self.services, filterId: self.filterId, position: position)
        // Nanogram: the window is not stored again here. Upstream rewrote it (up to 200 entries, about 45 KB of WAL) at
        // every commit, up to twice a second while the user read Added, only to move its mark; the read state above
        // keeps the mark, and the window's read folds it in (`addedFeedSnapshotReadMark`).
    }

    private func persist() {
        let cached = CachedAddedFeed(entries: Array(self.state.entries.prefix(addedFeedSnapshotLimit)), readMaxPosition: self.state.readMaxPosition)
        let entryId = addedFeedCacheEntryId(filterId: self.filterId)
        let _ = self.services.postbox.transaction({ transaction -> Void in
            if let entry = CodableEntry(cached) {
                transaction.putItemCacheEntry(id: entryId, entry: entry)
            }
        }).start()
    }
}

/// The Added feed (`feed.getFeed`) for one filter: a window of entries around the read mark.
public final class AddedFeedContext {
    public enum WindowAnchor: Equatable {
        /// Position the list at the read mark.
        case readMark
        /// Position the list at the newest post.
        case top
    }

    public struct State: Equatable {
        /// Newest first.
        public var entries: [EngineFeedEntry]
        /// Newer posts exist above the window.
        public var hasNewer: Bool
        public var hasOlder: Bool
        public var readMaxPosition: EngineFeedPosition?
        public var newestKnownPosition: EngineFeedPosition?
        public var isLoadingInitial: Bool
        public var isLoadingNewer: Bool
        public var isLoadingOlder: Bool
        /// The first page failed; `reload()` retries.
        public var hasError: Bool
        /// Increments whenever the window is replaced wholesale (snapshot, first page, jump to newest).
        public var windowGeneration: Int
        public var windowAnchor: WindowAnchor
        /// The read mark the current window opened with (nil after a jump to the newest): the list opens
        /// there, and it stays put while reading.
        public var windowReadMarkPosition: EngineFeedPosition?
        /// The window stored on the device has been read, with or without posts. Until then the screen shows nothing
        /// rather than a skeleton, so stored posts appear without an animation.
        public var didLoadSnapshot: Bool
    }

    private let queue: Queue = .mainQueue()
    private let impl: QueueLocalObject<AddedFeedContextImpl>

    public var state: Signal<State, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.impl.with { impl in
                disposable.set(impl.stateSignal.start(next: { value in
                    subscriber.putNext(value)
                }))
            }
            return disposable
        }
    }

    /// `requestsHeld`: the context reads what is stored but sends no request until `releaseRequests()` (News loaded
    /// before it is shown); what it is asked for meanwhile runs then, in order.
    init(account: Account, filterId: Int32, requestsHeld: Bool) {
        let queue = self.queue
        self.impl = QueueLocalObject(queue: queue, generate: {
            return AddedFeedContextImpl(queue: queue, services: AddedFeedServices(account: account), filterId: filterId, requestsHeld: requestsHeld)
        })
    }

    /// `force`: load even when the window is believed to reach the newest post (a pull to refresh).
    public func loadNewer(force: Bool = false) {
        self.impl.with { impl in
            impl.loadNewer(force: force)
        }
    }

    public func loadOlder() {
        self.impl.with { impl in
            impl.loadOlder()
        }
    }

    /// Replaces the window with the newest page. `completion` (on the main queue) is false when the server refused
    /// the page; a request waiting for the network does not complete.
    public func jumpToNewest(completion: @escaping (Bool) -> Void) {
        self.impl.with { impl in
            impl.jumpToNewest(completion: completion)
        }
    }

    /// On tab appear and app foreground: re-checks the newest post and loads newer posts when at the top.
    public func revalidate() {
        self.impl.with { impl in
            impl.revalidate()
        }
    }

    public func reload() {
        self.impl.with { impl in
            impl.loadInitial()
        }
    }

    public func markRead(upTo position: EngineFeedPosition) {
        self.impl.with { impl in
            impl.markRead(upTo: position)
        }
    }

    public func markAllRead() {
        self.impl.with { impl in
            impl.markAllRead()
        }
    }

    /// Sends the read mark still waiting for its commit, if any (`markRead` gathers reads for up to 3 s): the user
    /// stopped reading Added (another page, News left or covered, the app in the background).
    public func flushRead() {
        self.impl.with { impl in
            impl.flushRead()
        }
    }

    /// Ends the hold `requestsHeld` began. Later calls do nothing.
    public func releaseRequests() {
        self.impl.with { impl in
            impl.releaseRequests()
        }
    }
}
