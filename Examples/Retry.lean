import RollCall

/-!
# Handle a retried credit

Run `lake exe demo retry`. A client earns five points. Its acknowledgment
gets lost, so it sends the credit again. Both messages are valid admissions.
The account must recognize the *business operation* to avoid granting ten points.
-/

namespace Examples.Retry
open RollCall

structure Credit where
  id : Nat  -- The sender reuses this ID when retrying the same credit.
  points : Nat

structure Account where
  applied : List Nat := []
  points : Nat := 0
  deriving DecidableEq, Repr

/-!
## Record the ID in the same turn as the points

The sender reuses the same ID for a retry. `∈` tests list membership.
For a fresh ID, `::` adds it to the list and the account adds the points.
The first accepted payload wins if a caller reuses an ID with a different amount.
-/

def post (s : Account) (c : Credit) : Account :=
  if c.id ∈ s.applied then s  -- Returning s keeps both the balance and the ID list intact.
  -- Publish the new ID and the new balance together as the next actor state.
  else { applied := c.id :: s.applied, points := s.points + c.points }

abbrev protocol : Protocol Unit := ⟨fun _ => Account, fun _ => Credit, fun _ => Empty⟩

def ledger : Program protocol := fun role => Behavior.on (r := role) {} fun c =>
  modify fun s => post s c

/-!
## Prove what a retry can change

The hypothesis `seen` says the account has already applied the ID. The first
theorem says the whole state survives another message carrying that ID.
The second says processing any credit retains all earlier IDs. Together they
explain why unrelated credits can arrive between an original and its retry.
`change` unfolds the handler to its state update. `simp` uses the membership
fact to evaluate the conditional.
-/

-- ANCHOR: duplicate
theorem duplicate (s : Account) (c : Credit) (seen : c.id ∈ s.applied) :
    ((ledger ()).step s c).1 = s := by
  -- Unfold the turn until the goal refers to the same post function we just defined.
  change post s c = s
  simp [post, seen]  -- The membership test succeeds by the hypothesis seen.
-- ANCHOR_END: duplicate

theorem retains (s : Account) (c : Credit) (id : Nat) (seen : id ∈ s.applied) :
    id ∈ ((ledger ()).step s c).1.applied := by
  change id ∈ (post s c).applied
  -- Split on whether c is a retry. The earlier ID survives either branch.
  by_cases repeated : c.id ∈ s.applied <;> simp [post, repeated, seen]

theorem fresh (s : Account) (c : Credit) (unseen : c.id ∉ s.applied) :
    ((ledger ()).step s c).1 = ⟨c.id :: s.applied, s.points + c.points⟩ := by
  change post s c = _
  simp [post, unseen]

/-!
## Deliver two credits and a late retry

`foldl` threads one account through a list from left to right. Operation 8
earns three points between the two copies of operation 7. The expected total
is eight. Clearing this actor on restart would also clear its IDs. A real
account needs a durable record shared with any durable balance update.
-/

def run : Nat :=
  -- Put a different credit between the two copies of operation 7 to test a late retry.
  let credits : List Credit := [⟨7, 5⟩, ⟨8, 3⟩, ⟨7, 5⟩]
  let final := credits.foldl (fun s c => ((ledger ()).step s c).1) {}
  final.points

#guard run == 8

end Examples.Retry
