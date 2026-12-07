import RollCall

/-!
# Let a room own its last seat

Run `lake exe demo seats` and predict what four reservations will do in a
three-seat room. Then follow the count through the handler, the proof, and
the live mailbox below.
-/

namespace Examples.Seats
open RollCall

/-!
## Write the rule once

`inductive` introduces a type by listing its possible values. Here the two
events carry no data. In the protocol triple `⟨…⟩`, the fields give the
state, event and job types for each room number. `fun _ => Nat` means every
room keeps a natural number. `Empty` has no values, so a room cannot issue a job.

`Behavior.on` takes the initial count and a function of the incoming event.
`modify` applies a function to the current count. Try evaluating
`((rooms 12).step 3 .reserve).1` with `#eval` below the definition.
The projection `.1` selects the new state from the pair of state and commands.
-/

-- ANCHOR: model
inductive Event where
  | reserve | release  -- Each constructor is a complete message for the room.
  deriving Repr

abbrev protocol : Protocol Nat := ⟨fun _ => Nat, fun _ => Event, fun _ => Empty⟩

def rooms : Program protocol := fun r => Behavior.on (r := r) 0 fun event => do
  -- Both branches update the count for room r in a single turn.
  match event with
  | .reserve => modify fun occupied => min 3 (occupied + 1)
  | .release => modify fun occupied => occupied - 1  -- On Nat, 0 - 1 is 0.
-- ANCHOR_END: model

/-!
Lean can check a few predictions before we start a runtime. Each `#guard`
below must hold for this file to compile. In the editor, replace `#guard`
with `#eval` and remove the equality to inspect the resulting count.
-/

-- ANCHOR: predictions
#guard ((rooms 12).step 2 .reserve).1 == 3
#guard ((rooms 12).step 3 .reserve).1 == 3  -- A full room stays full.
#guard ((rooms 12).step 0 .release).1 == 0
-- ANCHOR_END: predictions

/-!
## Pause before the room handles its mail

The live runtime picks the next ready actor for you. In a `World`, you can
stop after a send and inspect the room. Each pair below records occupied
seats first and waiting messages second. Predict which number changes on
admission and which changes when you dispatch the message.
-/

-- ANCHOR: mailboxWalk
def mailboxWalk : Option (List (Nat × Nat)) := do
  let empty : World rooms := { capacity := 1 }  -- One waiting message per room.
  let (opened, address) := empty.spawn 12
  let room ← address  -- Stop with none if room 12 could not be opened.
  let (queued, first) := opened.send room .reserve
  guard (first == .admitted)
  let before ← queued.inspect room
  let (busy, second) := queued.send room .reserve
  guard (second == .full)  -- The first message is still waiting.
  let (handled, _) := busy.dispatch
  let after ← handled.inspect room
  return [(before.state, before.size), (after.state, after.size)]

#guard mailboxWalk == some [(0, 1), (1, 0)]
-- ANCHOR_END: mailboxWalk

/-!
## Explain why the fourth reservation is safe

Read `h : s ≤ 3` as a fact we may assume about the old state. The goal after
the colon says the new state also fits. `cases e` asks Lean for one goal per
event. For a reservation, `min` is at most its first argument. For a release,
subtraction on `Nat` can only lower the count and stops at zero.

The second theorem starts with a live PID. Its cell carries evidence of how the
state was reached. Supply the initial bound and the one-turn proof to
`World.actor_invariant` to cover every sequence of turns for that room.
-/

-- ANCHOR: invariant
theorem step_bound (r s : Nat) (e : Event) (h : s ≤ 3) :
    ((rooms r).step s e).1 ≤ 3 := by
  -- Split the goal by event. Each branch now has a concrete expression for the new count.
  cases e with
  | reserve => exact Nat.min_le_left _ _
  -- Subtraction gives s - 1 ≤ s. The hypothesis h supplies s ≤ 3.
  | release => exact Nat.le_trans (Nat.sub_le ..) h

theorem never_overbooked (w : World rooms) {r : Nat} (pid : Pid r)
    (c : Cell rooms r) (live : w.inspect pid = some c) : c.state ≤ 3 :=
  -- Start the proof at occupancy zero, then reuse step_bound for every subsequent turn.
  World.actor_invariant live (by change 0 ≤ 3; decide) (step_bound r)
-- ANCHOR_END: invariant

/-!
## Run the same rule in a mailbox

`←` runs an action inside `do` and binds the result. Spawning returns an
`Option`. The `let some room ← … | throw …` line unwraps the new address or
exits if room 12 was already open. Each of the four sends must be admitted.
The handler caps the count, so the demo prints `occupied 3/3`.
-/

-- ANCHOR: run
def run : IO Nat := do
  let rt ← Runtime.start rooms
  try
    let some room ← rt.spawn 12 | throw (IO.userError "room already open")
    for _ in [:4] do  -- Send once more than the room can accommodate.
      unless (← rt.send room .reserve) == .admitted do throw (IO.userError "reservation refused")
    -- A send receipt describes mailbox admission. Read the room to learn its occupancy.
    let some occupied ← rt.state room | throw (IO.userError "room closed")
    return occupied
  finally rt.close
-- ANCHOR_END: run
end Examples.Seats
