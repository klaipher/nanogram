# Postbox — agent notes

Who may import Postbox (the Postbox → TelegramEngine refactor rules and its guard) is in the root `CLAUDE.md`. Upgrading the SQLCipher it runs on: `submodules/sqlcipher/CLAUDE.md`.

## `SqliteValueBox` self-heal policy

Tested in `Postbox/Tests/SqliteValueBoxRecoveryPolicyTests.swift`. The app and its extensions share one WAL database:

- **Only the owner deletes.** Deleting the database to recover is done only by the owning read-write connection
  (`removeDatabaseOnError` is folded with `!isReadOnly && !isTemporary` in `init`), always as the whole `db_sqlite` +
  `-wal` + `-shm` set (`removeDatabaseFiles`), and never on a transient result. Deleting `db_sqlite` alone makes the
  relaunched app share the extension's still-mapped `-shm` with a different WAL file (repeated "Corrupted DB at step,
  dropping").
- **The schema probe gives no verdict on transient errors.** `SQLITE_BUSY`/`LOCKED`/`IOERR`/`CANTOPEN`/… make it return
  `.unavailable`; lock contention (`BUSY`/`LOCKED`/`PROTOCOL`) is retried exactly once (each attempt already waits the
  5 s busy timeout), then the owner crashes without touching files while a non-owner reports no database. The crash is
  deliberate: `accountWithId` maps the owner's `.error` to a permanent `.upgrading(0.0)`, so returning nil would hang
  the launch screen.
- **Probe results (busy, disk full, I/O) never feed a deletion fallback**: they clear on relaunch or when space is
  freed, and deleting the account database is not a recovery.
- **The one valve is a failed `sqlite3_open_v2`** (`Database.open`): the owner records the failure in
  `db_sqlite-open-failures` and wipes on the third consecutive one, but only for errnos deleting could fix (EISDIR,
  EIO, unknown). EPERM and EACCES (data protection before first unlock), descriptor exhaustion, out of memory and disk
  full never advance it; a successful open resets it.
- The same owner fold gates in-place reencryption (`forceEncryptionIfNoSet`): a non-owner never rewrites the live file.
- `.tempkey` creation in `BuildConfig.m` is serialized across processes with `flock` on `.tempkey.lock`: two
  generators would each key a database with material only one of them persisted.

## Postbox shared-media removal (deferred design: tombstones)

`Transaction.updateMedia(id, update: nil)` is meant to remove a media from every message that carries it. Its one use:
the server answers a web-page update with `webPageEmpty` (no preview for that URL) and `UpdateInterpreter`
turns it into a nil media update (replayed through `updateMessageMedia(transaction:id:media:)`). The intended end state
matches a fresh store of such a message, which has no web-page media.

**Open defect:** it works only for media **embedded** in a single message (the message is rewritten and an
`.UpdateEmbeddedMedia` operation is emitted). For a **shared record** — two or more messages carry the same media id,
which pasting or forwarding the same link produces, since web-page ids are stable per URL —
`MessageHistoryTable.updateMedia` only decrements the record's reference count: the record stays, every message keeps
the preview, and views are not told, because `updatedMedia[id] = nil` on a `[MediaId: Media?]` **deletes the key**
instead of storing `.some(nil)`. Each further empty update decrements again, so the record is freed while messages
still reference it. The root cause: the media table knows only a *count* for a shared record, not which messages
reference it; the only reverse lookup is `enumerateMediaMessages`, a history scan.

**Decided design, not implemented yet: a tombstone.** Rewrite the `Direct` record into a flagged row whose `get`
returns no media, leave the reference count untouched, and record the removal with
`updatedMedia.updateValue(nil, forKey: id)` so live views drop it (the history view's `updateMedia` already handles
`.some(nil)`). Every render then omits the media, the count stays honest so the row is deleted on the final
dereference as today, and a later real update for the same id revives it for every referencing message at once.

