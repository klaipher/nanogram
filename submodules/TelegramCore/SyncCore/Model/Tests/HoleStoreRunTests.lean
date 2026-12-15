import Model.HoleStoreRun

/-! Differential test 5's Lean side: hand-checked runs of `holeStoreRun` over ids 1…10. -/

namespace Model.Tests.HoleStoreRunTests

open Model

/-- A chat without threads whose messages carry no tag. -/
def plain : HoleRunConfig := { channel := true, threads := #[], msgs := #[] }

def last (cfg : HoleRunConfig) (ops : Array HoleOp) : String := (holeStoreRun cfg ops 10).back!

-- A message stored out of order on a fresh chat lies under the seed's hole, which stays.
#guard last plain #[.random 5] ==
  "stored=[5] anchor=- main=[1,2,3,4,5,6,7,8,9,10] t1=[1,2,3,4,5,6,7,8,9,10] t2=[1,2,3,4,5,6,7,8,9,10]"

-- In-order delivery without an anchor clears the holes from its newest up (nothing stored above it) in the main
-- history and the tags, and sets the anchor; a later out-of-order store holes from just above the anchor.
#guard last plain #[.inOrder #[1, 2, 3]] ==
  "stored=[1,2,3] anchor=3 main=[1,2] t1=[1,2] t2=[1,2]"
#guard last plain #[.inOrder #[1, 2, 3], .random 7] ==
  "stored=[1,2,3,7] anchor=3 main=[1,2,4,5,6] t1=[1,2] t2=[1,2]"

-- A hole in every space, then one id of it removed from the main history: gone from the tags too.
#guard last plain #[.inOrder #[1, 2, 3], .holeEvery 5 6, .removeHole 0 0 5 5] ==
  "stored=[1,2,3] anchor=3 main=[1,2,6] t1=[1,2,6] t2=[1,2,6]"

-- An anchor set on an empty chat reads back; nothing stored, so nothing raises it.
#guard last plain #[.setAnchor true 4] ==
  "stored=[] anchor=4 main=[1,2,3,4,5,6,7,8,9,10] t1=[1,2,3,4,5,6,7,8,9,10] t2=[1,2,3,4,5,6,7,8,9,10]"

-- A message of tag 1 stored out of order holes below itself in tag 1 too, from just above the anchor.
def tagged : HoleRunConfig := { channel := true, threads := #[], msgs := #[{ id := 8, thread := 0, tag1 := true, tag2 := false }] }
#guard last tagged #[.inOrder #[1, 2, 3], .random 8] ==
  "stored=[1,2,3,8] anchor=3 main=[1,2,4,5,6,7] t1=[1,2,4,5,6,7] t2=[1,2]"

-- The fill-to-top raise copies the main holes it passes into every space, then raises the anchor.
#guard last plain #[.inOrder #[1, 2, 3], .removeHole 0 1 1 2, .random 6, .fillToTop 6] ==
  "stored=[1,2,3,6] anchor=6 main=[1,2,4,5] t1=[4,5] t2=[1,2,4,5]"

-- A thread written down from the start is holed by a hole in every space.
def threaded : HoleRunConfig := { channel := true, threads := #[11], msgs := #[] }
#guard last threaded #[.inOrder #[1, 2, 3], .removeHole 11 0 1 10, .holeEvery 4 5] ==
  "stored=[1,2,3] anchor=3 main=[1,2,4,5] t1=[1,2,4,5] t2=[1,2,4,5] th11=[4,5] mark11=0"

-- A channel thread's fill of its own space: its new id above the anchor holes the main history below it (not the
-- thread, whose hole the fill closes), and the thread's fill mark rises to the page's newest.
def inThread11 (id : Nat) : HoleMsg := { id, thread := 11, tag1 := false, tag2 := false }
def threadMsgs : HoleRunConfig := { channel := true, threads := #[11], msgs := #[inThread11 4, inThread11 5] }
#guard last threadMsgs #[.inOrder #[1, 2, 3], .fill 11 0 #[4, 5] #[] 1 10 0] ==
  "stored=[1,2,3,4,5] anchor=3 main=[1,2,4] t1=[1,2] t2=[1,2] th11=[] mark11=5"

-- A main fill above the anchor: its own space holed between the store's newest and the closed range, a tag of a new id
-- holed below the closed range too, the range closed everywhere.
def tag8 : HoleRunConfig := { channel := true, threads := #[], msgs := #[{ id := 8, thread := 0, tag1 := true, tag2 := false }] }
#guard last tag8 #[.inOrder #[1, 2, 3], .fill 0 0 #[7, 8] #[] 6 9 0] ==
  "stored=[1,2,3,7,8] anchor=3 main=[1,2,4,5] t1=[1,2,4,5] t2=[1,2]"

-- I-2: a newer message stored while the fill was in flight (sent when the store proved 3) keeps the closed range's holes
-- between the page's newest and it; the rest closes and the anchor rises to just below them.
#guard last plain #[.inOrder #[1, 2, 3], .random 9, .fill 0 0 #[5] #[] 4 8 3] ==
  "stored=[1,2,3,5,9] anchor=5 main=[1,2,6,7,8] t1=[1,2] t2=[1,2]"

-- A dialog's anchor below the chat's own (H3, owner 2026-12-02: `setHistoryAnchorFromDialogTop` keeps an anchor above
-- the top): no hole added, the anchor kept.
#guard (holeStoreRun plain #[.inOrder #[1, 2, 3, 4, 5, 6], .dialogAnchor 3] 10).toList ==
  ["stored=[1,2,3,4,5,6] anchor=6 main=[1,2,3,4,5] t1=[1,2,3,4,5] t2=[1,2,3,4,5]",
   "stored=[1,2,3,4,5,6] anchor=6 main=[1,2,3,4,5] t1=[1,2,3,4,5] t2=[1,2,3,4,5]"]

end Model.Tests.HoleStoreRunTests
