# Chat history list: neighbor descriptors, frame ownership, composition, send transition

## Neighbor descriptors

A `ListViewItem` does not see its neighbors. It sees `ListViewItemNeighbors` — two `AnyEquatable`
descriptors that the adjacent items published via `neighborDescriptor`, read through facet protocols
(`ItemListNeighborFacet`, `HeaderNeighborFacet`, and module-local ones). `previousItem:`/`nextItem:`
no longer exist on `nodeConfiguredForParams`, `updateNode`, or `ListViewItemNode.layoutForParams`.

**A descriptor must encode everything a neighbor reads.** `ListViewImpl` relayouts a row exactly
when its `ListViewItemNeighbors` value changes (`ListViewItemNode.appliedNeighbors` vs
`ListView.neighbors(at:)`), so a fact omitted from a descriptor goes stale on screen. When adding a
neighbor-dependent behavior, add the fact to the neighbor's payload — never widen the API back to
passing items.

`neighborDescriptor` has **no default implementation**, deliberately. A conservative default would
compile everywhere while making un-migrated items force a relayout on every transaction — worse
than the policy it replaced, and silent. `AnyEquatable.noNeighborInfluence` is the one-line answer
for items whose neighbors read nothing about them.

`nil` on a side means *no neighbor*; a non-nil descriptor whose facet does not resolve means *a
neighbor that publishes nothing relevant*. Several items depend on that distinction
(`ContactsPeerItem` renders `first` and `firstWithHeader` differently).

**Header families.** Most bespoke neighbor logic was a concrete-type cast asking "does this
neighbor participate in my header runs". That is a `ListViewItemHeaderFamily` tag on
`HeaderNeighborFacet`; consumers that group with any header-bearing neighbor ignore it, narrow ones
compare it. This also removes cross-module type coupling — `ContactListActionItem` checks
`.contactList` rather than importing `ContactsPeerItem`.

**When migrating a new item, grep for more than `previousItem as?`.** The original sweep found eight
neighbor reads only after the parameters were deleted, because they used `is <Type>`, helper
parameters named `(top:bottom:)`, or bare `== nil` presence checks. Note also that `previousItem` is
an overloaded name in this codebase: `let previousItem = self.item` inside a node's `asyncLayout`
means the node's *previous item state*, nothing to do with neighbors.

Types: `Display/AnyEquatable.swift`, `Display/ListViewItemNeighbors.swift`,
`ItemListUI/ItemListNeighborFacet.swift`,
`ChatMessageItemCommon/{ChatHistoryItemNeighbors,ChatMessageMergeFingerprint}.swift`.

## View frame ownership

A view does not control its own `frame`. The parent (or a layout system) sets the frame; the view positions its own subviews against `self.bounds` in response.

This matters in two places specifically:

- **Reusable components (`UIView`/`ASDisplayNode` subclasses).** Public methods like `update(...)` / `apply(...)` rebuild internal state, mutate child frames, and read `self.bounds` to lay them out — but they do not write `self.frame`. The caller has already chosen the frame; mutating it from inside the component overrides that choice and fights the parent's next layout pass.
- **`asyncLayout`-style content nodes.** The measure pass runs off-main and returns a size; the apply step runs on main and the chat layout system positions the node. A child view that writes `self.frame` from `update()` corrupts the size the parent just measured.

Rare exceptions: top-level view-controller views integrating with the system's first-responder/inset model. If you find yourself wanting `self.frame = …` from inside a child view, refactor so the parent positions it instead.

## ChatHistoryListNode composition

`ChatHistoryListNodeImpl` (`submodules/TelegramUI/Sources/ChatHistoryListNode.swift`) **composes** rather than inherits `ListViewImpl` (`submodules/Display/Source/ListView.swift`): it is an `ASDisplayNode` wrapper holding `private let listView: ChatHistoryListViewBackend` and exposes a deliberately narrowed surface (the `ChatHistoryListNode` protocol in `AccountContext` + curated concrete forwarders) instead of the full `ListView` API. `ListViewImpl` gained a `getCustomItemDeleteAnimationDuration` closure hook so the one former `override` works via composition.

