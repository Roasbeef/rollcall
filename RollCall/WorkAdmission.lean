import RollCall.Actor
import Std.Data.HashSet.Lemmas

namespace RollCall

/-- The actor's role, runtime scope, generation and job serial identify one reservation. -/
abbrev WorkKey (R : Type) := R × Nat × Nat × Nat

def Ticket.workKey {R : Type} {r : R} (t : Ticket r) : WorkKey R :=
  (r, t.owner.scope, t.owner.generation, t.serial)

/-- One ledger for all producers in a service. The limit is fixed in the type of its updates. -/
structure WorkAdmission (R : Type) [BEq R] [Hashable R] (limit : Option Nat) where
  held : Std.HashSet (WorkKey R) := ∅
  bounded : ∀ n, limit = some n → held.size ≤ n := by simp

namespace WorkAdmission
variable {R : Type} [BEq R] [Hashable R] [LawfulBEq R]

/-- Reserve before publishing the job. Unlimited runtimes need no reservation bookkeeping. -/
def reserve {limit : Option Nat} (s : WorkAdmission R limit) (key : WorkKey R) :
    Option (WorkAdmission R limit) :=
  match limit with
  | none => some s
  | some n =>
    if room : s.held.size < n then
      if key ∈ s.held then none
      else some {
        held := s.held.insert key
        bounded := by
          intro bound configured
          cases configured
          exact Nat.le_trans Std.HashSet.size_insert_le room }
    else none

def release {limit : Option Nat} (s : WorkAdmission R limit) (key : WorkKey R) :
    WorkAdmission R limit :=
  match limit with
  | none => s
  | some _ => {
    held := s.held.erase key
    bounded := fun n h => Nat.le_trans Std.HashSet.size_erase_le (s.bounded n h) }

theorem reserve_full {n : Nat} (s : WorkAdmission R (some n)) (key : WorkKey R)
    (full : n ≤ s.held.size) : s.reserve key = none := by
  simp [reserve, Nat.not_lt.mpr full]

/-- Space plus a fresh ticket is sufficient for admission. -/
theorem reserve_available {n : Nat} (s : WorkAdmission R (some n)) (key : WorkKey R)
    (space : s.held.size < n) (fresh : key ∉ s.held) :
    (s.reserve key).isSome := by
  simp [reserve, space, fresh]

/-- Every successful bounded admission adds exactly one distinct outstanding job. -/
theorem reserve_count {n : Nat} {s next : WorkAdmission R (some n)} {key : WorkKey R}
    (accepted : s.reserve key = some next) :
    next.held.size = s.held.size + 1 ∧ next.held.size ≤ n := by
  simp only [reserve] at accepted
  split at accepted <;> try contradiction
  split at accepted <;> try contradiction
  cases accepted
  simp_all [Std.HashSet.size_insert]
  omega

/-- An unknown or already returned key releases zero slots. -/
theorem release_count {n : Nat} (s : WorkAdmission R (some n)) (key : WorkKey R) :
    (s.release key).held.size = if key ∈ s.held then s.held.size - 1 else s.held.size := by
  simp [release, Std.HashSet.size_erase]

end WorkAdmission
end RollCall
