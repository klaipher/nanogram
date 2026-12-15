import Model.HistoryWorld

/-!
Differential test 5 (phase C1 of the one two-way sync machine; design §7.5, D8): the history store's operations as
data. `holeStoreRun` applies a sequence of `HoleOp`s to `HStore`, each through the functions the history world's moves
use, then the derived anchor (`raised`, as `HistoryWorld.writeStore`), and gives the canonical text after each. The
Swift test (`Tests/SyncCore/HistoryIndexDifferentialTests.swift`) applies the same ops to Postbox's hole index and
anchor, one transaction each, and compares the text. One chat; its messages' spaces fixed by the config.

A space crosses as two numbers: a thread (0 for none) and a tag (0 for none, else one of `hTags`).
-/

namespace Model

open SyncCore SyncCore.History

/-- A message of the run: its id, its thread (0 for none) and whether it carries each of the two tags. -/
structure HoleMsg where
  id : Nat
  thread : Nat
  tag1 : Bool
  tag2 : Bool
  deriving Repr, Inhabited

/-- The run's chat: a channel (fills raise thread marks) or not; the threads it has (each written down from the start,
as the Swift side initializes their indexes); its messages' spaces. -/
structure HoleRunConfig where
  channel : Bool
  threads : Array Nat
  msgs : Array HoleMsg
  deriving Repr, Inhabited

/-- One operation, each one Postbox transaction on the Swift side. -/
inductive HoleOp where
  /-- `addMessages([id], .Random)`: R2 in every space the message lies in. -/
  | random (id : Nat)
  /-- `addMessages(ids, .InOrder)`: R3. -/
  | inOrder (ids : Array Nat)
  /-- `addMessages([top], .UpperHistoryBlock)`: R2, and the holes from the top up cleared when it lies above the anchor
  and nothing is stored above it (the first half of `dialogTopAll`). -/
  | upper (top : Nat)
  /-- `addHoleInEverySpace(lo...hi)`. -/
  | holeEvery (lo hi : Nat)
  /-- `addHole` in the space `(thread, tag)`; on the main history Postbox adds it in every tag too. -/
  | addHole (thread tag lo hi : Nat)
  /-- `removeHole` in the space `(thread, tag)`; on the main history Postbox removes it from every tag too. -/
  | removeHole (thread tag lo hi : Nat)
  /-- `deleteMessages([id])`. -/
  | delete (id : Nat)
  /-- `setMessageHistoryAnchor`: `none` when `set` is false. -/
  | setAnchor (set : Bool) (anchor : Nat)
  /-- `raiseHistoryAnchorOverMainHoles(to: n)`: the main holes passed copied into every space, then raised. -/
  | fillToTop (n : Nat)
  /-- `setHistoryAnchorFromDialogTop(top)`: `[1, top − 1]` holed in every space, the anchor the top; an anchor above the
  top kept, nothing holed (H3, owner 2026-12-02). -/
  | dialogAnchor (top : Nat)
  /-- A history fill's commit in the space `(thread, tag)` (`historyFillStore` for a `.direct` fill): the page stored
  `.Fill` over `[lo, hi]`, the confirmation's `gone` deleted, the range closed but for I-2's window (the space proved
  `sent` when the request went out, 0 for nothing), a channel thread's fill mark raised. The page is the answer. -/
  | fill (thread tag : Nat) (page gone : Array Nat) (lo hi sent : Nat)
  deriving Repr, Inhabited

/-- The space `(thread, tag)`. -/
def holeSpace (thread tag : Nat) : Space := (if thread == 0 then none else some thread, tag)

/-- A message's spaces under the config (the main history alone for an id the config does not name). -/
def HoleRunConfig.spacesOf (cfg : HoleRunConfig) (id : Nat) : List Space :=
  match cfg.msgs.toList.find? (·.id == id) with
  | some m => ({ thread := if m.thread == 0 then none else some m.thread,
                 tags := (if m.tag1 then [1] else []) ++ (if m.tag2 then [2] else []) } : MsgSpaces).spaces
  | none => [Space.main]

