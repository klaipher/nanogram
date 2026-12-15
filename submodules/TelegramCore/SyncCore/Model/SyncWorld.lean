import Model.PriorityWorld
import Model.ChatListWorld
import Model.TopicListWorld
import Model.RefsWorld
import Model.RefreshWorld
import Model.CounterWorld
import Model.RStore
import SyncCore.One.Step

/-!
The first world of the one step (phase B, Task 10): the M3 world (`main`: the model server, the network, the store, the
account and channel machines, and the model's host performing their effects) with the one step's own glue beside it,
stepped by `One`'s linked functions only.

- A machine's effects are read as the one step reads them, at emission and in order (`One.State.afterMachine`, the part
  of `State.stepNow` after the machine's step): the account's pre-scanned, then each as the step gives it; a channel
  step's each (a reset's read of a channel off the first page kept while held), then the first page's work. One M3 move
  may step the channel machine several times (a reset's fold, a difference commit's asks); its effects are read
  together, after the move, and the first page's work once.
- The first launch's hold and its `chainStarted` are `One`'s (`launchGlue`, as `onHost .launched` and the run of the
  input it posts); the other machines start where the M3 world starts the channel machine (`onStoredStateRead`).
- The host's own inputs and the clocks are `One.State.step` itself: the first page's read (`firstPage`), a chain end's
  read (`chainEnd`, after `Effect.readFirstPage (some g)`), the host's one timer (`tick`), the inbox's head (`run`).
  The host runs the inbox at once; here a run is a move of its own, so other moves may come between (`asRun` reads the
  page as it is when the input runs).
- A channel effect the one step keeps (`Glue.kept`) is not performable until it is handed back (the release, or a
  first page it is on): the M3 world's list keeps it, and its `chPerform` is not taken.
- A page answered (`answerPage`) records the channel's position: the server's pts then, the store's state then (the
  page's write transaction); it is observed later (`observe`, `One.observe`), the store having moved meanwhile or not.

The seven queue domains' worlds sit beside it (phase C3, O2: `cl`, `tl`, `rs`, `ob`, `rf`, `rx`, `ct`), whole and
unheld: each moves by its own world's moves (`SChoice.cl` … `.ct`) and, on every M3 move, as its own world's `.main`
step sets it (`domainsAfterMain`; a page's record and its observation leave them as they are, as each world's `.main`
step does), so each is a projection of this world (`cWorld` … `uWorld`, `Proofs/One/Domains.lean`). History and the
priority world's held domains are not among them. The extension's moves leave the glue alone; a kill takes it with the
app's machines (the host builds a new one step at the next launch), and each domain's machine with it.
-/

namespace SyncCore.One

