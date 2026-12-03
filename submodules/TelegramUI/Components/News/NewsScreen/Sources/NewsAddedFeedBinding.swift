import Foundation
import ComponentFlow
import SwiftSignalKit
import AccountContext
import TelegramCore
import CoreListComponentHost
import NewsFeedSupport
import NewsFeedComponents

/// The Added feed's state and resolved messages, and the rows they make.
final class NewsAddedFeedBinding {
    struct Rows {
        var items: [CoreListComponentItem]
        /// Item index → the post's position, for read tracking and the pill.
        var positions: [Int: EngineFeedPosition]
        /// Item index of the oldest unread post.
        var firstUnreadItemIndex: Int?
        /// The first load is under way and there are no rows: the list's skeleton stands in.
        var isLoading: Bool = false
        /// A post or a "Post hidden" panel is among the rows (a panel has no read position).
        var hasPostRows: Bool = false
    }

    /// Going to the top while the newest posts are not loaded: the list shows a skeleton until the newest page
    /// replaces the window, or until the server refuses it and the posts the feed had come back.
    enum Jump: Equatable {
        case loading
        /// The newest page replaced the window (with its own messages).
        case newest
        /// The server refused the page; the window is unchanged.
        case localTop
    }

    let feed: AddedFeedContext
    /// Added's sponsored posts (`feed.getSponsoredMessages` without `for_you`), placed among the posts.
    private let ads: NewsFeedAdsModel
    /// The ads the last rows showed, by row identity (`NewsAdIdentity`).
    var shownAds: [NewsAdIdentity: NewsFeedAd] {
        return self.ads.placedAds
    }
    private(set) var state: AddedFeedContext.State?
    private var messages: [EngineMessage.Id: EngineMessage] = [:]
    /// The loaded messages are the window's own (`newsWindowIsResolved`): a window first arrives with the previous one's.
    private var isWindowResolved = false
    /// The last rows handed out were the skeleton: a window whose messages are still loading keeps what the list shows.
    private var lastRowsWereLoading = false
    /// The read mark when the current window opened: the list opens there, and it stays put while reading.
    private var readMarkPosition: EngineFeedPosition?
    private var appliedGeneration = -1
    private var isReloading = false
    private var reloadGeneration = 0
    /// The jump in progress, until the list has shown its outcome (`endJump`).
    private(set) var jump: Jump?
    private let jumpGeneration = NewsGeneration()
    private var stateDisposable: Disposable?
    /// A pull to refresh in flight: the window's top when it began, and its request.
    private var pullRefresh: (top: EngineFeedPosition, request: NewsAddedPullRequest)?
    /// Posts a pull brought, kept out of the rows until the drop lands (spec §1.5).
    private var heldBack = Set<AnyHashable>()
    /// The last reveal: its posts and time, until `NewsFreshBlock.lifetime` later.
    private var freshReveal: (keys: Set<AnyHashable>, time: Double)?
    /// When Added last revalidated on being shown (`revalidateOnAppear`), wall clock; nil before any this launch.
    private var lastRevalidationTime: Double?
    /// The revalidation an ask within 30 s of the last one postponed (`NewsAddedRevalidation.at`), until it runs or
    /// Added stops being the page shown (`cancelOwedRevalidation`).
    private var owedRevalidationTimer: SwiftSignalKit.Timer?
    var onPullRefreshEnded: ((NewsRefreshOutcome) -> Void)?

    /// What the list starts with is known: the stored window is read and, when it has posts, so are their messages. Its
    /// posts, or the skeleton when nothing is stored.
    var hasDecidedFirstContent: Bool {
        guard let state = self.state, state.didLoadSnapshot else {
            return false
        }
        return state.entries.isEmpty || self.isWindowResolved
    }

    /// `windowReplaced` is true when the window was replaced wholesale and the list must be repositioned.
    var updated: ((_ windowReplaced: Bool) -> Void)?
    /// Nanogram: a state push that changes nothing the rows are made of (the read mark, the newest known post, the
    /// loading of newer or older posts): only what reads those (the pill) needs a look. Upstream rebuilt every row and ran
    /// a list pass for each, and a read mark moves inside the scroll frame for every post read.
    var stateUpdated: (() -> Void)?

    /// What a state push gives the rows (`makeRows`): a push that changes none of it, outside a pull, a jump or a
    /// reload, leaves the rows as they are.
    private struct RowsInput: Equatable {
        var didLoadSnapshot: Bool
        var entries: [EngineFeedEntry]
        var isLoadingInitial: Bool
        var hasError: Bool
        var windowGeneration: Int
        /// Rises with every answer of the messages view.
        var messagesVersion: Int
    }
    private var lastRowsInput: RowsInput?

