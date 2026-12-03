# Opening a channel at a post, News feed, opening a post from the feed

## Opening a channel at a post (history fill and the poll gate)

Measured 2026-10-13:
the Postbox `MessageHistoryView` issues no request; the round trips before a chat shows messages all
come from TelegramCore around it. Four facts keep the critical path at one `messages.getHistory`:

- **A history fill stores before it resolves.** `fetchMessageHistoryHole` stores the messages and
  closes the hole in its first transaction; reply targets, custom emoji files and stories follow, and
  the follow-up re-adds the messages whose reply targets arrived so a view (which watches its own
  chat only) re-renders them. Forums and monoforums keep thread resolution before storage.
- **The around fill learns the top from the server.** `offset_id_offset` is the 1-based position of
  the anchor from the newest message and the server does not fill downward, so the hole closes to the
  top exactly when the newer ids returned number one less than it (`aroundHoleFillRange`, tested in
  `AroundHoleFillRangeTests`). `inexact` vetoes it; the bottom is never inferred.
- **Plain channels request no forum topics.** Every channel post is stored with `threadId = 1`;
  `resolveForumThreads` skips peers that are neither forum nor monoforum (`peerCanHaveForumThreads`).
- **An unjoined channel's view does not wait for the poll.** `wrappedMessageHistorySignal` still
  resets the read state and adds the full hole first, and `keepPollingChannel` still runs (with its
  1.0 s start delay), but the Postbox view is created at once. The profile warmup
  (`keepPeerInfoScreenDataHot`, eight tag views) starts after the first loaded history view.
  The full hole is added once per unpolled period (a flag on the channel's polling context), and a
  fill that closes the hole to the top advances the channel state's `synchronizedUntilMessageId`, so
  the chat's re-subscription after a fill does not wipe it and the poll does not seed a gap hole over it.

## News feed API switch (`TELEGRAM_NEWS_FEED_API`): on

The feed API is on: the schema (layer 236) has it again (`feed.*`, `updateReadFeed`, `channels.editChannelNews`,
`channels.joinChannel`'s `for_news`, the `channel` constructor's `in_news`), and the condition is defined for TelegramCore
and its tests (`"-DTELEGRAM_NEWS_FEED_API"` in both `copts` of `submodules/TelegramCore/BUILD`, and
`.define("TELEGRAM_NEWS_FEED_API")` in both targets of its `Package.swift`), since the upstream 13.5 import (91a390571).
From 2026-10-16 the feed was parked server-side at layer 232, whose schema had none of it; the switch stays so that it
can be parked again by removing the define, not code. How a parked API behaves and what to change is in
`submodules/TelegramApi/CLAUDE.md`, "Parking an API". What matters for the feed:

- **Parked, TelegramCore answers with empty successes.** Only the lines that use a feed Api symbol, or read the
  `in_news` bit, are wrapped in `#if TELEGRAM_NEWS_FEED_API`; each `#else` sends nothing (an empty For you batch, an
  empty Added page, a read mark kept local, interests left unchanged), so no context retries. The feed models, contexts,
  page storage, grouping, caches and read state compile either way.
- **One gate hides News.** TelegramCore exports `newsFeedApiIsAvailable` (Swift defines are per module, so the app
  cannot test the condition itself), and `isNewsFeedEnabled(appConfiguration:apiIsAvailable:)` in `NewsFeedSupport`
  returns false while it is false, before the `dev` flag and the `news_feed_enabled` kill switch. Every News surface
  outside the News modules reads that gate: the tab (`ApplicationContext` → `TelegramRootController`), the channel
  bar (Join or Mute/Unmute instead of the island) and the title's mute badge. Parked, `NewsScreen` is still created,
  like the hidden Calls tab, but never loads, so no feed context starts. There is no `#if` on the app side: a new News
  entry point must go through the gate.
- **The tests are their own module.** The define must be in both TelegramCore targets: without it in the tests' target
  the feed's tests wrapped in the condition (`FeedApiConversionTests`, `FeedEventReporterTests`,
  `NewsTelemetryMockServerTests`, `AddedFeedReadCoalescingTests`, `AddedFeedReadWriteTests`, parts of
  `FeedSponsoredMessagesContextTests` and `ReadMetricsContractTests`) compile out silently; `ParkedApiTests` fails when
  the two targets disagree. The parse of a channel's `flags2` bit 21 is a bit test, not an accessor, so a raw read
  compiles in a parked build too.
