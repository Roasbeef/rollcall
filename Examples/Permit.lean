import RollCall

/-!
# Prevent a delayed unlock

Run `lake exe demo permit`. Alice releases a permit and acquires it again.
A delayed copy of her first release now arrives. Matching the client name
alone would unlock her new grant. Give each grant a number and require that
number back when releasing it.
-/

namespace Examples.Permit
open RollCall

inductive State where
  | free (next : Nat)  -- Reserve this grant number for the next successful acquire.
  | held (client grant : Nat)
  deriving Repr, DecidableEq

inductive Event where
  | acquire (client : Nat)
  | release (client grant : Nat)

/-!
## Put ownership in one place

A `State` can represent one current holder. A contender leaves an occupied
permit alone. Releasing requires both the current client and the current grant,
then increments the number for the next grant. The final pattern `s, _`
preserves the state for all other combinations.
-/

def next : State → Event → State
  | .free n, .acquire client => .held client n
  | .held owner n, .release client grant =>
    -- A repeated release from the same client can carry an earlier grant number.
    if client = owner ∧ grant = n then .free (n + 1) else .held owner n
  | s, _ => s  -- For example, a contender leaves an occupied permit alone.

abbrev protocol : Protocol Unit := ⟨fun _ => State, fun _ => Event, fun _ => Empty⟩
def permit : Program protocol := fun role => Behavior.on (r := role) (.free 0) fun e =>
  modify fun s => next s e

/-!
## Check refusal and progress on the handler

`rfl` closes the first theorem because evaluating an acquire on an occupied
permit already gives the stated result. Check each field of a release independently.
A different client cannot release the permit with the right grant number.
Even the same client cannot release the new grant with
the old number. The last theorem checks the matching release, so an
implementation that refuses every release would fail to compile.
-/

theorem busy (owner grant contender : Nat) :
    ((permit ()).step (.held owner grant) (.acquire contender)).1 = .held owner grant := rfl

theorem other_client (owner contender grant : Nat) (different : contender ≠ owner) :
    ((permit ()).step (.held owner grant) (.release contender grant)).1 = .held owner grant := by
  change next (.held owner grant) (.release contender grant) = _
  simp [next, different]

-- ANCHOR: oldGrant
theorem old_release (owner current old : Nat) (different : old ≠ current) :
    ((permit ()).step (.held owner current) (.release owner old)).1 = .held owner current := by
  -- Expose the state transition. The underscore keeps the goal's original right-hand side.
  change next (.held owner current) (.release owner old) = _
  simp [next, different]
-- ANCHOR_END: oldGrant

theorem matching_release (client grant : Nat) :
    ((permit ()).step (.held client grant) (.release client grant)).1 = .free (grant + 1) := by
  change next (.held client grant) (.release client grant) = _
  simp [next]

/-!
## Replay the delayed packet as data

Client 7 acquires grant 0. Client 8 tries to acquire it while it is held.
Client 7 releases, reacquires grant 1, and repeats the release for grant 0.
The final state still names client 7 and grant 1. This example trusts its
callers and keeps its counter in memory for one actor lifetime.
-/

def run : State :=
  let history : List Event := [.acquire 7, .acquire 8, .release 7 0, .acquire 7, .release 7 0]
  -- Feed each resulting state into the next turn, including the delayed release at the end.
  history.foldl (fun s e => ((permit ()).step s e).1) (.free 0)

#guard run == .held 7 1

end Examples.Permit