`ChatHistoryListViewBackend` (`submodules/TelegramUI/Sources/ChatHistoryListViewBackend.swift`) is a **chat-specific protocol** abstracting the list backend: it declares exactly the members `ChatHistoryListNodeImpl` touches on its list view (nothing more), toward an alternative backend. That alternative is `CoreListChatHistoryBackend` (`submodules/TelegramUI/Sources/CoreListChatHistoryBackend.swift`), built on the from-scratch UIKit virtualized list `CoreVirtualListView` in `submodules/TelegramUI/Components/CoreList/` — its own [`CLAUDE.md`](submodules/TelegramUI/Components/CoreList/CLAUDE.md) documents the engine, animation model, and (vendored, K2-testable) demo/test project. It is keyed on message `stableId` and is the **default for the rotated history** (`makeListView(rotated:useCoreListBackend:)`); the `rotated: false` lists that share the initializer keep `ListViewImpl`, the `forceListViewImplChatBackend` Debug Settings switch ("Chat: old list (ListViewImpl)", which replaced the force-on `coreListChatBackend` in 2026-11) opts this device out, and `ios_killswitch_disable_corelist_chat_backend` rolls the whole thing back from the server. Read the chosen backend off `ChatHistoryListNodeImpl.usesCoreListBackend` rather than re-deriving that policy. The backend's own architecture, the load-bearing identity-rotation invariant, and its deferred items (still open: per-item animation selectivity, `stationaryItemRange` bounds; topic-header stacking is implemented but not yet runtime-verified) live in [`docs/chat/corelist-chat-history-backend.md`](docs/chat/corelist-chat-history-backend.md). `ChatHistoryListViewBackend` is standalone by design — it does **not** refine the shared `Display` `ListView` protocol even though most members overlap (deliberate; the chat surface owns its own contract). `ListViewImpl` satisfies it via a retroactive `extension ListViewImpl: ChatHistoryListViewBackend {}` in the same file, keeping the generic `Display` module free of chat concepts. When adding a `self.listView.<member>` access, add the matching member to this protocol (its build is the check). Construction-only config (`rotated`) is set on the concrete `ListViewImpl` inside the private `makeListView(rotated:)` factory before upcast, so it need not appear on the protocol — the pattern for anything set once at construction.

These invariants are **compiler-invisible** — getting them wrong silently breaks the app's primary scroll surface:

- **The π rotation stays on the wrapper** (chat is bottom-up). The wrapper keeps `transform = π` + a `rotated` flag; the child `listView` gets only `rotated = true` (identity transform). So `historyNode.view`/`.layer` remain the rotated surface, and rotation-coupled code — hitTest coordinate conversions, the blur `drawHierarchy` flip, the dust/delete layer, `.layer` animations, and the overscroll-overlay + snapshot-slide reparenting — **stays on `self` (the wrapper)** unchanged.
- **Only genuine scroll-surface concerns route to the child:** gesture recognizers (selection pan; external taps via `addContentGestureRecognizer`) attach to `self.listView.view` to share the scroll pan's simultaneity environment, and scroll-view access goes through the backend's narrow accessors (`bounces` / `contentHeight` / `setTopContentInset(_:)`), not a raw `scroller` (the `ListViewScroller` concrete type is no longer on the backend contract).
- **`let _ = self.view` in `init` is load-bearing.** The old inherited node was view-loaded eagerly (so `self.isNodeLoaded` was always true); `enqueueHistoryViewTransition` gates the history dequeue on it. The wrapper must force-load its view in init or off-screen nodes (created during thread switches) never become ready and `reloadChatLocation`'s completion never fires.
- **Item nodes are one level deeper.** Any `.supernode` chain / hierarchy-depth assumption passing through the history node gained one level (item → child `listView` → wrapper). E.g. `ChatMessageTransitionNode` converts item rects up `supernode?.supernode?.supernode?.view` (was 2 hops) so the wrapper's rotation is applied as an intermediate transform; a missing hop reflects effect-burst overlays ~180°.
- Child geometry is driven inside `updateLayout` via `transition.updateFrame(node: self.listView, …)` — the project never relies on ASDisplayNode's automatic `layout()`.