- Do **not** delete the row immediately: the stale ids left in the messages' reference arrays would corrupt the count
  when the same id reappears (old messages would resolve a new message's embedded copy, and their later removal would
  decrement a count they never contributed to).
- The fully correct alternative is a reverse index (media id → message indices) beside the reference arrays, which
  also lets the per-message tag recomputation in `updateMessageMedia` run. It needs a version bump and a rebuild from
  the scan, so it replaces the tombstone only if a tag turns out to derive from the web-page media rather than the URL
  entity.
- Tests belong in `submodules/Postbox/Tests/` on `PostboxFixture` (two messages sharing one media, then an empty
  update).

## Unread counters (`MessageCountersIndex`)

The unread mention, reaction and poll-vote counters live in their own index, not in tag summaries
(`MessageCountersIndex.swift`, tables 86-88; design: `docs/superpowers/specs/2026-11-10-unread-counters-design.md`).
Per `MessageCounterKey` (peer, thread or nil, one `MessageCounterKind`) it holds the member ids the server counts,
holes (id ranges of unknown membership) and `MessageCounterStats` (count, known members, lowest member, confirmed).

- **A key without stats ignores every event.** Only `Transaction.resetMessageCounter` creates stats (one hole
  `[1, top]`, the server's count); its answer's ids, stored in the same transaction, are counted members that leave
  the count confirmed. A reset learns its answer's messages already stored; one stored again later in the transaction
  is the copy the count was taken with, so it moves the membership, not the count, and the reset's holes are dropped
  only at the commit (`resetAnswerIds`, `finishTransaction`).
- **The rules decide by what the key knew** (`MessageCountersIndex.setMembership` / `delete`), never by storage: a
  reset forgets what the key knew, so a stored message inside a hole is unknown until learned. A known member that stops
  being one is −1; a known non-member (outside every hole, or recorded inside one) that becomes one is +1; an unknown id
  that turns out to be a member leaves the count and unconfirms it (unless an answer listed it); an unknown id that is
  not a member, or is deleted, is recorded and unconfirms the count only while the holes still hold counted members
  (`count > knownMembers`). An unknown id deleted with nothing uncounted still writes the stats as they are: the version
  moves, so an answer taken before the delete (which counted the id) is raced, not confirmed one above the server. So
  does an unknown id recorded as a non-member, though the count stays: an answer in flight may have counted it (the
  counters world tests' `readBeforeCommit*`), so the version never moves only on changes of the count. An
  update that leaves a message's kind as it was never makes a known non-member of it a member (`setMembership`'s
  `wasMember`): the server said it is none since, and an unseen attribute can be stale (a read elsewhere never told)
  where a seen one cannot.
- **A read here not acknowledged keeps its message out** (`SeedConfiguration.messageCounterPendingReads`: a pending
  message action type and the kinds it covers): while one is pending for a message, a version of it stored counted as a
  member of a covered kind is kept out of it (a server copy from before the server had the read), and the message's keys
  of that kind are unconfirmed and their version moved (`MessageHistoryTable.storedVersionCounterKinds`); the version
  stored is the one the read leaves (`SeedConfiguration.messageCounterKeptOutVersion`: those kinds seen), so the UI
  shows it read and a later rewrite of it counts nothing again. The writers
  outside the message table keep to it in TelegramCore: a reset's answer is not written while a read is pending
  (`writeServerMessageCounter`), a fill's members leave pending ids out (`fillMessageCounterPage`).
- **Invariants:** `count >= knownMembers`; no hole ⇒ `count == knownMembers`; `lowest` is the lowest member. A
  confirmed key that counts nothing keeps no holes, nor does a reset whose own answer's members make up its count (at
  the transaction's end). A count equal to known members learned at other times keeps them (a stale member among them,
  read elsewhere with its update lost, would hide a counted one in a hole; a jump fills it first). Dropping them moves
  the version and notes the change even when the write is only a confirmation: their ids become known non-members,
  whose deletes change nothing, so an answer taken before (which may have counted one) is raced.