    init(context: AccountContext) {
        // Held until News is first shown (`releaseRequests()`): loading News sends nothing.
        self.feed = context.engine.feed.addedFeedContext(filterId: 0, requestsHeld: true)
        self.ads = NewsFeedAdsModel(engine: context.engine, feed: .added)
        let engine = context.engine
        let state = self.feed.state
        let ids = state
        |> map { state -> [EngineMessage.Id] in
            return state.entries.flatMap(\.messageIds)
        }
        let messagesVersion = Atomic<Int>(value: 0)
        let messages = newsFeedMessages(engine: engine, ids: ids)
        |> map { loaded -> (NewsFeedMessages, Int) in
            return (loaded, messagesVersion.modify { $0 + 1 })
        }
        self.stateDisposable = (combineLatest(state, messages)
        |> deliverOnMainQueue).start(next: { [weak self] state, versionedMessages in
            guard let self else {
                return
            }
            let (loaded, loadedVersion) = versionedMessages
            let wasPulling = self.pullRefresh != nil
            let wasReloading = self.isReloading
            self.state = state
            self.messages = loaded.messages
            self.isWindowResolved = newsWindowIsResolved(entries: state.entries, loadedIds: loaded.ids)
            if var pull = self.pullRefresh {
                let ended = pull.request.observe(isLoadingNewer: state.isLoadingNewer, isLoadingInitial: state.isLoadingInitial)
                self.pullRefresh = pull
                if ended && newsWindowIsResolved(entries: state.entries, loadedIds: loaded.ids) {
                    self.pullRefresh = nil
                    let fresh = newsAddedFreshPostKeys(entries: state.entries, above: pull.top)
                    self.heldBack = Set(fresh)
                    self.onPullRefreshEnded?(fresh.isEmpty ? .nothing : .posts(fresh.count))
                }
            }
            // A replaced window is applied (and the list repositioned) once its own messages have loaded.
            let windowReplaced = state.windowGeneration != self.appliedGeneration && newsWindowIsResolved(entries: state.entries, loadedIds: loaded.ids)
            if windowReplaced {
                self.appliedGeneration = state.windowGeneration
                self.readMarkPosition = state.windowReadMarkPosition
            }
            if self.jump == .loading, windowReplaced, state.windowAnchor == .top {
                self.jump = .newest
            }
            // A reload ends once its page has replaced the window (with its own messages) or has failed.
            if self.isReloading && !state.isLoadingInitial && (windowReplaced || state.hasError) {
                self.isReloading = false
            }
            let rowsInput = RowsInput(didLoadSnapshot: state.didLoadSnapshot, entries: state.entries, isLoadingInitial: state.isLoadingInitial, hasError: state.hasError, windowGeneration: state.windowGeneration, messagesVersion: loadedVersion)
            let rowsChanged = rowsInput != self.lastRowsInput || windowReplaced || wasPulling || self.pullRefresh != nil || self.jump != nil || wasReloading || self.isReloading
            self.lastRowsInput = rowsInput
            if rowsChanged {
                self.updated?(windowReplaced)
            } else {
                self.stateUpdated?()
            }
        })
        // Added's passes keep the visible content (live posts), so an ad arriving in a slot on screen moves nothing
        // above it.
        self.ads.updated = { [weak self] in
            self?.updated?(false)
        }
    }

    deinit {
        self.stateDisposable?.dispose()
        self.owedRevalidationTimer?.invalidate()
    }

    /// Nanogram (owner decision 2026-12-02): News appeared, came back to the foreground, or the Added tab was selected.
    /// Added re-checks its newest post and loads newer posts at its top (`AddedFeedContext.revalidate`, two
    /// `feed.getFeed`) only while it is the page shown (`isShown`), and at most once every 30 s
    /// (`newsAddedRevalidation`): every return from a post opened sent both. An ask within the 30 s runs when they are
    /// over, if Added is still shown then: nothing else tells Added of newer posts (no posts are pushed to it, and its top
    /// edge loads only what a revalidation found), so a dropped ask kept the New posts pill away for as long as Added
    /// stayed on screen. A pull, Reload Feed and the jump to the newest posts do not come here and never wait.
    func revalidateOnAppear(isShown: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        switch newsAddedRevalidation(isShown: isShown, lastRevalidationTime: self.lastRevalidationTime, now: now) {
        case .notShown:
            self.cancelOwedRevalidation()
        case .now:
            self.cancelOwedRevalidation()
            self.lastRevalidationTime = now
            self.feed.revalidate()
        case let .at(time):
            guard self.owedRevalidationTimer == nil else {
                return
            }
            // Not a timer the user sees (what it shows follows the server's answer): the default leeway lets the system
            // fire it with other wake-ups.
            let timer = SwiftSignalKit.Timer(timeout: max(0.0, time - now), repeat: false, completion: { [weak self] in
                guard let self else {
                    return
                }
                self.owedRevalidationTimer = nil
                // Cancelled whenever Added stops being shown, so it still is.
                self.revalidateOnAppear(isShown: true)
            }, queue: Queue.mainQueue())
            self.owedRevalidationTimer = timer
            timer.start()
        }
    }