/-- What `State.stepNow` does after the machine's step (Task 10): the pre-scan of the effects, each effect as the step
gives it, what runs after (`Proofs/One/World.lean`, `stepNow_afterMachine`). -/
def State.afterMachine (s : State H) (x : Sync.Input H) (effects : Array (Sync.Effect H)) : Stepped H :=
  let pre := s.preRun x effects
  let glued := effects.foldl (fun acc e =>
    let n := acc.state.glueOne e
    { state := n.state, effects := acc.effects ++ n.effects }) ({ state := pre.state, effects := #[] } : Stepped H)
  let after := glued.state.afterRun x
  { state := after.state, effects := pre.effects ++ glued.effects ++ after.effects }

/-- After an account step with `effects` (`afterMachine` reads only that the input is the account's). -/
def State.afterAccount (s : State H) (effects : Array (Account.Effect H)) : Stepped H :=
  s.afterMachine (.account .launched) (effects.map .account)

/-- After a channel step with `effects` (`afterMachine` reads only that the input is the channel machine's). -/
def State.afterChannels (s : State H) (effects : Array (Channels.Effect H)) : Stepped H :=
  s.afterMachine (.channels (.sighted ⟨0⟩)) (effects.map .channels)

/-- A first `launched` (main app): the first launch's hold, then the `chainStarted` it posts ahead of the account's
launch, run (`onHost .launched`; the account's launch is the M3 world's). -/
def State.launchGlue (s : State H) : Stepped H :=
  ({ s with glue := { s.glue with launched := true, launchHold := s.isMainApp } } : State H).stepNow (.priority .chainStarted)

/-- The priority machine's effects: the only timers the glue keeps in the world (the M3 world keeps the account's and
the channels'). -/
def Effect.isPriority : Effect H → Bool
  | .machine (.priority _) => true
  | _ => false

end SyncCore.One

namespace Model

open SyncCore

/-- The one step's configuration in the world: the main app's, its policies the M3 world's. -/
def oneConfig (w : World) : One.Config :=
  { kind := .mainApp, gapWaitMillis := w.policy.gapWaitMillis, channelLimit := w.limits.differenceSlice }

structure SyncWorld where
  /-- Today's M3 world: the server, the network, the store, the account and channel machines. -/
  main : World
  /-- One's glue, stepped only by One's linked functions. -/
  glue : One.Glue Unit := {}
  prio : Priority.State := Priority.initial { kind := .mainApp, capMillis := 10000 }
  clock : One.Clock := { wall := 0, up := 0, connected := 0 }
  /-- The chains whose end asked the host for the first page (`Effect.readFirstPage (some g)`), oldest first. -/
  chainEnds : List Nat := []
  /-- The queue domains' worlds (phase C3, O2), each stepped by its own moves and set by its own world's `.main` step on
  every M3 move (`domainsAfterMain`). -/
  cl : ChatListWorld := { dialogs := [], nextDate := 0 }
  tl : TopicListWorld := { topics := [], nextDate := 0 }
  rs : ReadStateWorld := { chats := [] }
  ob : OutboxWorld := {}
  rf : RefsWorld := { chats := [] }
  rx : RefreshWorld := RefreshWorld.start
  ct : CounterWorld := { chats := [] }
  /-- The finer store (phase C3, O3): the host's message store, written as each M3 move wrote `main`'s
  (`RStore.afterMain`). Its default stands for no store: the reachable worlds start it at `RStore.ofStore` of theirs. -/
  rstore : RStore := { state := none }
  deriving Repr, Inhabited

/-! The queue domains' worlds as projections of the one world. -/

def SyncWorld.cWorld (w : SyncWorld) : CWorld := { main := w.main, cl := w.cl }
def SyncWorld.tWorld (w : SyncWorld) : TWorld := { main := w.main, tl := w.tl }
def SyncWorld.rWorld (w : SyncWorld) : RWorld := { main := w.main, rs := w.rs }
def SyncWorld.oWorld (w : SyncWorld) : OWorld := { main := w.main, ob := w.ob }
def SyncWorld.fWorld (w : SyncWorld) : FWorld := { main := w.main, rf := w.rf }
def SyncWorld.rxWorld (w : SyncWorld) : RXWorld := { main := w.main, rx := w.rx }
def SyncWorld.uWorld (w : SyncWorld) : UWorld := { main := w.main, ct := w.ct }

/-- `v` with each queue domain as its own world's `.main c` step sets it from `w`, `c` an M3 move from `w.main` to
`v.main` (the counters' with the host's stats view, as `UWorld.next`), and the finer store written as the move wrote
M3's (`RStore.afterMain`). -/
def SyncWorld.domainsAfterMain (w : SyncWorld) (c : Choice) (v : SyncWorld) : SyncWorld :=
  { v with cl := w.cl.afterMain w.main c, tl := w.tl.afterMain w.main c, rs := w.rs.afterMain w.main c,
           ob := w.ob.afterMain w.main c, rf := w.rf.afterMain w.main c, rx := w.rx.afterMain w.main c,
           ct := w.ct.noteStats (w.ct.afterMain w.main c), rstore := w.rstore.afterMain w.main c v.main }

/-- The one step's state as the glue reads it: the M3 world's channel machine, the priority machine, the glue and the
clocks; the other machines as `One.initial` has them (the glue reads none of them). -/
def SyncWorld.view (w : SyncWorld) : One.State Unit :=
  let base : One.State Unit := One.initial (oneConfig w.main)
  { base with clock := w.clock, glue := w.glue,
              sync := { base.sync with channels := w.main.chan.core.getD base.sync.channels, priority := w.prio } }

/-- The chains a step's effects asked the first page for. -/
def chainEndsOf (effects : Array (One.Effect Unit)) : List Nat :=
  effects.toList.filterMap fun
    | .readFirstPage (some g) => some g
    | _ => none

/-- The glue, the priority machine and the clocks as `st` left them. -/
def SyncWorld.adopt (w : SyncWorld) (st : One.Stepped Unit) : SyncWorld :=
  { w with glue := st.state.glue, prio := st.state.sync.priority, clock := st.state.clock,
           chainEnds := w.chainEnds ++ chainEndsOf st.effects }

/-- A glue step's end, as `One.State.step` ends one: the priority machine's timers kept, the wake. -/
def SyncWorld.settle (w : SyncWorld) (st : One.Stepped Unit) : SyncWorld :=
  let kept := (st.state.absorb none (st.effects.filter One.Effect.isPriority)).state
  w.adopt { state := (({ state := kept, effects := #[] } : One.Stepped Unit).withWake).state, effects := st.effects }

/-- The account effects the M3 move `c` emitted: what joined the list (a perform takes one out and emits none). -/
def newAccountEffects (c : Choice) (before after : World) : Array (Account.Effect Unit) :=
  match c with
  | .perform _ | .kill => #[]
  | _ => (after.effects.drop before.effects.length).toArray

/-- The channel effects the M3 move `c` emitted (a channel perform takes one out and emits none). -/
def newChannelEffects (c : Choice) (before after : World) : Array (Channels.Effect Unit) :=
  match c with
  | .chPerform _ | .kill => #[]
  | _ => (after.chan.effects.drop before.chan.effects.length).toArray

/-- The move stepped the channel machine: it moved, or emitted. -/
def channelStepped (c : Choice) (before after : World) : Bool :=
  after.chan.core != before.chan.core || !(newChannelEffects c before after).isEmpty

/-- A non-kill, non-extension M3 move's glue, as the one step reads what the move's machines emitted: a launch's hold,
the account's effects (`One.State.afterAccount`), then the channels' if the channel machine stepped
(`afterChannels`). -/
def SyncWorld.mainGlue (w : SyncWorld) (c : Choice) (main : World) : One.Stepped Unit :=
  let s := ({ w with main } : SyncWorld).view
  let launch := if c == .launch then s.launchGlue else s.unchanged
  let acct := launch.then (·.afterAccount (newAccountEffects c w.main main))
  if channelStepped c w.main main then acct.then (·.afterChannels (newChannelEffects c w.main main)) else acct

/-- The other machines start where the M3 world starts the channel machine (the host's `startOthers`). -/
def startOthers (main : World) (st : One.Stepped Unit) : One.Stepped Unit :=
  if main.chan.core.isSome && !st.state.glue.started then st.then (·.onStoredStateRead true none) else st

/-- After the M3 move `c` to `main`: a kill takes the glue with the app's machines; the extension's moves leave it
alone; any other move's effects are read as the one step reads them (`mainGlue`), and the other machines start where
the M3 world starts the channel machine. Each queue domain moves as its own world's `.main c` step moves it
(`domainsAfterMain`). -/
def SyncWorld.afterMain (w : SyncWorld) (c : Choice) (main : World) : SyncWorld :=
  match c with
  | .kill => w.domainsAfterMain .kill { main }
  | _ =>
    if c.isExt then w.domainsAfterMain c { w with main }
    else (w.domainsAfterMain c { w with main }).settle (startOthers main (w.mainGlue c main))

/-- The one step keeps this move from happening: the perform of a channel effect it keeps. A page's moves are the one
world's own choices (`answerPage`, `observe`), never taken as plain M3 moves (phase C3, O1). -/
def SyncWorld.holds (w : SyncWorld) : Choice → Bool
  | .chPerform i =>
    match w.main.chan.effects[i]? with
    | some e => w.glue.kept.channelEffects.contains e
    | none => false
  | .recordPage _ | .observe _ => true
  | _ => false

/-- The first page's entries as the host builds them from the store: the channels in page order, ranked so. -/
def pageEntries (channels : List Nat) : List One.PageEntry :=
  ((List.range channels.length).zip channels).map fun x => { channel := some ⟨x.2⟩, rank := [channels.length - x.1] }

/-- The inbox's head, if any, is the priority machine's (the only inputs the glue posts in this world). -/
def SyncWorld.runsPriority (w : SyncWorld) : Bool :=
  match w.view.next with
  | some p => match p.input with
    | .priority _ => true
    | _ => false
  | none => false

inductive SChoice where
  /-- An M3 move, unless the one step keeps it. -/
  | main (c : Choice)
  /-- The host reads the first page from the store: its channels in order, and whether a chat-list hole lies above
  it. -/
  | firstPage (channels : List Nat) (holeAbove : Bool)
  /-- The host's read of the first page for the `i`-th chain end is done (`firstPageChainEnd`). -/
  | chainEnd (i : Nat)
  /-- The host's one timer fires at `c`. -/
  | tick (c : One.Clock)
  /-- The inbox's head runs. -/
  | run
  /-- A chat-list page answers a channel: its position is recorded. -/
  | answerPage (channel : Nat)
  /-- The `i`-th recorded position is observed, as a page's commit observes it. -/
  | observe (i : Nat)
  /-- A queue domain's own move (phase C3, O2): its world's move, nothing else changed. -/
  | cl (c : ClChoice)
  | tl (c : TlChoice)
  | rs (c : RsChoice)
  | ob (c : ObChoice)
  | rf (c : RfChoice)
  | rx (c : RxChoice)
  | ct (c : CtChoice)
  deriving DecidableEq, Repr, Inhabited

/-- The domains' moves are not quiescent here: the one world states no liveness yet (phase C3, O5). -/
def SChoice.quiescent : SChoice → Bool
  | .main c => c.quiescent
  | .firstPage .. | .answerPage _ => false
  | .chainEnd _ | .tick _ | .run | .observe _ => true
  | .cl _ | .tl _ | .rs _ | .ob _ | .rf _ | .rx _ | .ct _ => false

/-- A queue domain's own move. -/
def SChoice.domain : SChoice → Bool
  | .cl _ | .tl _ | .rs _ | .ob _ | .rf _ | .rx _ | .ct _ => true
  | _ => false

/-- The recorded position observed: the M3 move `observe` (to `main`), its channel effects read as a channel step's. -/
def SyncWorld.observed (w : SyncWorld) (main : World) : SyncWorld :=
  let moved : SyncWorld := { w with main }
  moved.settle (moved.view.afterChannels (main.chan.effects.drop w.main.chan.effects.length).toArray)

def SyncWorld.next (w : SyncWorld) : SChoice → Option SyncWorld
  | .main c => if w.holds c then none else (w.main.next c).map (w.afterMain c)
  | .firstPage channels holeAbove =>
    if w.main.core.isSome then some (w.adopt (w.view.step w.clock (.host (.firstPage (pageEntries channels) holeAbove))))
    else none
  | .chainEnd i =>
    if w.main.core.isSome then
      w.chainEnds[i]?.map fun g =>
        ({ w with chainEnds := w.chainEnds.eraseIdx i } : SyncWorld).adopt (w.view.step w.clock (.host (.firstPageChainEnd g)))
    else none
  | .tick c => if w.main.core.isSome then some (w.adopt (w.view.step c (.host .wake))) else none
  | .run => if w.main.core.isSome && w.runsPriority then some (w.adopt (w.view.step w.clock .run)) else none
  | .answerPage ch => (w.main.next (.recordPage ch)).map fun main => { w with main }
  | .observe i => (w.main.next (.observe i)).map w.observed
  | .cl d => (w.cl.next d).map fun cl => { w with cl }
  | .tl d => (w.tl.next d).map fun tl => { w with tl }
  | .rs d => (w.rs.next d).map fun rs => { w with rs }
  | .ob d => (w.ob.next d).map fun ob => { w with ob }
  | .rf d => (w.rf.next d).map fun rf => { w with rf }
  | .rx d => (w.rx.next d).map fun rx => { w with rx }
  | .ct d => (w.ct.move d).map fun ct => { w with ct }

inductive SStep : SyncWorld → SyncWorld → Prop
  | next (c : SChoice) : w.next c = some w' → SStep w w'

/-- The queue domains' data a world starts with: each domain world's `initial` data (phase C3, O2). -/
structure SDomains where
  dialogs : List ClDialog
  nextDate : Nat
  pinned : List Nat
  topics : List TlTopic
  topicsNextDate : Nat
  rsChats : List RsChat
  refKeys : List Refs.Key
  ctChats : List CtChat

/-- Its hypotheses, as each domain's `initial` states them. -/
structure SDomains.Ok (d : SDomains) : Prop where
  dialogs : ClDialog.wellFormed d.dialogs
  dates : ∀ x ∈ d.dialogs, 0 < x.key.timestamp ∧ x.key.timestamp < d.nextDate
  pinnedNodup : d.pinned.Nodup
  pinnedListed : ∀ p ∈ d.pinned, p ∈ d.dialogs.map (·.peer)
  topics : TlTopic.wellFormed d.topics
  topicDates : ∀ t ∈ d.topics, t.key.timestamp < d.topicsNextDate
  rsKeys : (d.rsChats.map (·.key)).Nodup
  rsOwed : ∀ c ∈ d.rsChats, c.owed
  refKeys : d.refKeys.Nodup
  ctKeys : (d.ctChats.map (·.key)).Nodup
  ctInitial : ∀ c ∈ d.ctChats, c.Initial

inductive SReachable : SyncWorld → Prop
  | initial (shape : Shape) (baseDate : Nat) (limits : Limits) (policy : Account.Policy) (ptsTotalLimit : Option Nat)
      (d : SDomains) :
    shape.chats.Nodup → 0 < limits.differenceSlice → 0 < limits.channelTooLongMessages → d.Ok →
      SReachable { main := World.initial shape baseDate limits policy ptsTotalLimit,
                   cl := { dialogs := d.dialogs, nextDate := d.nextDate, pinned := d.pinned },
                   tl := { topics := d.topics, nextDate := d.topicsNextDate }, rs := { chats := d.rsChats }, ob := {},
                   rf := { chats := d.refKeys.map fun k => { key := k, settled := 0, gen := 0 } },
                   rx := RefreshWorld.start, ct := { chats := d.ctChats },
                   rstore := RStore.ofStore (World.initial shape baseDate limits policy ptsTotalLimit).store }
  /-- A fresh login (M8a): the M3 world's fresh base. -/
  | fresh (shape : Shape) (baseDate : Nat) (limits : Limits) (policy : Account.Policy) (ptsTotalLimit : Option Nat)
      (resetPage : Nat) (d : SDomains) :
    shape.chats.Nodup → 0 < limits.differenceSlice → 0 < limits.channelTooLongMessages → d.Ok →
      SReachable { main := World.fresh shape baseDate limits policy ptsTotalLimit resetPage,
                   cl := { dialogs := d.dialogs, nextDate := d.nextDate, pinned := d.pinned },
                   tl := { topics := d.topics, nextDate := d.topicsNextDate }, rs := { chats := d.rsChats }, ob := {},
                   rf := { chats := d.refKeys.map fun k => { key := k, settled := 0, gen := 0 } },
                   rx := RefreshWorld.start, ct := { chats := d.ctChats },
                   rstore := RStore.ofStore (World.fresh shape baseDate limits policy ptsTotalLimit resetPage).store }
  | step : SReachable w → SStep w w' → SReachable w'

/-! ### What the theorems say, checked -/

/-- A channel has work in the app's channel machine (`Priority.channelHasWork`; none without a machine). -/
def SyncWorld.work (w : SyncWorld) (c : ChannelId) : Bool :=
  match w.main.chan.core with
  | some core => Priority.channelHasWork (core.get c)
  | none => false

/-- `chatListCurrent`'s definition with the real channels: the chain committed, the first page read with no hole above
it, none of its channels with work in the app's channel machine. -/
def SyncWorld.pageCurrentReal (w : SyncWorld) : Prop :=
  w.prio.committed = true ∧ w.glue.page.known = true ∧ w.glue.page.holeAbove = false ∧
    ∀ c ∈ w.glue.page.channels, w.work c = false

def SyncWorld.pageCurrentRealB (w : SyncWorld) : Bool :=
  w.prio.committed && w.glue.page.known && !w.glue.page.holeAbove && w.glue.page.channels.all (!w.work ·)

/-- Every kept channel effect is a reset's read its channel still runs, on the M3 world's list. -/
def SyncWorld.keptOkB (w : SyncWorld) : Bool :=
  w.glue.kept.channelEffects.all fun e =>
    w.main.chan.effects.contains e && match e, w.main.chan.core with
      | .readState t c, some core => (core.get c).running == some (.read t true)
      | _, _ => false

/-- Something is kept only while held. -/
def SyncWorld.keptHeldB (w : SyncWorld) : Bool := w.glue.kept.channelEffects.isEmpty || w.view.held

/-- The other machines have not started while the store has no state. -/
def SyncWorld.silentB (w : SyncWorld) : Bool := w.main.store.state.isSome || !w.glue.started

/-! ### Runs -/

/-- The quiescent M3 moves, every channel effect's perform among them (one the one step keeps is not taken). -/
def World.quiescentMains (w : World) : List Choice :=
  [Choice.unwatch 0, .perform 0, .deliver 0, .answer 0, .fire 0, .answerAccountReset 0, .commitAccountReset 0,
    .answerFirstPages 0, .commitFirstLaunch 0, .extPerform 0, .extDeliver 0, .extAnswer 0, .extFire 0] ++
  (List.range w.chan.effects.length).map Choice.chPerform ++
  [.chDeliver 0, .chAnswer 0, .chFire 0, .deliverPush 0, .chDeliverPush 0, .deliverReset, .deliverCoveredReset,
    .launch] ++ w.server.shape.channels.map Choice.openChannel

/-- The host's timer at the earliest deadline: every clock moved by as much (connected the whole time). -/
def SyncWorld.tickChoice? (w : SyncWorld) : Option SChoice :=
  let s := w.view
  let waits := w.glue.timers.map fun t => t.due - s.now t.kind
  match waits.min? with
  | some d => some (.tick { wall := w.clock.wall + d, up := w.clock.up + d, connected := w.clock.connected + d })
  | none => none

/-- The first quiescent move: the inbox's head, a chain end's read, a page's observation, an M3 quiescent move the one
step does not keep, else the host's timer. -/
def SyncWorld.quiescentChoice? (w : SyncWorld) : Option SChoice :=
  (([SChoice.run, .chainEnd 0, .observe 0] ++ w.main.quiescentMains.map SChoice.main).find? fun c => (w.next c).isSome)
    |>.orElse fun _ => w.tickChoice?

def SyncWorld.quiesce (w : SyncWorld) : Nat → SyncWorld
  | 0 => w
  | fuel + 1 =>
    match w.quiescentChoice? with
    | some c => match w.next c with
      | some next => next.quiesce fuel
      | none => w
    | none => w

/-- The first page the runs read: the server's ranking's first `size` chats' channels (`PWorld.drawnPage`'s). -/
def SyncWorld.drawnPage (w : SyncWorld) (size : Nat) : List Nat :=
  (w.main.server.ranked.take size).filterMap fun r => match r.chat with
    | .channel id => some id
    | _ => none

/-- A seeded random step: one in twenty each the host's read of the first page, a chain end's read, a second passing
(the host's timer fires what is due), a page answering one of the shape's channels, the oldest position observed, two
in twenty the inbox's head; the rest the M3 world's random pick (skipped while the one step keeps it). -/
def SyncWorld.randomStep (w : SyncWorld) (rng : Rng) (size : Nat) : SyncWorld × Rng × Bool :=
  let drawn := rng.below 20
  let channels := w.main.server.shape.channels
  match drawn.value with
  | 0 => ((w.next (.firstPage (w.drawnPage size) false)).getD w, drawn.rng, false)
  | 1 => ((w.next (.chainEnd 0)).getD w, drawn.rng, false)
  | 2 => ((w.next (.tick { wall := w.clock.wall + 1000, up := w.clock.up + 1000, connected := w.clock.connected + 1000 })).getD w,
      drawn.rng, false)
  | 3 | 4 => ((w.next .run).getD w, drawn.rng, false)
  | 5 =>
    let pick := drawn.rng.below channels.length
    ((channels[pick.value]?.bind fun c => w.next (.answerPage c)).getD w, pick.rng, false)
  | 6 => ((w.next (.observe 0)).getD w, drawn.rng, false)
  | _ =>
    let picked := w.main.randomChoice drawn.rng
    ((w.next (.main picked.1)).getD w, picked.2, w.holds picked.1)

structure SyncRunSummary where
  seed : Nat
  agreedEveryStep : Bool
  /-- Every step that reported `chatListCurrent` left a world where its definition holds of the real channels. -/
  soundEveryStep : Bool
  /-- Every kept channel effect was a reset's read its channel still ran, and was kept only while held. -/
  keptEveryStep : Bool
  /-- The other machines never ran before the store had a state. -/
  silentEveryStep : Bool
  /-- Every observation left the store as it was, and gave its channel work exactly when its position was above the
  state the channel compared it with, or the channel had work, was excluded, or an idle one's view asked for a poll. -/
  observedEveryStep : Bool
  /-- The inbox's head was always the priority machine's. -/
  inboxEveryStep : Bool
  /-- The finer store refined M3's after every step, every dated id in its chat's history (`RStore.refinesB`,
  `RStore.storedB`, phase C3). -/
  refinedEveryStep : Bool
  /-- The quiesced world is synced (the account and every channel), released, with nothing kept, on its way or
  queued, and terminal, its finer store refining M3's. -/
  synced : Bool
  holds : Nat
  /-- M3 picks the one step kept from happening. -/
  keptPicks : Nat
  /-- Reset reads the one step kept, and gave back. -/
  keptReads : Nat
  handedBack : Nat
  currents : Nat
  observes : Nat
  /-- Observations that gave an idle channel without work a poll. -/
  observesPolled : Nat
  capReleases : Nat
  /-- The writes of each of `RStore.afterMain`'s rows (`writeRow`) that changed the store. -/
  writes : List Nat
  /-- Posts M3 deleted and the host kept (`RStore.kept` grew). -/
  keptPosts : Nat
  deriving DecidableEq, Repr, Inhabited

/-- Which row of `RStore.afterMain` the M3 move `c` from `before` writes: an account plan's commit (0), the
extension's (1), a channel's push or difference (2), its too-long answer or reset plan (3), the account reset (4), past
its answer (5), a first launch (6). -/
def writeRow (before : World) (c : Choice) : Option Nat :=
  match c with
  | .perform i => match before.effects[i]? with
    | some (.commit ..) => some 0
    | _ => none
  | .extPerform i => match before.extEffects[i]? with
    | some (.commit ..) => some 1
    | _ => none
  | .chPerform i => match before.chan.effects[i]? with
    | some (.commit _ plan) => some (if plan.hole.isSome then 3 else 2)
    | _ => none
  | .commitAccountReset i => match before.accountResetAnswers[i]? with
    | some a => some (if a.2.1 < before.store.pts then 5 else 4)
    | none => none
  | .commitFirstLaunch _ => some 6
  | _ => none

structure SyncRunState where
  world : SyncWorld
  rng : Rng
  agreed : Bool := true
  sound : Bool := true
  kept : Bool := true
  silent : Bool := true
  observed : Bool := true
  inbox : Bool := true
  holds : Nat := 0
  keptPicks : Nat := 0
  keptReads : Nat := 0
  handedBack : Nat := 0
  currents : Nat := 0
  observes : Nat := 0
  observesPolled : Nat := 0
  capReleases : Nat := 0
  refined : Bool := true
  writes : List Nat := List.replicate 7 0
  keptPosts : Nat := 0

/-- The basis the channel machine compares a position with: the position's own state when the channel is idle (it
takes it), else the state it runs with. -/
def SyncWorld.observedBasis (w : SyncWorld) (p : One.Position Unit) : Option Channels.ChannelState :=
  match w.main.chan.core with
  | some core => if (core.get p.channel).idle then p.stored else (core.get p.channel).stored
  | none => p.stored

/-- The channel was excluded (an excluded channel has no work, and a position includes it again). -/
def SyncWorld.excluded (w : SyncWorld) (c : ChannelId) : Bool :=
  match w.main.chan.core with
  | some core => (core.get c).excluded
  | none => false

/-- An idle channel's view asked for a poll (the position's push lets it run, as any push does). -/
def SyncWorld.viewAsks (w : SyncWorld) (c : ChannelId) : Bool :=
  match w.main.chan.core with
  | some core => (core.get c).idle && (core.get c).viewWant && decide (0 < (core.get c).watchers)
  | none => false

/-- The observation of `before`'s oldest position, as `sw_observe_behind` states it. -/
def observedOkB (before after : SyncWorld) : Bool :=
  match before.main.pages[0]? with
  | some p =>
    after.main.store == before.main.store &&
      (after.work p.channel == (before.work p.channel || before.excluded p.channel ||
        (p.reachable && !Channels.pastHint (before.observedBasis p) p.pts) || before.viewAsks p.channel))
  | none => true

def SyncRunState.advance (r : SyncRunState) (size : Nat) : SyncRunState :=
  let before := r.world
  let stepped := before.randomStep r.rng size
  let w := stepped.1
  let reported := w.prio.phase == .chatListCurrent && before.prio.phase != .chatListCurrent
  let observing := (r.rng.below 20).value == 6 && before.main.chan.core.isSome && !before.main.pages.isEmpty
  let polled := observing && match before.main.pages[0]? with
    | some p => !before.work p.channel && w.work p.channel
    | none => false
  let keptNow := w.glue.kept.channelEffects.length
  let keptBefore := before.glue.kept.channelEffects.length
  let drawnMain := r.rng.below 20
  let row := if drawnMain.value < 7 || w.main.store == before.main.store then none
    else writeRow before.main (before.main.randomChoice drawnMain.rng).1
  { world := w, rng := stepped.2.1,
    agreed := r.agreed && agreesB w.main.store w.main.server && channelsAgreeB w.main.store w.main.server w.main.chan.left,
    sound := r.sound && (!reported || w.pageCurrentRealB),
    kept := r.kept && w.keptOkB && w.keptHeldB,
    silent := r.silent && w.silentB,
    observed := r.observed && (!observing || observedOkB before w),
    inbox := r.inbox && (w.view.next.isNone || w.runsPriority),
    holds := r.holds + (if w.prio.held && !before.prio.held then 1 else 0),
    keptPicks := r.keptPicks + (if stepped.2.2 then 1 else 0),
    keptReads := r.keptReads + (if keptNow > keptBefore then keptNow - keptBefore else 0),
    handedBack := r.handedBack + (if keptBefore > keptNow then keptBefore - keptNow else 0),
    currents := r.currents + (if reported then 1 else 0),
    observes := r.observes + (if observing then 1 else 0),
    observesPolled := r.observesPolled + (if polled then 1 else 0),
    capReleases := r.capReleases +
      (if before.prio.held && !w.prio.held && w.prio.phase == before.prio.phase && w.prio.phase == .catchingUp then 1
       else 0),
    refined := r.refined && w.rstore.refinesB w.main.store && w.rstore.storedB,
    writes := match row with
      | some k => r.writes.modify k (· + 1)
      | none => r.writes,
    keptPosts := r.keptPosts + (w.rstore.kept.length - before.rstore.kept.length) }

def SyncRunState.run (size : Nat) : Nat → SyncRunState → SyncRunState
  | 0, r => r
  | n + 1, r => SyncRunState.run size n (r.advance size)

/-- A seeded random session of the world (first page: the server's `size` newest chats' channels), then quiescence. -/
def syncRun (seed steps size : Nat) (shape : Shape) (limits : Limits) : SyncRunSummary :=
  let main := World.initial shape 1700000000 limits {} (drawnPtsTotalLimit seed)
  let start : SyncRunState := { world := { main, rstore := RStore.ofStore main.store }, rng := { state := seed.toUInt64 } }
  let ran := SyncRunState.run size steps start
  let q := ran.world
  let quiesced := q.quiesce (4 * q.main.bound + 4 * q.glue.timers.length + 2 * q.main.pages.length + 2 * q.chainEnds.length + 16)
  { seed, agreedEveryStep := ran.agreed, soundEveryStep := ran.sound, keptEveryStep := ran.kept,
    silentEveryStep := ran.silent, observedEveryStep := ran.observed, inboxEveryStep := ran.inbox,
    refinedEveryStep := ran.refined,
    synced := quiesced.main.syncedB && quiesced.main.channelsSyncedB && quiesced.main.terminalB &&
      !quiesced.view.held && quiesced.glue.kept.channelEffects.isEmpty && quiesced.view.next.isNone &&
      quiesced.main.pages.isEmpty && quiesced.chainEnds.isEmpty && quiesced.rstore.refinesB quiesced.main.store &&
      quiesced.rstore.storedB,
    holds := ran.holds, keptPicks := ran.keptPicks, keptReads := ran.keptReads, handedBack := ran.handedBack,
    currents := ran.currents, observes := ran.observes, observesPolled := ran.observesPolled,
    capReleases := ran.capReleases, writes := ran.writes, keptPosts := ran.keptPosts }

end Model