- **Stays on either way:** the pinned-message skeleton (fed by the constructor's `pinned_msg_id` and by
  `channelFull`'s), no read state for unjoined channels (below), and the history-open request chain (above).

## Opening a post from the News feed: the cached post first

Reachable only while the feed is on (see "News feed API switch" above).
The feed stores every post it shows into the channel's history (inside the hole). Opening a post
from the feed passes `cachedAnchor: true` in `ChatControllerSubject.message`, which the history
view turns into `includeAnchorWhileLoading`: a Postbox view opened around a message that is stored
but still inside a hole then carries that message and its album as entries while it reports
`isLoading` (`MessageHistoryView.isAnchorOnlyWhileLoading`, `PostboxTests`
`MessageHistoryViewAnchorWhileLoadingTests`). Views without the flag keep no entries while loading.
The chat applies the partial view scrolled with the post at the bottom (top edge at the top when
taller). Both measure the post without its date header's space
(`ChatMessageItemView.attachedDateHeaderInset`, `ListViewScrollToItem.excludesAttachedHeaderSpace`):
alone in the view the post carries its day's header, which moves to an older post of the same day once
those load, and a tall post held by its top edge moved with it. The chat also reports the partial
view as loading earlier so the existing placeholder stacks its skeleton bubbles above it, and applies
the loaded view in place (`ChatHistoryViewScrollPosition.pinnedAnchor` /
`.keepInPlace`, resolved in the history node from the post's relative offset). The partial view
reports the history as still loading (`historyState`), so the profile warmup and the pinned-message
view start after the fill as for any other open, and it makes no read claim (`maxReadIndex` is nil,
so no unread separator lands above the post). While the post is pinned and its surroundings have not
loaded, the view reports no hole-fill restart, so a hole operation on the channel (the poll's, or any
other) cannot restart the history around a post that is still inside the hole.

**A channel the account is not a member of has no read state** (For You channels, and channels added only
to News, which stay `.left`): the server keeps none, so the client keeps none either
(`TelegramCore/Sources/State/NonMemberChannelReadState.swift`). Opening one installs a fixed state with
nothing unread and nothing counted (`maxKnownId: Int32.max - 1`), interactive reads do nothing, the
server's read-state operations for it are skipped in replay, and the synchronizer confirms anything queued
for it without sending; dialogs fetched for chat folders store no read state for it either. The state's
`maxIncomingReadId` is 0 on purpose: replaying `.ResetReadState` and validation both keep a local mark that
is ahead of the server's while it reports unread (`localReadMarkIsAheadOfServer`), so a higher one would block
the state a join brings in, which can itself be 0. **A join does
not reliably fetch the dialog:** `initialStateWithPeerIds` judges the stored, still non-member channel and
builds its chat info from stored notification settings, which opening the chat has fetched, so
`resolveMissingPeerChatInfos` asks for nothing. A stored channel that becomes a member therefore queues a
read-state validation itself (`channelJoinNeedsServerReadState` in `updatePeersCustom`). Monoforums (a
user's direct messages with a channel) keep their read state whatever the participation status. A chat
opened from News also shows no unread badge on its back button
(`NavigateToChatControllerParams.showsUnreadChatsBackBadge`).

## What the feed writes (measured 2026-12-02)

Every post the feed shows is stored in Postbox (`storeFeedMessages`, `.Random`), so the write volume follows the number
of posts fetched, not what is read. A SQLite probe of Postbox's table shapes (non-compact tables are a rowid table plus a
key index, compact ones `WITHOUT ROWID`; every index row of a new post lands on its own random 4 KB leaf) gives, in WAL:
a 100-post For you batch 3-4 MB (7-10 pages per new post; a channel seen for the first time adds its hole-index
initialisation, 14 flags and 14 full holes, and its anchor, peer and cached-data rows), a 40-post load-more about 1.6 MB,
a 50-result search about 1.1 MB (the same call site, ForYouFeedContext.swift:61), rewriting 100 stored posts about
1.25 MB, the 300-item For you snapshot 0.09 MB, the 200-entry Added window about 45 KB. About 34 MB a day is therefore
about a thousand posts. Two rules keep the rest out (Nanogram): a stored post the server sent back unchanged is not
written again (`feedStoredMessageIsCurrent`), and Added's read commit writes only the read state, never the window
(`addedFeedSnapshotReadMark`). The first rule has an exception: a post that shows a peer the same page changed (a
channel's new title, photo or badge) is written anyway (`feedStoredPeerChanged`, `feedMessageShowsAnyPeer`). The feed's
rows read their messages through a `MessagesView`, which re-reads a message only when the message is written, never for
a peer write, so an unwritten post would keep the channel as the view first read it. A channel change stored by another
path (the update stream, a chat opened) still reaches an unwritten post's row only when the feed's ids change. The device check is the "Postbox WAL writes by transaction" log line (frames per commit by
call site). The batch sizes (`forYouRefreshBatchLimit` 100 on every open after 10 minutes, load-more 40, search 50) are
what moves the total; the owner kept 100 (2026-12-02).

## For you in memory: a window of 300 (owner decision 2026-12-02, B1)

`ForYouFeedContext` keeps what the feed knows in `ForYouFeedWindow`: `all`, in feed order, as references (no message is
read for them), and the window `all[lowerBound ..< upperBound]` its state publishes as `items` (at most
`forYouWindowLimit` = 300). A batch that grows the window past that drops what lies farthest from the reading position
(`setReadingPosition`, the topmost post row on screen): it keeps the 300 items centred on that post as far as the
window's ends allow, so a refresh read at the top drops the bottom and a load-more read at the bottom drops the top.
Without a reading position in the window, a refresh keeps the top and a load-more the bottom. A refresh landing while
the window is below the top leaves what it shows; its posts wait above (`itemsAbove`, and the New posts pill counts
them). The window's top edge brings back up to 100 dropped items (`loadAbove()`); its bottom edge does the same in
`loadMore()` before anything is asked from the server; `showTop()` puts the feed's top in the window (a scroll to the
top, a pull, Reload Feed). `all` keeps at most `forYouRetainedLimit` = 900 items: past that the items farthest from the
window go, from the end first, never the window or the top 300, which is what is stored (`forYouSnapshotLimit`), so a
relaunch still opens on the newest posts. What retention drops is gone for good, not brought back by an edge: scrolling
back up goes from the window's top straight to the stored top 300 (the dropped run between them is skipped), and the
items dropped below are not asked again (the bottom edge asks the server for its next batch, `feed.getForYou` has no
offset to ask for them). So memory holds up to 900 item references, of which only the window's 300 have their messages
read; the edges bring back only what the 900 still hold. The screen resolves messages and builds rows for the window
only.

## Stored posts of channels the user is not in go again (owner decision 2026-12-02, B2)

Upstream has no mechanism for it: a non-member channel's stored history is cleared only when the chat is left or cleared
(`_internal_clearHistory`), so the feed's ~1000 posts a day stayed forever. The rule (`FeedStoredPostsCleanup.swift`) is
narrow on purpose:

- **Only what the feed added.** `storeFeedMessages` records a post it adds (it was not stored before; `.Random`) of a
  broadcast channel the user is not a member of, by day, in the feed's cache collection (kinds 5, a day's posts, and 6,
  the days). A post stored before by anything else is never recorded. Records past 90 days go unexamined.
- **Not the posts of earlier builds (NEWS-60).** Recording started with B2 (03b86f498), so the posts the feed stored
  before it have no record and are never cleaned. Only the 13.5 builds before B2 stored any: the feed fetches and
  stores posts only with `TELEGRAM_NEWS_FEED_API` defined, which TelegramCore's BUILD does from 91a390571 (2026-12-01;
  the 13.1.1 and 13.2 imports had the `#if` without the define), so that is a day or two of use, about a thousand posts
  a day of News. The database does not shrink below what was there at the update, and the first week's runs evict
  nothing (`feedStoredPostsRetentionDays` = 7: no record is old enough yet).
  Whether to clean that backlog with a one-off backfill is decided after the "FeedCleanup" log of a night on the
  charger (device check NEWS-D09).