/-- The store a run starts from: every hole Postbox seeds (one over every id in every space), the config's threads
written down. -/
def HoleRunConfig.initial (cfg : HoleRunConfig) : HStore :=
  { spaceHoles := cfg.threads.toList.map fun th => (holeSpace th 0, [(1, topId)]) }

/-- `op` applied, then the derived anchor. -/
def HoleRunConfig.apply (cfg : HoleRunConfig) (s : HStore) : HoleOp → HStore
  | .random id => (s.storeOutAll cfg.spacesOf id).raised
  | .inOrder ids => (s.deliverAll cfg.spacesOf ids.toList).raised
  | .upper top =>
    let s1 := if s.stored.contains top then s else s.storeOutAll cfg.spacesOf top
    ((s1.clearAboveIf (s.clearsAbove top) top).clearTagsAboveIf (s.clearsAbove top) top).raised
  | .holeEvery lo hi => ((s.addIn Space.main lo hi).addOthersEvery lo hi).raised
  | .addHole thread tag lo hi =>
    let sp := holeSpace thread tag
    (if sp == Space.main then s.addAllIn (Space.main :: tagSpaces) lo hi else s.addIn sp lo hi).raised
  | .removeHole thread tag lo hi =>
    let sp := holeSpace thread tag
    (if sp == Space.main then (s.removeIn Space.main lo hi).removeTags lo hi else s.removeIn sp lo hi).raised
  | .delete id => ({ s with stored := s.stored.filter (· != id), unverified := s.unverified.filter (· != id) } : HStore).raised
  | .setAnchor set a => ({ s with synced := if set then some a else none } : HStore).raised
  | .fillToTop n => ((s.copyMainHoles (s.anchor + 1) n).raiseTo [n]).raised
  | .dialogAnchor top =>
    if s.synced.any (top < ·) then s.raised
    else ({ ((s.addIn Space.main 1 (top - 1)).addOthersEvery 1 (top - 1)) with synced := some top } : HStore).raised
  | .fill thread tag page gone lo hi sent =>
    (commitStoreIn cfg.spacesOf (holeSpace thread tag) cfg.channel s page.toList gone.toList page.toList (lo, hi)
      sent).raised

/-- `[1,2,3]`. -/
def holeIds (l : List Nat) : String := "[" ++ ",".intercalate (l.map toString) ++ "]"

/-- The canonical text of a store over ids `1…n`: its stored ids, its anchor, the ids each compared space covers by a
hole (the main history, the two tags, each of the config's threads) and each thread's fill mark. Holes as covered ids,
not as lists: the model's lists may overlap, Postbox's are merged. `unverified` and `behind` have no Postbox field. -/
def HoleRunConfig.canonical (cfg : HoleRunConfig) (s : HStore) (n : Nat) : String :=
  let ids := List.range' 1 n
  let covered (sp : Space) := holeIds (ids.filter (s.inHoleIn sp ·))
  let threads := cfg.threads.toList.map fun th =>
    s!" th{th}={covered (holeSpace th 0)} mark{th}={s.markOf th}"
  s!"stored={holeIds (ids.filter s.stored.contains)} anchor={(s.synced.map toString).getD "-"}" ++
    s!" main={covered Space.main} t1={covered (holeSpace 0 1)} t2={covered (holeSpace 0 2)}" ++ String.join threads

/-- The canonical text after each op of `ops`, from the config's initial store, over ids `1…n`. -/
def holeStoreRun (cfg : HoleRunConfig) (ops : Array HoleOp) (n : Nat) : Array String :=
  (ops.foldl (fun (acc : HStore × Array String) op =>
    let s := cfg.apply acc.1 op
    (s, acc.2.push (cfg.canonical s n))) (cfg.initial, #[])).2

end Model