    /// Added is no longer the page shown (the other page, News left, the app in the background): a postponed revalidation
    /// is dropped. Its next show asks again.
    func cancelOwedRevalidation() {
        self.owedRevalidationTimer?.invalidate()
        self.owedRevalidationTimer = nil
    }

    /// News is shown for the first time: the feed's held requests go out.
    func releaseRequests() {
        // Its first page and the newest-post probe go out now: that is a revalidation too.
        self.lastRevalidationTime = CFAbsoluteTimeGetCurrent()
        self.feed.releaseRequests()
        self.ads.releaseRequests()
    }

    /// A sponsored post reported (or hidden by the report's answer): it leaves the feed for the screen's lifetime.
    func removeAd(opaqueId: Data) {
        guard self.ads.remove(opaqueId: opaqueId) else {
            return
        }
        self.updated?(false)
    }

    /// A sponsored post was seen (half on screen while Added is shown and read): it keeps its post from now on.
    func markAdShown(opaqueId: Data) {
        self.ads.markShown(opaqueId: opaqueId)
    }

    /// Reload Feed: the skeleton stands in until the first page replaces the window; the list then opens where Added
    /// always opens, at the read mark (spec §11.1).
    func reloadFeed() {
        guard self.state != nil else {
            return
        }
        // The reload's skeleton takes over from a jump's.
        self.jump = nil
        let _ = self.jumpGeneration.begin()
        self.isReloading = true
        self.reloadGeneration += 1
        let generation = self.reloadGeneration
        self.feed.reload()
        // The reload shows the feed anew: its ads are asked for again, and none keeps a post.
        self.ads.clearShown()
        self.ads.refresh()
        self.updated?(false)
        // Offline the request waits for the connection instead of failing: give the rows back meanwhile.
        Queue.mainQueue().after(NewsReloadTracker.timeout, { [weak self] in
            guard let self, self.isReloading, self.reloadGeneration == generation else {
                return
            }
            self.isReloading = false
            self.updated?(false)
        })
    }

    /// Starts a jump to the newest posts when newer posts exist above the window; false when there are none, or while
    /// a jump or a reload runs. Offline the request waits for the connection; only the server's refusal ends it early.
    func beginJump() -> Bool {
        guard self.jump == nil, !self.isReloading, let state = self.state, state.hasNewer, !state.isLoadingInitial else {
            return false
        }
        self.jump = .loading
        // The jump replaces the rows: its ads are asked for again, and none keeps a post.
        self.ads.clearShown()
        self.ads.refresh()
        let generation = self.jumpGeneration.begin()
        self.feed.jumpToNewest(completion: { [weak self] success in
            guard let self, !success, self.jumpGeneration.isCurrent(generation), self.jump == .loading else {
                return
            }
            self.jump = .localTop
            self.updated?(false)
        })
        self.updated?(false)
        return true
    }

    /// The list has shown the jump's outcome.
    func endJump() {
        if self.jump != .loading {
            self.jump = nil
        }
    }

    func beginPullRefresh() {
        guard let state = self.state, let top = state.entries.first?.position else {
            self.onPullRefreshEnded?(.nothing)
            return
        }
        self.pullRefresh = (top, NewsAddedPullRequest(isLoadingNewer: state.isLoadingNewer, isLoadingInitial: state.isLoadingInitial))
        self.feed.loadNewer(force: true)
        self.ads.refresh()
    }