- **When.** The BG processing task (on a charger) runs `TelegramEngine.Feed.cleanupStoredPosts` before its database
  optimization (`AppDelegate.runCacheReindexTasks`): records 7 days old or more by the device clock, at most 2000 posts a
  run in transactions of 250, asking before each whether the task's time is up or the user is back. A "FeedCleanup" log
  line counts what a run looked at, evicted, kept and forgot.
- **Kept for good** (the record goes): the channel was joined since or is not a broadcast channel; the post (or a
  message of its album) is not under a hole in every space of its channel: the main history, each of its tags the seed
  tracks holes for, and its thread (`feedStoredPostLiesUnderHoles`); a fill made it part of a history the user saw, and
  removing it would leave a gap no hole marks (docs/state-sync.md, the no-hidden-gap rules); a tag summary's range takes
  it in (`feedStoredPostRemovalChangesACount`: Postbox subtracts one per removal but adds one on a store only above the
  range, so the profile's counts would drift); it is unsent, failed or carries custom tags.
- **Kept for good when another chat names it** (the record goes as soon as that is stored, before any run): a message of
  another chat replies to the post or a message of its album ("Reply in another chat", by anyone, the user's own sent or
  unsent reply, an edit that adds one), or a draft of another chat replies to it or forwards it. Nothing fetches a reply
  target again once it was stored when the reply came (`withResolvedAssociatedMessages` and `resolveAssociatedMessages`
  skip stored targets), so an evicted target would lose that reply's header for good, and a draft's panel drops a reply or
  forward whose message is gone. Postbox hands every transaction's references to another chat to the seed
  (`SeedConfiguration.messagesReferencedFromOtherChats`: the `associatedMessageIds` of every `addMessages` and
  `updateMessage` input and of every chat or thread interface state set, the only ways new attributes and drafts enter
  the database); TelegramCore's seed passes them to `feedStoredPostsKeepReferenced`. A forward draft's ids live in the
  UI's opaque data, so `ChatInterfaceState.update` hands them over in `OpaqueChatInterfaceState.forwardMessageIds`, and
  `setOpaqueChatInterfaceState` calls the same function. The channel's own fill does not protect the post: the first open
  of a channel outside the chat list in a launch holes its whole history again (`AccountViewTracker`'s channel history
  view).
- **Kept for now** (looked at again next run): the channel is in the chat list, in a chat folder (included, pinned or
  excluded) or open in a view (`Transaction.openViewReferences`: a history view, its profile's media counts); the post or
  a message of its album is in the stored For you snapshot or Added window (filter 0), held by a live feed
  (`Account.feedLiveReferences`: For you's kept items) or an open view (feed rows, search results, a message view), in
  Downloads, pinned (tag or the channel's pinned message), carries local tags, or a stored message of its channel replies
  to it or was forwarded from it (`MessageAttribute.associatedMessageIds`, the forward source; a channel with more than
  5000 stored messages is not scanned and keeps its posts).
- **Evicted** otherwise, with `Transaction.evictMessages`: removed as a deletion removes it, but no media file is touched
  (Downloads and saved media keep theirs) and it is not recorded in `RecentlyDeletedMessages`, so a history fill within
  five minutes still stores it and a later feed batch stores it again.
- Not checked, by design: sent forwards in other chats (Saved Messages included) carry their own copy; a story's
  channel-post area asks the server (`getMessagesLoadIfNecessary`, `skipLocal`).
- Not covered: a reference stored while the post was not stored (its fetch failed for good, or leaving the channel
  removed its history, as upstream does) is not seen when the feed stores the post again later: that reply's header was
  missing before, and an eviction leaves it so. Seeing it would take an index of every stored reply by its target.

**Owner decisions 2026-12-02** (details in `submodules/TelegramUI/Components/News/CLAUDE.md`, "What opening News costs").
The For you refresh batch stays at 100. Added's read commit (the read state row and `feed.readFeed`) runs at most once
every 3 s while Added is read, with the highest mark of that time, and at once when the reading stops, the app
resigning active included (`addedFeedReadCommitInterval`, `AddedFeedContext.flushRead`); it ran every 0.5 s. No commit
is cancelled with the feed, and the first page re-sends a local mark the server is behind (`addedFeedReadMarkToResend`),
so the mark is not lost to a kill after the window stored it. Added's revalidation (two `feed.getFeed`, whose posts are
stored like any page's) runs only while Added is shown and at most every 30 s; an ask within the 30 s runs at their end
if Added is still shown (`newsAddedRevalidation`). News loaded beside Chats at launch builds only the page it opens
on and asks for no posts' media until it is first opened (`NewsPreload`), so a launch that never opens News fetches no
feed thumbnails.

