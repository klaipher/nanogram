import Foundation
import Postbox
import SwiftSignalKit
import MtProtoKit
internal import TelegramApi

let forYouSnapshotLimit = 300

#if TELEGRAM_NEWS_FEED_API
/// `refresh` marks a batch the user asked for anew (`ForYouFeedContext.refresh()`), not the next one of a load-more.
func requestForYouBatch(
    query: String?,
    limit: Int32,
    refresh: Bool,
    request: (NewsRPC<Api.feed.ForYouFeed>) -> Signal<Api.feed.ForYouFeed, MTRpcError>,
    store: @escaping (ParsedForYouFeed) -> Signal<[FeedPageMessage], NoError>,
    onError: @escaping (MTRpcError) -> Void
) -> Signal<[EngineForYouItem]?, NoError> {
    var flags: Int32 = 0
    if query != nil {
        flags |= 1 << 0
    }
    if refresh {
        flags |= 1 << 1
    }
    return request(Api.functions.feed.getForYou(flags: flags, query: query, limit: limit))
    |> map(Optional.init)
    |> `catch` { error -> Signal<Api.feed.ForYouFeed?, NoError> in
        onError(error)
        return .single(nil)
    }
    |> mapToSignal { result -> Signal<[EngineForYouItem]?, NoError> in
        guard let result else {
            return .single(nil)
        }
        let parsed = parseForYouFeed(result)
        return store(parsed)
        |> map { stored -> [EngineForYouItem]? in
            var storedById: [MessageId: FeedPageMessage] = [:]
            for message in stored {
                storedById[message.id] = message
            }
            return forYouItems(
                from: forYouBatchElements(parsed.elements, storedById: storedById),
                recommendations: forYouRecommendations(parsed.elements, recommendationId: parsed.recommendationId)
            )
        }
    }
}
#endif

/// One `feed.getForYou` batch, stored and turned into items in server order. nil on a network error. With a
/// `query` the batch is the server's search results instead of the feed's next batch; `refresh` is set for a
/// `refresh()`'s batch only.
private func fetchForYouBatch(account: Account, query: String?, limit: Int32, refresh: Bool) -> Signal<[EngineForYouItem]?, NoError> {
#if TELEGRAM_NEWS_FEED_API
    let requestDescription = "getForYou(\(query == nil ? "" : "query, ")\(refresh ? "refresh, " : "")limit: \(limit))"
    return requestForYouBatch(query: query, limit: limit, refresh: refresh, request: { request in
        account.network.request(request)
    }, store: { parsed in
        return account.postbox.transaction { transaction -> [FeedPageMessage] in
            let apiMessages = parsed.elements.flatMap { element -> [Api.Message] in
                switch element {
                case let .message(message):
                    return [message]
                case let .messageGroup(messages):
                    return messages
                case .interests:
                    return []
                }
            }
            let stored = storeFeedMessages(transaction: transaction, accountPeerId: account.peerId, messages: apiMessages, chats: parsed.chats, users: parsed.users)
            Logger.shared.log("ForYouFeed", "\(requestDescription): \(parsed.elements.count) items (\(apiMessages.count) messages), \(parsed.chats.count) chats, \(parsed.users.count) users; stored \(stored.count); recommendation \(parsed.recommendationId.flatMap { "\($0)" } ?? "none")")
            return stored
        }
    }, onError: { error in
        Logger.shared.log("ForYouFeed", "\(requestDescription): \(error.errorDescription ?? "error")")
    })
#else
    // Parked (TELEGRAM_NEWS_FEED_API off): an empty batch, nothing sent.
    return .single([])
#endif
}

/// The posts `feed.getForYou` finds for `query`, in server order. nil on a network error. They are stored as the
/// feed's are, so their rows resolve the same way; the For you feed's own list is untouched.
func _internal_searchForYouPosts(account: Account, query: String, limit: Int32) -> Signal<[EngineFeedEntry]?, NoError> {
    return fetchForYouBatch(account: account, query: query, limit: limit, refresh: false)
    |> map { items -> [EngineFeedEntry]? in
        return items?.compactMap { item -> EngineFeedEntry? in
            if case let .post(entry) = item {
                return entry
            }
            return nil
        }
    }
}

private final class ForYouFeedContextImpl {
    private let queue: Queue
    private let account: Account

