import RollCall

namespace Examples.Seats
open RollCall

-- ANCHOR: model
inductive Event where
  | reserve | release
  deriving Repr

abbrev protocol : Protocol Nat := ⟨fun _ => Nat, fun _ => Event, fun _ => Empty⟩

def rooms : Program protocol := fun r => Behavior.on (r := r) 0 fun event => do
  match event with
  | .reserve => modify fun occupied => min 3 (occupied + 1)
  | .release => modify fun occupied => occupied - 1
-- ANCHOR_END: model

-- ANCHOR: invariant
theorem step_bound (r s : Nat) (e : Event) (h : s ≤ 3) :
    ((rooms r).step s e).1 ≤ 3 := by
  cases e with
  | reserve => exact Nat.min_le_left _ _
  | release => exact Nat.le_trans (Nat.sub_le ..) h

theorem never_overbooked (w : World rooms) {r : Nat} (pid : Pid r)
    (c : Cell rooms r) (live : w.inspect pid = some c) : c.state ≤ 3 :=
  World.actor_invariant live (by change 0 ≤ 3; decide) (step_bound r)
-- ANCHOR_END: invariant

-- ANCHOR: run
def run : IO Nat := do
  let rt ← Runtime.start rooms
  try
    let some room ← rt.spawn 12 | throw (IO.userError "room already open")
    for _ in [:4] do
      unless (← rt.send room .reserve) == .admitted do throw (IO.userError "reservation refused")
    let some occupied ← rt.state room | throw (IO.userError "room closed")
    return occupied
  finally rt.close
-- ANCHOR_END: run
end Examples.Seats
