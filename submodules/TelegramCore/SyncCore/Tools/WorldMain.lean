import Model.Run
import Model.PriorityWorld
import Model.SyncWorld

/-! The world runs natively on the Mac (`Tools/run-world-native.sh`): `WorldRunTests.testWorldRunsLong`'s loop over
`Model.worldRun` (the function the model bindings export) with its shapes, limits and pass condition, without a
simulator. Usage: world-main FIRST LAST [account|oneChat|channels|priority|one] [small|standard] [STEPS]; `channels` is
`Shape.small` (three private chats, a basic group, a broadcast channel and a megagroup); `one` is the one step's first
world (`Model.syncRun`) over it. -/

open Model

/-- The handle the core's modules default to (`SyncCore.Handle.null`, which the app's C host gives): the one step's
boundary imports history's host types, and the runner has no Swift objects, so any object stands in. -/
@[export lean_sync_core_handle_null]
unsafe def handleNullStub (_ : Unit) : SyncCore.Handle := unsafeCast ()

def accountShape : Shape :=
  { users := #[201, 202], basicGroups := #[801], broadcastChannels := #[], megagroups := #[], groupMembers := #[201, 202] }
def oneChatShape : Shape :=
  { users := #[201], basicGroups := #[], broadcastChannels := #[], megagroups := #[], groupMembers := #[] }
def smallLimits : Limits := { differenceSlice := 2, channelDifferenceTooLong := 5, channelTooLongMessages := 2 }
def standardLimits : Limits := { differenceSlice := 20, channelDifferenceTooLong := 60, channelTooLongMessages := 20 }

def main (args : List String) : IO UInt32 := do
  let first := (args.getD 0 "1").toNat!
  let last := (args.getD 1 "1").toNat!
  let shape := match args.getD 2 "account" with
    | "account" => accountShape
    | "channels" => Shape.small
    | _ => oneChatShape
  let limits := if args.getD 3 "small" == "small" then smallLimits else standardLimits
  let steps := (args.getD 4 "300").toNat!
  if args.getD 2 "account" == "one" then
    -- The one step's first world (phase B, Task 10): `Shape.small`, the first page the server's 3 newest chats' channels.
    let mut okO := 0
    let mut failedO := 0
    let mut totals : List Nat := [0, 0, 0, 0, 0, 0, 0, 0]
    let mut writesO : List Nat := List.replicate 7 0
    let mut keptPostsO := 0
    for seed in [first:last + 1] do
      let s := syncRun seed steps 3 Shape.small limits
      totals := (totals.zip [s.holds, s.keptPicks, s.keptReads, s.handedBack, s.currents, s.observes, s.observesPolled,
        s.capReleases]).map fun x => x.1 + x.2
      writesO := (writesO.zip s.writes).map fun x => x.1 + x.2
      keptPostsO := keptPostsO + s.keptPosts
      if s.agreedEveryStep && s.soundEveryStep && s.keptEveryStep && s.silentEveryStep && s.observedEveryStep &&
          s.inboxEveryStep && s.refinedEveryStep && s.synced then
        okO := okO + 1
      else
        IO.println s!"WORLD one seed={seed} result=fail {repr s}"
        failedO := failedO + 1
    IO.println s!"WORLD one summary seeds: {last + 1 - first}, ok: {okO}, holds: {totals.getD 0 0}, keptPicks: {totals.getD 1 0}, keptReads: {totals.getD 2 0}, handedBack: {totals.getD 3 0}, chatListCurrent: {totals.getD 4 0}, observes: {totals.getD 5 0}, observesPolled: {totals.getD 6 0}, capReleases: {totals.getD 7 0}"
    IO.println s!"WORLD one rstore writes (account, extension, channel, tooLong/reset, accountReset, pastReset, firstLaunch): {writesO}, keptPosts: {keptPostsO}"
    return if failedO == 0 then 0 else 1
  if args.getD 2 "account" == "priority" then
    -- The priority world (M7): `Shape.small`, the first page the server's 3 newest chats' channels.
    let mut okP := 0
    let mut failedP := 0
    let mut holds := 0
    let mut kept := 0
    let mut currents := 0
    for seed in [first:last + 1] do
      let s := priorityRun seed steps 3 Shape.small limits
      holds := holds + s.holds
      kept := kept + s.kept
      currents := currents + s.currents
      if s.agreedEveryStep && s.soundEveryStep && s.timerEveryStep && s.synced then
        okP := okP + 1
      else
        IO.println s!"WORLD priority seed={seed} result=fail {repr s}"
        failedP := failedP + 1
    IO.println s!"WORLD priority summary seeds: {last + 1 - first}, ok: {okP}, holds: {holds}, kept: {kept}, chatListCurrent: {currents}"
    return if failedP == 0 then 0 else 1
  let mut ok := 0
  let mut reset := 0
  let mut rejected := 0
  let mut covered := 0
  let mut failed := 0
  for seed in [first:last + 1] do
    let s := worldRun seed steps shape limits
    let resets := s.kindCounts.getD 13 0
    if resets > 0 then reset := reset + 1
    if s.rejections > 0 then rejected := rejected + 1
    -- a session reset the running poll answers (`deliverCoveredReset`, kind 41)
    if s.kindCounts.getD 41 0 > 0 then covered := covered + 1
    if s.agreedEveryStep && s.ptsNeverDecreased && s.synced && s.quiescentSteps ≤ s.bound then
      IO.println s!"WORLD seed={seed} result=ok quiescentSteps={s.quiescentSteps} bound={s.bound} resets={resets} rejections={s.rejections}"
      ok := ok + 1
    else
      IO.println s!"WORLD seed={seed} result=fail {repr s}"
      failed := failed + 1
  IO.println
    s!"WORLD summary seeds: {last + 1 - first}, ok: {ok}, reset: {reset}, rejected: {rejected}, coveredReset: {covered}"
  return if failed == 0 then 0 else 1