    private var state = ForYouFeedContext.State(items: [], itemsAbove: [], hasItemsBelow: false, hasInterestsOutsideWindow: false, isLoadingMore: false, isRefreshing: false, isExhausted: false, hasError: false, didLoadSnapshot: false)
    private let statePromise = Promise<ForYouFeedContext.State>()
    /// Nanogram (B1): every item the feed holds and the window of them the screen shows (`ForYouFeedWindow`).
    private var window = ForYouFeedWindow(items: [])
    /// The post the user reads (`setReadingPosition`): what a window too long keeps around it.
    private var readingPosition: MessageId?

    private let cacheDisposable = MetaDisposable()
    private let loadMoreDisposable = MetaDisposable()
    private let refreshDisposable = MetaDisposable()
    /// News loaded before it is shown: no request leaves until `releaseRequests()`.
    private let hold: FeedRequestHold

    var stateSignal: Signal<ForYouFeedContext.State, NoError> {
        return self.statePromise.get()
    }

    init(queue: Queue, account: Account, requestsHeld: Bool) {
        self.queue = queue
        self.account = account
        self.hold = FeedRequestHold(isHeld: requestsHeld)
        self.pushState()

        let entryId = forYouFeedCacheEntryId()
        self.cacheDisposable.set((account.postbox.transaction { transaction -> CachedForYouFeed? in
            return transaction.retrieveItemCacheEntry(id: entryId)?.get(CachedForYouFeed.self)
        }
        |> deliverOn(queue)).start(next: { [weak self] cached in
            guard let self else {
                return
            }
            self.window = ForYouFeedWindow(items: cached?.items ?? [])
            self.state.didLoadSnapshot = true
            self.windowUpdated()
            if self.window.all.isEmpty {
                self.loadMore()
            }
        }))
    }

    deinit {
        self.cacheDisposable.dispose()
        self.loadMoreDisposable.dispose()
        self.refreshDisposable.dispose()
        self.account.feedLiveReferences.set(ObjectIdentifier(self), ids: [])
    }

    private func pushState() {
        self.statePromise.set(.single(self.state))
    }

    /// The window changed: its items go into the state, which is pushed, and the stored-post cleanup learns what the
    /// feed holds (B2: the items the window dropped are kept for scrolling back, so their posts must stay stored).
    private func windowUpdated() {
        self.state.items = self.window.items
        self.state.itemsAbove = self.window.itemsAbove
        self.state.hasItemsBelow = self.window.hasItemsBelow
        self.state.hasInterestsOutsideWindow = self.window.hasInterestsOutsideWindow
        self.pushState()
        self.account.feedLiveReferences.set(ObjectIdentifier(self), ids: self.window.allMessageIds)
    }

    func loadMore() {
        if self.hold.keepIfHeld({ [weak self] in self?.loadMore() }) {
            return
        }
        guard self.state.didLoadSnapshot else {
            return
        }
        // Nanogram (B1): items the window dropped come back first, from what the feed holds; nothing is asked.
        if self.window.extendBelow(readingPosition: self.readingPosition) {
            self.windowUpdated()
            return
        }
        guard !self.state.isLoadingMore, !self.state.isRefreshing, !self.state.isExhausted else {
            return
        }
        self.state.isLoadingMore = true
        self.state.hasError = false
        self.pushState()
        self.loadMoreDisposable.set((fetchForYouBatch(account: self.account, query: nil, limit: forYouBatchLimit(for: self.window.all), refresh: false)
        |> deliverOn(self.queue)).start(next: { [weak self] batch in
            guard let self else {
                return
            }
            self.state.isLoadingMore = false
            guard let batch else {
                self.state.hasError = true
                self.pushState()
                return
            }
            if self.window.append(batch, readingPosition: self.readingPosition) == 0 {
                self.state.isExhausted = true
            }
            self.windowUpdated()
            self.persist()
        }))
    }

    func refresh() {
        if self.hold.keepIfHeld({ [weak self] in self?.refresh() }) {
            return
        }
        guard self.state.didLoadSnapshot, !self.state.isRefreshing else {
            return
        }
        // A load-more in flight is left to land and append: the server never returns a batch again, so
        // cancelling it would lose those posts. Only new load-mores wait for the refresh.
        self.state.isRefreshing = true
        self.state.hasError = false
        self.pushState()
        self.refreshDisposable.set((fetchForYouBatch(account: self.account, query: nil, limit: forYouRefreshBatchLimit, refresh: true)
        |> deliverOn(self.queue)).start(next: { [weak self] batch in
            guard let self else {
                return
            }
            self.state.isRefreshing = false
            guard let batch else {
                self.pushState()
                return
            }
            self.window.prepend(batch, readingPosition: self.readingPosition)
            self.state.isExhausted = false
            self.windowUpdated()
            self.persist()
        }))
    }

