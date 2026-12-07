import RollCall.Recording

namespace RollCall.Input

variable {R : Type} [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R]
variable {p : Protocol R} {prog : Program p}

/-- Execute the same transitions as the native owner and frame replayer. -/
def runHistory (w : World prog) (inputs : List (Input p)) : World prog :=
  inputs.foldl (fun current input => (input.apply current).1) w

/-- State the environment assumptions at the instant each input occurs.
Use `fun _ _ => True` for an unrestricted environment. -/
def permitted (allow : World prog → Input p → Prop) (w : World prog) :
    List (Input p) → Prop
  | [] => True
  | i :: rest => allow w i ∧ permitted allow (i.apply w).1 rest

/-- Induct over a whole scheduler world. The predicate may relate several actors,
queued messages, and work held by actors that have since retired. -/
theorem history_invariant {I : World prog → Prop} {allow : World prog → Input p → Prop}
    (step : ∀ w i, allow w i → I w → I (i.apply w).1)
    (w : World prog) (start : I w) (inputs : List (Input p))
    (valid : permitted allow w inputs) : I (runHistory w inputs) := by
  induction inputs generalizing w with
  | nil => exact start
  | cons i rest ih => exact ih _ (step w i valid.1 start) valid.2

/-- Frame rule for global observations. Operations that preserve the complete chosen
view require no case-specific proof, even if some unrelated part of the world changed. -/
theorem projected_invariant {V : Type} (view : World prog → V) {P : V → Prop}
    {allow : World prog → Input p → Prop}
    (changed : ∀ w i, allow w i → view (i.apply w).1 ≠ view w → P (view w) → P (view (i.apply w).1))
    (w : World prog) (start : P (view w)) (inputs : List (Input p))
    (valid : permitted allow w inputs) : P (view (runHistory w inputs)) := by
  apply history_invariant (I := fun current => P (view current)) (allow := allow) _ w start inputs valid
  intro current input enabled ok
  by_cases same : view (input.apply current).1 = view current
  · simpa only [same] using ok
  · exact changed current input enabled same ok

/-- All input sequences satisfy the unrestricted environment contract. -/
theorem permitted_all (w : World prog) (inputs : List (Input p)) :
    permitted (fun _ _ => True) w inputs := by
  induction inputs generalizing w with
  | nil => trivial
  | cons _ _ ih => exact ⟨trivial, ih _⟩

end RollCall.Input
