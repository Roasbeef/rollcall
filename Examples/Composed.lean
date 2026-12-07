import RollCall.Composition
import RollCall.Chunking
import RollCall.Runtime
import Examples.Seats

/-!
# Run a room and a sliced calculation in one runtime

The left component is the room you already know. The right component computes the
same 640,000 arithmetic iterations as the scheduling benchmark. It gives the owner
a chance to run another actor after every 10,000 iterations.
-/

namespace Examples.Composed
open RollCall

-- ANCHOR: components
def mix (x : UInt64) : UInt64 := x * 6364136223846793005 + 1442695040888963407

def rounds : Nat := 640000
-- The proof next to the slice size rules out a zero-work continuation.
def sliceSize : {n : Nat // 0 < n} := ⟨10000, by decide⟩

abbrev worker := Chunking.program mix 1 rounds sliceSize
abbrev system := Program.compose Seats.rooms worker
-- ANCHOR_END: components

/-- Reuse the original theorem about the room's handler inside the composed runtime. -/
theorem room_bound {r : Nat} (c : Cell system (.inl r)) : c.state ≤ 3 := by
  apply Program.frame_left Seats.rooms worker (I := fun n => n ≤ 3) _ c
  intro s reached
  -- A left cell's history contains exactly the original room's state transitions.
  exact LocalReachable.invariant (b := Seats.rooms r) (I := fun n => n ≤ 3)
    (Nat.zero_le 3) (Seats.step_bound r) reached

/-- A right cell in this same runtime always represents the original 640,000-step answer. -/
theorem calculation_answer (c : Cell system (.inr ())) :
    c.state.answer mix = Chunking.iterate mix rounds 1 :=
  Program.frame_right Seats.rooms worker (I := fun cur => cur.answer mix = _)
    (Chunking.reachable_refines mix 1 rounds sliceSize) c

/-- The caller receives the committed answer and the number of occupied seats. -/
def run : IO (UInt64 × Nat) := do
  let finished ← IO.Promise.new
  let reserved ← IO.Promise.new
  let slices ← IO.mkRef 0
  let reservations ← IO.mkRef 0
  -- Include the last short slice. A zero-round calculation finishes on the initial resume.
  let expected := max 1 ((rounds + sliceSize.val - 1) / sliceSize.val)
  let rt ← Runtime.start system (observe := fun out => do
    match out with
    | .dispatched (.inr ()) _ (.resume _) =>
      -- The last dispatch wakes the reader after all slices commit.
      if (← slices.modifyGet fun n => (n + 1, n + 1)) == expected then finished.resolve ()
    | .dispatched (.inl _) _ .reserve =>
      if (← reservations.modifyGet fun n => (n + 1, n + 1)) == 4 then reserved.resolve ()
    | _ => pure ())
  try
    let some room ← rt.spawn (.inl 12) | throw (IO.userError "room already open")
    let some task ← rt.spawn (.inr ()) | throw (IO.userError "calculation already running")
    -- The event payload has the original component's type. Project the live PID into it.
    unless (← rt.send task (.resume task.ofInr)) == .admitted do
      throw (IO.userError "first slice refused")
    for _ in [:4] do
      unless (← rt.send room .reserve) == .admitted do throw (IO.userError "reservation refused")
    discard <| IO.wait finished.result?
    discard <| IO.wait reserved.result?
    let some cursor ← rt.state task | throw (IO.userError "worker retired")
    let some answer := cursor.result? | throw (IO.userError "unfinished calculation")
    let some seats ← rt.state room | throw (IO.userError "room retired")
    -- Compare with doing the identical calculation in a single turn.
    unless answer == Chunking.iterate mix rounds 1 && seats == 3 do
      throw (IO.userError "unexpected composed result")
    return (answer, seats)
  finally rt.close

end Examples.Composed
