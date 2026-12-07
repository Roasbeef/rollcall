import RollCall.World

namespace RollCall.Chunking

/-- Perform exactly `n` iterations. The recursive call is in tail position. -/
def iterate (step : α → α) : Nat → α → α
  | 0, value => value
  | n + 1, value => iterate step n (step value)

/-- Splitting a pure iteration after `first` steps preserves its final value. -/
theorem iterate_add (step : α → α) (first rest : Nat) (value : α) :
    iterate step (first + rest) value = iterate step rest (iterate step first value) := by
  induction first generalizing value with
  | zero => simp [iterate]
  | succ n ih => rw [Nat.succ_add, iterate, iterate, ih]

/-- Save this cursor in actor state between turns. -/
structure Cursor (α : Type) where
  value : α
  remaining : Nat
  deriving Repr

namespace Cursor

/-- The split computation's final answer, used to reason about an unfinished turn. -/
def answer (step : α → α) (c : Cursor α) := iterate step c.remaining c.value

/-- Readers of this interface observe a result only after the final slice. -/
def result? (c : Cursor α) : Option α := if c.remaining = 0 then some c.value else none

def advance (step : α → α) (budget : Nat) (c : Cursor α) : Cursor α :=
  let count := min budget c.remaining
  ⟨iterate step count c.value, c.remaining - count⟩

/-- Each slice preserves the answer of the corresponding unsplit computation. -/
theorem advance_answer (step : α → α) (budget : Nat) (c : Cursor α) :
    (c.advance step budget).answer step = c.answer step := by
  unfold answer advance
  dsimp
  rw [← iterate_add, Nat.add_sub_of_le (Nat.min_le_right ..)]

/-- Each delivered positive-budget turn that still has work decreases the remaining count. -/
theorem advance_decreases (step : α → α) {budget : Nat} (positive : 0 < budget)
    (c : Cursor α) (unfinished : 0 < c.remaining) :
    (c.advance step budget).remaining < c.remaining := by
  simp only [advance]
  omega

/-- A partial slice stutters for a client observing `result?`. -/
theorem advance_stutters (step : α → α) {budget : Nat} (c : Cursor α)
    (partialSlice : budget < c.remaining) :
    (c.advance step budget).result? = c.result? := by
  have after : c.remaining - min budget c.remaining ≠ 0 := by omega
  have before : c.remaining ≠ 0 := by omega
  simp [result?, advance, after, before]

/-- The completing slice publishes the result of the single atomic computation. -/
theorem advance_commits (step : α → α) {budget : Nat} (c : Cursor α)
    (fits : c.remaining ≤ budget) :
    (c.advance step budget).result? = some (c.answer step) := by
  simp [result?, advance, answer, Nat.min_eq_right fits]

end Cursor

/-- A poll gives clients an event that can interleave between any two slices. -/
inductive Event (r : Unit) where
  | resume (self : Pid r)
  | poll

abbrev protocol (α : Type) : Protocol Unit where
  State _ := Cursor α
  Event := Event
  Job _ := Empty

/-- A positive budget ensures a delivered resume on unfinished work makes progress.
The resume message carries an address. The cursor stays in the live cell. -/
def program (step : α → α) (seed : α) (rounds : Nat) (budget : {n : Nat // 0 < n}) : Program (protocol α) :=
  fun _ => {
    init := ⟨seed, rounds⟩
    step := fun c event =>
      match event with
      | .poll => (c, [])
      | .resume self =>
        let next := c.advance step budget.val
        (next, if next.remaining = 0 then [] else [.tell self (.resume self)]) }

/-- All states reached by this handler refine the unsplit result, including after interleaved polls. -/
theorem reachable_refines (step : α → α) (seed : α) (rounds : Nat) (budget : {n : Nat // 0 < n})
    {r : Unit} {cur : Cursor α} (reached : LocalReachable (program step seed rounds budget r) cur) :
    cur.answer step = iterate step rounds seed := by
  apply LocalReachable.invariant (b := program step seed rounds budget r)
    (I := fun (cur : Cursor α) => cur.answer step = iterate step rounds seed) _ _ reached
  · rfl
  · intro cur event h
    cases event with
    | poll => exact h
    | resume self => exact (cur.advance_answer step budget).trans h

/-- Every live cell has a certified history. A replacement starts again with the seed. -/
theorem program_refines (step : α → α) (seed : α) (rounds : Nat) (budget : {n : Nat // 0 < n})
    {r : Unit} (c : Cell (program step seed rounds budget) r) :
    c.state.answer step = iterate step rounds seed :=
  reachable_refines step seed rounds budget c.reachable

/-- One observable step of a live calculation can keep its result or publish the expected answer. -/
inductive ResultStep (expected : α) : Option α → Option α → Prop
  | stutter (before : Option α) : ResultStep expected before before
  | publish : ResultStep expected none (some expected)

/-- One turn of the actual handler refines an atomic calculation observed through `result?`.
The two states come from the same cell incarnation. Polls and redundant resumes are allowed. -/
theorem step_refines (step : α → α) (seed : α) (rounds : Nat) (budget : {n : Nat // 0 < n})
    {r : Unit} (c : Cell (program step seed rounds budget) r) (e : Event r) :
    ResultStep (iterate step rounds seed) c.state.result?
      (((program step seed rounds budget r).step c.state e).1.result?) := by
  cases e with
  | poll => exact .stutter _
  | resume self =>
    change ResultStep _ c.state.result? (c.state.advance step budget).result?
    by_cases partialSlice : budget.val < c.state.remaining
    · rw [Cursor.advance_stutters step c.state partialSlice]
      exact .stutter _
    · have fits : c.state.remaining ≤ budget.val := Nat.le_of_not_gt partialSlice
      rw [Cursor.advance_commits step c.state fits]
      by_cases done : c.state.remaining = 0
      · have visible : c.state.result? = some (c.state.answer step) := by
          simp [Cursor.result?, Cursor.answer, done, iterate]
        rw [visible]
        exact .stutter _
      · rw [program_refines step seed rounds budget c]
        simp [Cursor.result?, done]
        exact .publish

end RollCall.Chunking