The public surface is being narrowed incrementally (e.g. `scroller` is fully removed from the backend, replaced by `bounces`/`contentHeight`/`setTopContentInset(_:)`; the `trackingOffset`/`beganTrackingAtTopOrigin` pair → `didInteractivelyDragFromTopOrigin`, now the only spelling anywhere: the pair is private to `ListViewImpl` and gone from both the `ListView` and backend protocols). Prefer intent-named accessors over re-exposing raw `ListView` state — **a pair of raw members is a pair a backend can half-implement.** The same lesson recurred with `enableUnreadAlignment`: the chat layer re-pinned the unread separator itself, gated on `itemNode.index`, which is `public internal(set)` to `Display` and so is *always nil* for a hosted node — the behavior was dead under the CoreList backend with no build error. It is now one `maintainsUnreadItemAlignment` parameter rather than the measure-then-reapply pair it decomposes into, because the two halves straddle the pass's inset change. Its sibling `itemNodeFrame(_:)` exists for the same reason: `ListViewItemNode.frame` is list-space only on `ListViewImpl`, so every chat-layer geometry read now goes through the backend. Those two were stubbed to `0.0`/`false` in `CoreListChatHistoryBackend`, which type-checked, read as plausible state, and silently disabled the chat's keyboard-dismissal snap-back; one combined member cannot be half-stubbed. `settledContentOffsets()` is the third instance and sharpens the rule: `visibleContentOffset()`/`visibleBottomContentOffset()` were separate members, and their one consumer *compares* them, so under a backend whose model and presented geometry diverge the two reads could describe different moments of the same animation — **a pair of raw members is also a pair a backend can half-sample.** The bottom offset is now off the contract entirely (it has no per-frame consumer at all), and the combined member returns both in the settled geometry, leaving the thresholds in the chat layer. `scrollGestureHostView` is the fourth instance and extends the rule past *members* to the node itself — **`listView.view` is a view a backend can host differently.** Three call sites wanted "the view the scroll pan is attached to" and spelled it `self.listView.view`, which is only `ListViewImpl`'s answer; under CoreList the pan sits two levels lower, on the scroll engine's content host. UIKit collects a touch's recognizers from the hit view UPWARD and both backends' `gestureRecognizerShouldBegin` enumerates `pan.view.gestureRecognizers`, so an ancestor is wrong in both directions and wrong silently: `ChatControllerNode`'s previewing-mode `hitTest` fallback could not scroll at all, and the two-touch selection pan lost its deferral so a selection drag scrolled the chat instead. Note the shape of the near-miss — the accessor was ADDED by the composition refactor to fix exactly this bug one level up, then re-encoded the same assumption in its body. (Note: most config knobs like `preloadPages`/`experimentalSnapScrollToItem` are set at deferred/lifecycle points — `viewDidAppear`, post-snapshot animation completions — not at construction, so they can't be hoisted into `makeListView` without changing behavior; and `transaction(stationaryItemRange:)` is load-bearing (`.Reload`/`.HoleReload` pass `(0, Int.max)`; the send-animation-v2 insertion path passes `(maxInsertedItem+1, Int.max)`).)

## Message send transition (`ChatMessageTransitionNode`)

The send animation (`submodules/TelegramUI/Sources/ChatMessageTransitionNode.swift`) takes its timing from one `ChatMessageTransitionNodeImpl.AnimationParameters` preset per chat, picked when the chat's node is created. **The default is `.bezier`**: 0.3 s on two cubic beziers, no scale. The spring version (2026-10-09) was rolled back to it on 2026-10-16 and is now `.spring`, behind Debug Settings ▸ "Chat: spring send animation" (`ExperimentalUISettings.springSendAnimation`; reopen the chat after toggling). Under `.spring` the vertical axis, the horizontal axis and the bubble scale (a text message squashes from 100% to `scaleDipScale` on one spring, then returns to 100% on another, as additive `transform.scale` phases paired with anchor-keeping position offsets, all four removed together on completion or the bubble blinks at 90% for a frame) each run their own `ContainedViewLayoutTransitionCurve.customSpring`, tuned through the `SpringParameters` constants on `ChatMessageTransitionNodeImpl`. Springs are time-scaled by `CALayer.makeAnimation` to settle within the duration they run with, so only the damping ratio shapes a curve; the preset's `duration` is the single knob for overall speed, and a text message's horizontal spring runs for `textHorizontalDuration` (half of it). When animating a layer directly with these curves, pass `timingFunction: curve.timingFunction` as well as `mediaTimingFunction` — the latter is `nil` for springs, and the default silently falls back to ease-in-out (the mic button's sent-message decoration is one such consumer). For a bezier the non-nil `mediaTimingFunction` wins, so the same call serves both presets.