- **A fill names the page's members** (`fillMessageCounterHole(_:range:memberIds:count:)`): they become counted
  members whenever their messages are stored, a member the page leaves out is −1, and the page's count confirms.
- **The message table is the only writer besides the `Transaction` API**: `processIndexOperations` moves the chat's
  keys and the message's thread keys on every insert, update and removal, and `updateEmbeddedMedia` on a media-only
  update, with each message's kinds from `SeedConfiguration.messageCounterKinds`; a removal and insert of one id (a
  re-store under a new timestamp) is an update, and keeps the message's pending actions (a read here not acknowledged
  stays pending, so the server's copy stays out); an update that gives the message another id is a removal of the old
  id and a store of the new one. A shared (`Direct`) media record's update reaches no message, as for tags.
  `removeMessages` takes unstored ids out of the chat's keys and the thread keys that hold them; `clearHistory` and
  `removeMessagesInRange` cut members and holes (a thread's clear also unconfirms the chat's keys); a clear by
  timestamps unconfirms the chat's keys and, for a thread's, that thread's, not another thread's. A thread key moves
  only if it has stats.
- **A change is seen once its transaction commits** (`MessageCounterChanges`): a page reads
  `Transaction.messageCounterChangeMark()` when its request goes out and asks `messageCounterChanged(_:since:)` when it
  writes; its own stores in the writing transaction are not a race. In memory only. A read here the server
  acknowledged moves the key's version and is seen as a change, its stats as they are (`touchMessageCounter`).
- **TelegramCore's forget rules keep two records in memory**: a clear (`noteMessageCounterClear`,
  `takeMessageCounterKeysMovedAfterClear(since:)`) and a write from an answer ahead of the store
  (`noteMessageCounterWriteAhead`, `takeMessageCounterKeysMovedBeforeCatchingUp(caughtUp:)`), each with the key's
  version, and hand back the keys whose version moved since. A write ahead takes the version its transaction commits
  with: `finishTransaction` dropping a reset's holes moves it, and is part of the write. `getMessageCounterKeys(where:)`
  lists the keys whose stats a filter takes.
- **The views carry the stats** of the kinds they ask for (`ChatListEntrySummaryComponents.counterKinds`): a chat list
  row its chat's keys, a thread index item its thread's (`messageCounters`); a folder's counter test
  (`ChatListFilterPredicate.messageCounterKind`) reads the chat's key and is re-checked on a stats change alone.
- **The old unseen-tag summaries are converted once** (`MessageCounterConversion.swift`, metadata key 7, in the main
  app's first transaction at open: an extension opening the database first leaves it unconverted and unmarked, so the
  conversion never runs within an extension's limits; no `userVersion` bump, so an older build still opens the
  database): each summary of the seed's
  `legacyMessageCounterTags` becomes its key, unconfirmed, unless the key has stats or its chat or thread keeps no key
  of the kind (the seed's `messageCounterKeptKinds`: the old summaries had every thread, an ordinary reply thread keeps
  none), its hole up to the summary's top or the chat's newest stored message, its count the summary's less the reads
  here still pending on messages that carry its tag (`messageCounterPendingReads`; the old UI subtracted them); the
  tags leave the stored messages, and
  the summaries, their tag-space holes and invalidations go. The bits stay retired.
- Tests: `Tests/MessageCountersIndexTests.swift`, `MessageCountersMaintenanceTests.swift`, `ChatListViewCounterTests.swift`,
  `MessageCounterConversionTests.swift`,
  `MessageCounterStatsViewTests.swift` (`PostboxViewKey.messageCounterStats`), and `MessageCountersReferenceTests.swift`:
  random sessions against a server model, every invariant after every operation, a confirmed count equal to the
  server's, the known members exact outside holes.