    /// Nanogram (B1): the window's top edge was reached; items it dropped come back above it.
    func loadAbove() {
        guard self.state.didLoadSnapshot else {
            return
        }
        if self.window.extendAbove(readingPosition: self.readingPosition) {
            self.windowUpdated()
        }
    }

    /// Nanogram (B1): the window shows the feed's top again.
    func showTop() {
        guard self.state.didLoadSnapshot else {
            return
        }
        if self.window.moveToTop() {
            self.windowUpdated()
        }
    }

    func setReadingPosition(_ messageId: MessageId?) {
        self.readingPosition = messageId
    }

    func releaseRequests() {
        self.hold.release()
    }

    /// The top `forYouSnapshotLimit` items of the whole feed, not the window: a relaunch opens on the newest posts.
    private func persist() {
        let cached = CachedForYouFeed(items: forYouSnapshotItems(self.window.all, maxItems: forYouSnapshotLimit))
        let entryId = forYouFeedCacheEntryId()
        let _ = self.account.postbox.transaction({ transaction -> Void in
            if let entry = CodableEntry(cached) {
                transaction.putItemCacheEntry(id: entryId, entry: entry)
            }
        }).start()
    }
}

/// The For you feed (`feed.getForYou`). Every batch the server hands out is never returned again, so the
/// list is kept and persisted; new batches come only from `loadMore()` and `refresh()`. Nanogram (B1): the state's
/// `items` are a window of at most `forYouWindowLimit` items around the reading position (`ForYouFeedWindow`); its edges
/// bring back what it dropped (`loadAbove()`, `loadMore()`).
public final class ForYouFeedContext {
    public struct State: Equatable {
        /// What the list shows: at most `forYouWindowLimit` items around the reading position (Nanogram, B1).
        public var items: [EngineForYouItem]
        /// The items above the window, dropped from it to keep it short: references only, no message is read for
        /// them. `loadAbove()` and `showTop()` bring them back.
        public var itemsAbove: [EngineForYouItem]
        /// Items below the window were dropped from it: `loadMore()` brings them back before asking the server.
        public var hasItemsBelow: Bool
        /// The feed's interests block is above or below the window, not in it.
        public var hasInterestsOutsideWindow: Bool
        public var isLoadingMore: Bool
        public var isRefreshing: Bool
        /// The last batch added no posts; cleared by `refresh()`.
        public var isExhausted: Bool
        public var hasError: Bool
        public var didLoadSnapshot: Bool
    }

    private let queue: Queue = .mainQueue()
    private let impl: QueueLocalObject<ForYouFeedContextImpl>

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
    init(account: Account, requestsHeld: Bool) {
        let queue = self.queue
        self.impl = QueueLocalObject(queue: queue, generate: {
            return ForYouFeedContextImpl(queue: queue, account: account, requestsHeld: requestsHeld)
        })
    }

    /// Ends the hold `requestsHeld` began. Later calls do nothing.
    public func releaseRequests() {
        self.impl.with { impl in
            impl.releaseRequests()
        }
    }

    public func loadMore() {
        self.impl.with { impl in
            impl.loadMore()
        }
    }

    public func refresh() {
        self.impl.with { impl in
            impl.refresh()
        }
    }

    /// The window's top edge was reached: up to `forYouRestoreChunk` items it dropped come back above it, from what
    /// the feed holds (no request).
    public func loadAbove() {
        self.impl.with { impl in
            impl.loadAbove()
        }
    }

    /// The window shows the feed's top again (a scroll to the top, a pull, Reload Feed): the first
    /// `forYouWindowLimit` items.
    public func showTop() {
        self.impl.with { impl in
            impl.showTop()
        }
    }

    /// The post the user reads (its first message): a window that grows past `forYouWindowLimit` drops what lies
    /// farthest from it.
    public func setReadingPosition(_ messageId: EngineMessage.Id?) {
        self.impl.with { impl in
            impl.setReadingPosition(messageId)
        }
    }
}