**Invariant: the history list must scroll with the same vertical curve as the bubble**, or the new bubble drifts relative to its neighbours. `ChatControllerLoadDisplayNode` passes the preset's `verticalListCurve` to `ListViewScrollToItem` (`.Custom` with the bubble's control points under `.bezier`, `ListViewAnimationCurve.CustomSpring` under `.spring`); `listViewAnimationDurationAndCurve` maps `.customSpring` to it (not to the system `.Spring`), and `ListViewImpl` builds the scroll through `CALayer.makeAnimation` so it is configured exactly like the content springs. `ContainedViewLayoutTransitionCurve.solve(at:)` samples the real spring for `.customSpring` (one cached `CASpringAnimation` per parameter set), so display-link consumers follow it too; the animated gradient wallpaper clamps the overshoot. **CoreList, the default backend, holds it too:** `CoreListChatHistoryBackend` maps both `ListViewAnimationCurve.CustomSpring` (scroll and size/inset passes) and `ContainedViewLayoutTransitionCurve.customSpring` (item transitions) to `CoreListTransition.Curve.customSpring`, which emits the same `CASpringAnimation` Display builds — Float-quantized parameters, `duration = settlingDuration`, linear timing, settle mapped onto the pass as `speed` — and whose model `solve(at:)` is the closed-form oscillator, pinned against CA's own solver in `CustomSpringParityTests`. That closed form has **no overdamped branch** on purpose: Display never sets `allowsOverdamping`, and at its default `false` CA renders any damping ratio above 1 as critically damped. The reverse bridge (CoreList curve → ComponentFlow `Curve`, for item internals) still degrades `.customSpring` to `.spring`, since ComponentFlow has no custom spring.

## Network refreshes from the chat (owner decisions 2026-12-02)

- **Reactions and open polls are refreshed for the messages on screen, not the loaded window.**
  `processDisplayedItemRangeChanged` collects them from the visible range (`accumulateVisibleRefreshes`); the
  whole-history scan (`ChatHistoryWholeScan`) must not feed a network refresh again. Reactions go through
  `messageWithReactionsProcessingManager` (1 s batch) and `AccountViewTracker.updateReactionsForMessageIds` (20 s per
  message). Polls: the chat reports the open polls on screen with `AccountViewTracker.updateVisiblePolls`
  (`ShownItemsReport` sends only changes, and [] while the node is out of the hierarchy, the app is in the background, or
  on deinit); the tracker refreshes them every 30 s while reported, the first fetch on coming on screen still skipped by
  `PollFetchThrottle`. iOS turns on `setPollRefreshFollowsVisibility` in `AccountContextImpl`, so history views register
  no polls: **a new screen that shows live poll results must report them through `updateVisiblePolls`**, or its polls are
  never refreshed. The Mac keeps the view-based refresh (flag off). Tests: `PollRefreshRegistrationsTests`,
  `ShownItemsReportTests`.
- **Translations and fact-checks: one request per message at a time, then a doubling wait** (`PerKeyRequestBackoff`, 5 s
  to 5 min). The requests swallow their errors, so after each one the chat reads the messages back from Postbox: an
  attempt helped when its message has the translation (the fact-check is no longer pending) or is gone, and leaves no
  wait; only the others count. The key is the content asked about (`ChatTranslationRequestKey`: message, target
  language, text and last edit date; `ChatFactCheckRequestKey`: message and the pending fact-check's hash; never the
  message's version, which views, reactions and the pending write itself bump). An edit drops the translation
  (`mergedServerMessageUpdate`) and brings a new fact-check hash, and with a key by message alone the edited message
  waited for every earlier attempt, up to 5 min (review 2026-12-03). The batch is keyed from the messages in the history
  on screen when it goes out. Do not send them from the range handler without the gate: each visible-range change at
  least a second apart sent them again. Tests: `PerKeyRequestBackoffTests`, `ChatMessageRequestKeysTests`.
