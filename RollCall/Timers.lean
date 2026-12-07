import Std

namespace RollCall

/-- A slot belongs to one incarnation. Unkeyed timers have independent slots. -/
structure TimerSlot where
  serial : Nat
  key : Option Nat
  deriving BEq, Repr, DecidableEq

/-- Per-incarnation timer reservations, including deadlines attached to calls. -/
structure TimerBook where
  limit : Nat := 64
  slots : List TimerSlot := []
  bounded : slots.length ≤ limit := by simp

namespace TimerBook

def contains (b : TimerBook) (serial : Nat) : Bool :=
  b.slots.any (·.serial == serial)

def findKey? (b : TimerBook) (key : Nat) : Option Nat :=
  (b.slots.find? (·.key == some key)).map (·.serial)

def erase (b : TimerBook) (serial : Nat) : TimerBook where
  limit := b.limit
  slots := b.slots.filter (·.serial != serial)
  bounded := Nat.le_trans (List.length_filter_le ..) b.bounded

/-- Replacement releases the old slot before checking capacity. -/
def arm (b : TimerBook) (key : Option Nat) (serial : Nat) : Option (TimerBook × Option Nat) := do
  let old := key.bind b.findKey?
  let free := (old.map b.erase).getD b
  if room : free.slots.length < b.limit then
    return (⟨b.limit, ⟨serial, key⟩ :: free.slots, room⟩, old)
  else none

theorem arm_bound {b next : TimerBook} {key : Option Nat} {serial : Nat} {old : Option Nat}
    (ok : b.arm key serial = some (next, old)) : next.slots.length ≤ b.limit := by
  unfold arm at ok
  dsimp at ok
  split at ok
  · cases ok
    assumption
  · contradiction

/-- Exactly the generation previously bound to the key is displaced. -/
theorem arm_previous {b next : TimerBook} {key : Option Nat} {serial : Nat} {old : Option Nat}
    (ok : b.arm key serial = some (next, old)) : old = key.bind b.findKey? := by
  unfold arm at ok
  dsimp at ok
  split at ok
  · cases ok
    rfl
  · contradiction

/-- A key that already owns a slot can rearm even when every slot is occupied. -/
theorem replace_fits {b : TimerBook} {key old : Nat} (serial : Nat)
    (prior : b.findKey? key = some old) :
    ∃ next, b.arm (some key) serial = some (next, some old) := by
  cases hit : b.slots.find? (·.key == some key) with
  | none => simp [findKey?, hit] at prior
  | some slot =>
    have id : slot.serial = old := by simpa [findKey?, hit] using prior
    have smaller : (b.erase old).slots.length < b.slots.length := by
      apply List.length_filter_lt_length_iff_exists.mpr
      exact ⟨slot, List.mem_of_find?_eq_some hit, by simp [id]⟩
    have room := Nat.lt_of_lt_of_le smaller b.bounded
    simp [arm, prior, room]

/-- A full book refuses an additional slot, including anonymous timers. -/
theorem arm_full (b : TimerBook) (key : Option Nat) (serial : Nat)
    (additional : key.bind b.findKey? = none) (full : b.limit ≤ b.slots.length) :
    b.arm key serial = none := by
  simp [arm, additional, Nat.not_lt.mpr full]

theorem erase_absent (b : TimerBook) (serial : Nat) : (b.erase serial).contains serial = false := by
  simp [erase, contains, List.any_eq_false]

end TimerBook

inductive TimerCancel where
  | cancelled | absent | stale
  deriving BEq, Repr, DecidableEq

end RollCall