## A history anchor per chat, and where a store lies (no hidden gap)

The rule (TelegramCore's `docs/state-sync.md`, rule 31): in every space of a chat (its main history, each tag's space,
each thread's), no server message is missing below the newest stored one outside the space's holes. Postbox keeps it
for every writer, so a writer added later is safe without knowing it.

- **An anchor per chat** (`MessageHistoryAnchorTable`, for the chats `SeedConfiguration.messageHistoryAnchoredNamespaces`
  names, per message namespace): the newest id at or below which every server message of every space is stored or
  under a hole of its space; `.none` when nothing is known complete. A chat with no row takes the seed's
  `initialMessageHistoryAnchor` at its first read, which is then stored; a stored one is read through the seed's
  `storedMessageHistoryAnchor`, whose answer is stored instead (TelegramCore's: a channel's is the higher of the row and
  its state's mirror). Before and after every store the anchor rises to just below the lowest main hole above it, never
  above the newest stored message (`raiseMessageHistoryAnchor`): before, so a message that took its id in place
  (`updateMessage`, which moves no anchor: the account's own send) is not holed below the store above it. An `.InOrder`
  store moves it to its highest id; otherwise only `Transaction.setMessageHistoryAnchor` moves it (TelegramCore's
  `HistoryAnchors.swift`: too-long answers, dialog tops, pts jumps, fills that reach the top, a cleared history, the
  account reset); a caller that raises it on the main history's holes alone adds those it passes to every space first
  (`addHoleInEverySpace`), as a fill to the top does. Every anchor write, and the first read's, raises it at once as
  well (the Lean history model raises after every write, 2026-12-01): written below stored messages with no main hole
  between (a chat-list page's pts jump below the stored top, a fill to the top below a newer stored post), it no longer
  leaves the chat decided by the lower anchor until the next store, where in-order delivery cleared a hole added in
  between. So a writer adds its holes before it writes the anchor (TelegramCore's replay raises a channel's
  synchronized-until anchor after its previous-state holes, `applySynchronizedUntilRaises`).
- **Every `addMessages` names where its messages lie** (`AddMessagesLocation`), and `storeKeepingHistoryAnchor` applies
  it for an anchored chat:
  - `.Random` and `.UpperHistoryBlock`: a new message above the anchor holes `[anchor + 1, id − 1]` in every space it
    lies in (`addHoleBelow`: the main history without the tag fan-out, each of its tags, its thread).
    `.UpperHistoryBlock` (a dialog's top) also drops the holes above the batch's highest id when nothing of the chat is
    stored above it and it lies above the anchor (`clearHolesAbove`).
  - `.InOrder`: proves the history complete from the anchor to its highest id, removes the holes there (the main
    history's, and those of the threads it delivers to, over the whole batch: a page of the difference or a push of
    several messages arrives as one, `StateReplayBatching`, and its ids in no such thread lose that thread's hole too,
    `testAnInOrderBatchClearsEachDeliveredThreadOverTheWholeBatch`) and moves the anchor; onto `.none` it proves nothing
    below its lowest id, which is holed in every space (`addHoleInEverySpace`: the main history, its tags, and every
    thread with a stored message or an initialized hole index; the threads table lists the former with two key reads per
    thread, `MessageHistoryThreadsTable.threadIds`, since a plain channel's thread 1 holds every post), and clears no
    hole inside the batch, which one message at a time would (`testAnInOrderBatchOntoNoAnchorKeepsTheHolesInsideIt`).
    Holes above it go only where nothing is stored above, and only for a batch above the anchor: one at or below it (an
    owed message a fill to the top passed, the page above it deleted since) proves nothing of what lies above it, so
    the next owed message and a message stored just above the anchor under a hole keep their holes, and the batch's own
    messages wait under theirs for a fill (`testInOrderDeliveryBelowTheAnchorKeepsTheHoleOverTheNextOwedId`,
    `testInOrderDeliveryBelowTheAnchorKeepsTheHoleOverAStoredMessageAboveIt`,
    `testADialogsTopBelowTheAnchorKeepsTheHoleOverTheNextOwedId`; at the anchor itself
    `testADialogsTopAtTheAnchorClearsNoHoleAboveIt`, `testInOrderDeliveryAtTheAnchorClearsNoHoleAboveIt`).
  - `.Fill(space, threadId:, range:)`: in its own space only what lies between the space's floor (the highest of the
    anchor, the space's newest message stored before the page, read beside the anchor, and a thread's fill mark) and
    the range, or the page's lowest message when the page lies below the range (a confirming chat's plan cut just above
    a candidate), outside the space's holes (`holeFillSpaceBelowPage`: a comment link's page above a thread closed to
    its top earlier says nothing of the comments made since, nor a private chat's page of a message the account's
    difference still owes below it); a fill over its hole adds nothing there. A main fill holes the
    other spaces below its range only, any other fill holes the main history and the message's other spaces below each
    message.

  A chat the seed does not anchor stores as before. Tests: `MessageHistoryAnchorTests` (its reopen over the same value
  box, `PostboxFixture.reopen`, checks what the table wrote), `MessageHistoryThreadsTableTests`; TelegramCore's
  differential test 5 (`HistoryIndexDifferentialTests`) runs these rules against the Lean model's history store, one
  operation at a time.
- **A thread's fill mark** (`MessageHistoryMetadataTable`, prefix 18, per thread and namespace): the newest id a fill of
  the thread's own space saw with nothing unproven below its page, so every message of the thread made since has a
  higher id. `addHoleInEverySpace` starts the thread's hole just above it (a too-long answer right after a comments open
  asks the opened thread nothing again). `Transaction.raiseMessageHistoryThreadFillMark` raises it only when every id
  from just above the thread's floor (the higher of the chat's anchor and the mark) to the page's newest is closed by
  the fill or under one of the thread's holes: a page above ids made unseen after the thread was closed to its top
  proves nothing of them. It never lowers; `clearHistory` drops the cleared thread's marks (the chat's: every thread's).
  A thread's clear leaves the chat's main and tag holes alone (they stand for every other message of the chat); only a
  chat's clear removes them (until 2026-12-01 a thread's clear removed them too: a deleted forum topic or a cleared
  thread took the holes off the rest of the chat's history).
  TelegramCore raises it for channels only (`raiseHistoryThreadFillMark`), and counts it in what a fill of the thread
  proves (`historyFillSpaceProvenTop`): raised over comments left under the thread's hole, it outlives its page.

## A hole added under a loaded history view

A hole added after a loaded view was made clips nothing from its anchor and is not sampled for a fill
(`HistoryViewLoadedState.lateHoles`): the view keeps what it shows, and the transaction reaches it as a `.FillHole`
update. The chat answers that update by making a new view (`ChatHistoryListNode`'s `applyHole`), which reads the holes
from the table: with its anchor inside one, it is empty and loading. `aroundMessageHistoryViewForLocation`'s
`keepingMessageIdsUnderHoles` is the chat's way out: a hole never clips those messages (the ones it showed), and the
view still samples the hole for its fill (`MessageHistoryViewKeptMessagesTests`; TelegramCore's
`Sources/State/CLAUDE.md`, "A hole added under an open chat never hides what it shows").

**Neither view shows a message beyond a hole from what the chat showed** (the no-hidden-gap design's R6): an entry with
an id strictly between it and the block of ids the view was handed, or showed when a later hole came and since while
such a hole stands (a message stored afterwards below what it shows is held back as well as one above), that lies in a
hole and is not shown (not among the view's entries, or an entry a hole the view was made with clips: stored inside it
later and not kept) is held back (`HistoryViewHoldBack`: in the view's entries, not sampled) until the hole is removed. A store above the anchor with its
hole below it, or a too-long answer's top, thus waits for the fill instead of standing beside a missing message; a view
made without kept ids shows its newest messages and loads below them, as before (`MessageHistoryViewHoldBackTests`).

**A comment thread's view (`.external(.thread)`) holds back the same way**: its holes come from its input, but once
loaded it takes its thread's hole operations, so a hole added in the same transaction as a comment beyond it keeps the
comment out (`MessageHistoryExternalThreadViewHoldBackTests`). Its input is TelegramCore's (`ReplyThreadHoleTracker`),
made again from the thread's stored holes and newest message, which `PostboxViewKey.messageHistoryThreadHoles` reads as
they change without ever initializing the thread's hole index (`MessageHistoryThreadHolesViewTests`).

## A history view read inside a transaction tracks no holes

`Transaction.getMessagesHistoryViewState` builds a real history view and disposes it before the transaction ends. It
passes `trackHoles: false`: a tracked view's first hole still reached `messageHistoryHolesView` for that instant, and
the hole managers took it for an open view's and filled it (TelegramCore's core path sent a 100-message fill beside
every thread open's own, M5b). `isLoading` and the entries do not depend on `trackHoles`, which only gates
`firstHole()`. Keep any other one-shot view read the same way (`TransactionHistoryViewStateHolesTests`).


## Chat list views keep their windows exactly

A `MutableChatListView` keeps one `ChatListViewSpaceState` per space (the group's unpinned and pinned chats, a folder's
extra groups, a folder's own pinned chats), each a window of at most `halfLimit` entries on each side of the anchor. The
window is maintained, not refilled, and must always hold what a view opened now would hold:
`ChatListViewFillSkipTests.testRandomTransactionsGiveTheSameViewsAsRefillingEveryTime` compares every live view with a
fresh one, and with the refill-every-time test mode (`ChatListViewTestHooks.alwaysRefillSpaces`), after every random
operation.

- **A half is exhausted when it holds every entry of its side.** A fill sets it when the table had fewer entries than
  asked for (for the pinned spaces, loaded in one query: when the half took every loaded entry of its side). A fill
  queries only a half that is neither full nor exhausted, so a folder that matches fewer chats than it shows never
  scans its group again unless a row leaves a half that left a chat out.
- **Every entry goes in through `insert(entry:)`.** Beyond a half's farthest row: a full half refuses it and is no
  longer exhausted; a half that is not full and exhausted takes it directly (it is the next one); otherwise the fill
  loads it. A half that drops its farthest row for a nearer entry is no longer exhausted. Nothing else resets the
  flags (a dropped duplicate does).
- **A folder's pinned chats (`.peers`) are replayed chat by chat, never operation by operation.** The space takes
  its chats from every group and keys each by its place in the folder's list (`peersSpaceEntry`, shared with the
  fill), so a move between groups (archive, unarchive) reaches it as a removal from one group and an insert into the
  other at the same row, in the groups' dictionary order. `replayPeersSpace` takes every chat the transaction's chat
  list operations name, removes its rows and inserts its entry as the table has it now (an edit in place is put back
  too, so the row is built again). Replayed one operation at a time, an insert that came first landed on the held row
  (the existing-index assertion in `insert`, a no-op in release builds) and the removal then took it out: upstream
  loses a pinned chat above the folder's lowest pinned row this way (its refill puts back only rows below the lowest),
  and with the exhausted flags the only or lowest one was lost as well.
- **One test decides membership** (`groupPredicate`: the folder's filter, or "not hidden"), for fills, for the
  table's inserts and for re-decisions. A folder decides again for the chats a transaction names
  (`chatListFilterChangedPeerIds`: peer, cached data, read state, thread summary, notification settings, the filter's
  counter, and the chats that read these through an associated peer); a change that can move any chat (the global
  notification settings, the contact list, the hidden chats) rebuilds the view in `MutableChatListView.replay`. A new
  input of a folder's filter must be added to one of the two, or folders go stale.
- **A view goes out only when its window changed**: an entry in or out, a row's data, or what the fill loaded (a
  chat that came in below the oldest row of a half with more to load is only loaded by the fill). `fillSpace` does
  nothing, and rebuilds no arrays, when no half needs a query and nothing was inserted since the last fill.
- Tests: `ChatListViewFillSkipTests` (the random sessions, which move a folder's pinned chat between groups in half
  of their moves; the flags' cases one by one; pinned chats moved between groups; query and rebuild counts;
  benchmarks), `ChatListFilteredViewPinnedReaddTests`, `ChatListViewCounterTests`.

## Chat list rows are written only when they change; counting a list needs no list

- **A chat that keeps its place keeps its rows.** `ChatListTable.replay` re-places every chat with a history operation
  (a read mark, an edit) at the same index; its row is written only when its value differs
  (`justUpdateIndexInPlace`: the row holds the top message, which can move under a draft's or a minimum timestamp
  while the place stays). `ChatListIndexTable.commitWithTransaction` skips an index equal to the one the table read,
  except a chat with no row yet, which gets one (`chatListGetAllPeerIds` lists rows). The operations to the views are
  unchanged: a view still re-reads the chat. This saves statements, not WAL frames: SQLite leaves a byte-identical
  cell unwritten without dirtying its page (measured 2026-12-02: the same WAL bytes both ways, about 8% less time per
  read-mark transaction). `ChatListRowWriteTestHooks.writeUnchangedRows` restores the old writes
  for tests (`ChatListUnchangedRowWriteTests`; `ChatListFromScratchEquivalenceTests` compares two databases, one
  writing every row, from scratch after random transactions).
- **`PostboxViewKey.chatListTailCounts(groupId:count:)`** counts what `tailChatListView(groupId:count:)` without a
  filter would show (`entries`: the view's entries, a hole it stops at included; `chats`: the chats among them, an
  `EngineChatList`'s `items`) with a read of at most `count` keys, redone only when the group's rows, the hidden chats
  or a counted chat's peer change. It must keep the view's rules: the window is the group's `count` top rows less the
  hidden chats (a hole stays, also one whose index names a hidden chat, as in `groupPredicate`); with that many rows the lowest is the view's `earlierIndex`; `ChatListView.init` leaves out a channel
  whose associated peer is a user and keeps only the highest hole and what is above it. A change to those rules in
  `ChatListViewState.sample` or `ChatListView.init` changes this view too (`ChatListFromScratchEquivalenceTests`
  compares it with a tail view made from scratch; TelegramCore's `ChatListTailCountsTests` with `EngineChatList`).
  Use it, through `TelegramEngine.Messages.chatListTailCounts`, wherever a screen keeps a chat list only to count it.
  It lives in a combined view, so `ViewTracker.refreshViewsDueToExternalTransaction` refreshes the combined views that
  hold one (`chatListTailCountsViews`), as it refreshes the chat list views it stands in for
  (`ChatListTailCountsViewTests`; `PostboxFixture.openAnotherProcess` opens a second Postbox over the same value box).
- **After another process's write only some views are refreshed.** The app notices it at the start of its next
  transaction (`PostboxImpl.afterBegin`) and refreshes history, chat list, unsent, read-sync and peer views and the
  combined views holding tail counts or a `.linkedChatsSummary`; no other combined view and no unread counts view, and
  many views' `refreshDueToExternalTransaction` are stubs (`TopChatMessageView`, `MutablePeerView`). A chat list view
  always sends after such a refresh, so views made again for each of its updates read the other process's writes. A
  view kept subscribed across updates of another view, instead of being made again (which reads the new state), stays
  stale after such a write; one kept inner view also lags its outer view inside a transaction, since `updateViews`
  replays chat list views before unread counts and combined views; and a kept view holds what it rendered (a top chat
  message view keeps a message's old author name until that chat's next history operation, where a view made again
  renders it anew). The first P6 (e9583fade) kept the collapsed communities' summary views and was reverted for all
  three; `.linkedChatsSummary` below is how it was done again.
- **A collapsed community's summary: `PostboxViewKey.linkedChatsSummary(peerIds:)` and
  `Postbox.linkedChatsSummaries(pairedWith:peerIds:value:)`** (2026-12-03). The view reads, per requested peer, its peer
  and cached data (as a peer view, through the identity peer), the chats its cached data names (`CachedPeerData.peerIds`
  less itself), their read states (`peerCombinedReadState(handleThreads: true)`, the unread counts view's) and the
  newest of their top messages: each chat's chat list index names a message, `getIndex` gives its stored index (a
  draft can move the list index's timestamp past it), and only the newest existing one is rendered, where the top chat
  message view rendered every chat's and the summary took the newest. Every value is a whole read of the store; it
  reads again when a transaction touches what the three old views followed (the peer, its cached data, a linked
  chat's history operations, `peerCombinedReadStateMayHaveChanged`), keeping a chat's stored index until that chat's
  next history operation, and after another process's write. The pairing sends a list update's first value from a read
  in a transaction of its own that starts after the update's (`Transaction.linkedChatsSummary`), so it sees the
  update's transaction and another process's writes; the kept view's values only go out while no such read is
  pending and when they differ from the one shown. The pairing marks the read pending before it starts the view and
  the read, disposes what an update replaced and sends its outputs only after releasing its lock (in the order decided,
  one at a time, `LinkedChatsSummaryPairingState.perform`), and drops a replaced read's or view's late value by its
  generation or peers (`LinkedChatsSummaryPairingStateTests`). The key's linked chats are among `openViewReferences`' chats, as
  the top chat message view's were. A change to what one of those three views reads or follows must be made here too
  (`LinkedChatsSummaryViewTests` compares with them; `LinkedChatsSummaryPairingTests` compares the pairing with
  `mapToSignal` to new views on scripted and random sessions, another process included). A test that needs two
  transactions queued with nothing run between them holds the Postbox queue (a `justDispatch` waiting on a semaphore)
  until both are started: `Postbox.transaction` reaches the queue in two hops, so the first can otherwise run, and
  queue what it triggers, before the second is queued (`testTwoUpdatesQueuedBackToBackTheSecondBringingACommunity`).
- **A live chat list view is not always what a view made from scratch shows** (found 2026-12-02, not fixed): entries
  keep `isContact` after a contact list replace; the archive row keeps an archived chat's peer after a rename; a pin
  change and a message to a chat in one transaction trip `insert(entry:)`'s "Inserting an existing index" assertion.
  Fixed since by 13a94b577 (see "Chat list views keep their windows exactly"): a hidden chat no longer comes back into
  an unfiltered list on the next change of its row, and a folder view with a hole in its window is rebuilt on a
  contacts change and adds a chat a rename makes match below the hole.

## What a transaction names in other chats (Nanogram)

`SeedConfiguration.messagesReferencedFromOtherChats` is handed, once per transaction and inside it just before it
commits, the messages that the transaction's stores name in a chat other than their own: every `addMessages` and
`updateMessage` input's `MessageAttribute.associatedMessageIds` (a reply, whichever TelegramCore path stored it) and every
chat or thread interface state's `associatedMessageIds` (a reply draft). Those are the only ways new attributes or drafts
enter the database, so nothing that makes such a reference skips it. TelegramCore keeps the News feed's stored posts that
are named (`FeedStoredPostsCleanup.swift`); a nil hook collects nothing. A new Postbox entry point that stores message
attributes or interface states must call `noteMessagesReferencedFromOtherChats` too (`MessagesReferencedFromOtherChatsTests`).