    /// The refresh's result may be shown: the held-back posts become rows, marked fresh. A later reveal replaces these
    /// marks.
    func revealPullRefresh(now: Double) {
        guard !self.heldBack.isEmpty else {
            return
        }
        self.freshReveal = (self.heldBack, now)
        self.heldBack = []
        Queue.mainQueue().after(NewsFreshBlock.lifetime, { [weak self] in
            guard let self, self.freshReveal?.time == now else {
                return
            }
            self.freshReveal = nil
            self.updated?(false)
        })
    }

    func rows(environment: NewsFeedItemEnvironment) -> Rows {
        let rows = self.makeRows(environment: environment)
        self.lastRowsWereLoading = rows.isLoading
        return rows
    }

    private func makeRows(environment: NewsFeedItemEnvironment) -> Rows {
        let presentationData = environment.presentationData
        let theme = presentationData.theme
        // Nothing at all, not even the skeleton, until the stored window is read: stored posts appear without an
        // animation (the skeleton's fade and the rows' cascade are for a load from the network).
        guard let state = self.state, state.didLoadSnapshot else {
            return Rows(items: [], positions: [:], firstUnreadItemIndex: nil)
        }
        if self.isReloading {
            return Rows(items: [], positions: [:], firstUnreadItemIndex: nil, isLoading: true)
        }
        if self.jump == .loading {
            // The list the jump slides in shows its skeleton.
            return Rows(items: [], positions: [:], firstUnreadItemIndex: nil, isLoading: true)
        }
        let entries = newsResolvedEntries(state.entries, availableMessageIds: Set(self.messages.keys)).filter { !self.heldBack.contains(newsPostIdentity($0)) }
        if entries.isEmpty, !state.entries.isEmpty, !self.isWindowResolved {
            // The window's messages are still loading: the list keeps what it shows. Blank before the stored window,
            // whose posts then appear still; the skeleton during a load from the network, which they then cascade out
            // of. Falling through would show the skeleton (the first load is still under way) over stored posts.
            return Rows(items: [], positions: [:], firstUnreadItemIndex: nil, isLoading: self.lastRowsWereLoading)
        }
        if entries.isEmpty {
            if state.isLoadingInitial {
                return Rows(items: [], positions: [:], firstUnreadItemIndex: nil, isLoading: true)
            }
            if state.hasError {
                return Rows(items: [newsStatusItem(theme: theme, text: presentationData.strings.News_Error_Text, actionTitle: presentationData.strings.News_Error_Retry, action: { [weak self] in
                    self?.feed.reload()
                })], positions: [:], firstUnreadItemIndex: nil)
            }
            return Rows(items: [newsStatusItem(theme: theme, text: presentationData.strings.News_Empty_Added, actionTitle: nil, action: nil)], positions: [:], firstUnreadItemIndex: nil)
        }

        let firstUnreadEntryIndex = newsAddedFirstUnreadIndex(entries: entries, readMarkPosition: self.readMarkPosition)
        var items: [CoreListComponentItem] = []
        var positions: [Int: EngineFeedPosition] = [:]
        var firstUnreadItemIndex: Int?
        // CoreList rejects a repeated identity with a precondition failure; never hand it one.
        var usedIdentities = Set<AnyHashable>()
        let freshKeys = self.freshReveal?.keys ?? []
        let segments = newsFreshSegments(isFresh: entries.map { freshKeys.contains(newsPostIdentity($0)) }, revealTime: self.freshReveal?.time ?? 0.0)
        // The sponsored posts after their posts (`NewsFeedAdsModel`); they take no read position.
        let adsAfterPost = self.ads.ads(posts: entries.map { newsPostIdentity($0) }, debugFixture: {
            #if DEBUG
            if let source = entries.lazy.flatMap({ $0.messageIds }).compactMap({ self.messages[$0] }).first(where: { message in message.media.contains(where: { $0 is TelegramMediaImage }) }) {
                return newsDebugAd(source: source)
            }
            #endif
            return nil
        })
        for (entryIndex, entry) in entries.enumerated() {
            if let item = newsPostItem(entry: entry, messages: self.messages, environment: environment, fresh: segments[entryIndex]), usedIdentities.insert(item.identity).inserted {
                if entryIndex == firstUnreadEntryIndex {
                    firstUnreadItemIndex = items.count
                }
                positions[items.count] = entry.position
                items.append(item)
                if let ad = adsAfterPost[newsPostIdentity(entry)], let adItem = newsAdItem(ad: ad, environment: environment), usedIdentities.insert(adItem.identity).inserted {
                    items.append(adItem)
                }
            }
        }
        return Rows(items: items, positions: positions, firstUnreadItemIndex: firstUnreadItemIndex, hasPostRows: !items.isEmpty)
    }
}
