import Std

namespace RollCall

/-- A closed part of a protocol and the environment that drives it. List every enabled choice.
A terminal state ends the scenario. A nonterminal state with no choices is a deadlock. -/
structure SearchModel (S A : Type) where
  enabled : S → List A
  step : S → A → Except String S
  terminal : S → Bool
  violation : S → Option String := fun _ => none

structure SearchBounds where
  maxDepth : Nat
  maxStates : Nat := 100000
  deriving Repr

inductive SearchLimit where
  | depth | states
  deriving Repr, DecidableEq

inductive SearchFailure where
  | violation (reason : String)
  | deadlock
  | invalidStep (reason : String)
  /-- Split the history at this index. Repeating the nonempty suffix can postpone service forever. -/
  | starvation (cycleStart : Nat)
  deriving Repr, DecidableEq

inductive SearchOutcome (A : Type) where
  | exhausted
  | limited (limit : SearchLimit)
  | counterexample (failure : SearchFailure) (history : List A)
  deriving Repr, DecidableEq

structure SearchReport (A : Type) where
  /-- Number of distinct nodes admitted to the search, including its starting state. -/
  states : Nat
  outcome : SearchOutcome A
  deriving Repr

namespace SearchModel

private structure Node (S A : Type) where
  state : S
  /-- Store histories backwards so siblings share their common prefix. -/
  reversed : List A

private def breadthFirst {S A K : Type} [BEq K] [Hashable K]
    (model : SearchModel S A) (initial : S) (bounds : SearchBounds)
    (key : S → Option K) : SearchReport A := Id.run do
  if bounds.maxStates == 0 then return ⟨0, .limited .states⟩
  let mut seen : Std.HashSet K := ∅
  if let some k := key initial then seen := seen.insert k
  let mut count := 1
  let mut layer : Array (Node S A) := #[⟨initial, []⟩]
  for depth in [:bounds.maxDepth + 1] do
    -- Check every state at this distance before taking an edge to a deeper failure.
    let mut expand : Array (Node S A × List A) := #[]
    for node in layer do
      if let some reason := model.violation node.state then
        return ⟨count, .counterexample (.violation reason) node.reversed.reverse⟩
      unless model.terminal node.state do
        let choices := model.enabled node.state
        if choices.isEmpty then return ⟨count, .counterexample .deadlock node.reversed.reverse⟩
        expand := expand.push (node, choices)
    if expand.isEmpty then return ⟨count, .exhausted⟩
    if depth == bounds.maxDepth then return ⟨count, .limited .depth⟩
    let mut nextLayer := #[]
    for (node, choices) in expand do
      for action in choices do
        let history := action :: node.reversed
        match model.step node.state action with
        | .error reason => return ⟨count, .counterexample (.invalidStep reason) history.reverse⟩
        | .ok next =>
          let identity := key next
          if identity.any seen.contains then continue
          if count == bounds.maxStates then return ⟨count, .limited .states⟩
          if let some k := identity then seen := seen.insert k
          nextLayer := nextLayer.push ⟨next, history⟩
          count := count + 1
    if nextLayer.isEmpty then return ⟨count, .exhausted⟩
    layer := nextLayer
  return ⟨count, .limited .depth⟩

/-- Explore every enabled schedule, including distinct histories reaching the same state.
Use this for a full simulation when you do not have an exact, comparable state key. -/
def search (model : SearchModel S A) (initial : S) (bounds : SearchBounds) : SearchReport A :=
  breadthFirst model initial bounds (fun _ => (none : Option Unit))

/-- Explore each key once, at its shallowest depth. Equal keys must have identical
terminal/violation observations and matching labelled successors up to the key. -/
def searchBy [BEq K] [Hashable K] [LawfulBEq K] [LawfulHashable K]
    (model : SearchModel S A) (key : S → K) (initial : S) (bounds : SearchBounds) :
    SearchReport A :=
  breadthFirst model initial bounds (some ∘ key)

private structure CycleNode (S K : Type) where
  state : S
  anchor : Option K := none
  closed : Bool := false

private structure CycleStep (A : Type) where
  mark : Bool
  action : A

/-- Find a repeatable schedule that leaves a request waiting without a progress edge.
The product search may start tracking a cycle at any waiting state. A violation requires
a nonempty path back to that exact state key. Ordinary reconvergence is insufficient.

The key must also preserve `waiting` and the labelled `progress` observation. The
witness assumes the scheduler may keep choosing the reported cycle. A fairness policy
can rule out that infinite schedule. Run `searchBy` separately for safety and deadlock. -/
def starvationBy [BEq K] [Hashable K] [LawfulBEq K] [LawfulHashable K]
    (model : SearchModel S A) (key : S → K) (waiting : S → Bool)
    (progress : S → A → S → Bool) (initial : S) (bounds : SearchBounds) : SearchReport A := Id.run do
  let product : SearchModel (CycleNode S K) (CycleStep A) := {
    enabled := fun n =>
      let actions := model.enabled n.state
      let ordinary := actions.map fun a => ⟨false, a⟩
      if n.anchor.isNone && waiting n.state then ordinary ++ actions.map (fun a => ⟨true, a⟩)
      else ordinary
    terminal := fun n => model.terminal n.state || (model.enabled n.state).isEmpty
    violation := fun n => if n.closed then some "pending cycle" else none
    step := fun n edge => do
      let next ← model.step n.state edge.action
      let anchor := if edge.mark then some (key n.state) else n.anchor
      if progress n.state edge.action next || !waiting next then return { state := next }
      return ⟨next, anchor, anchor == some (key next)⟩ }
  let result := product.searchBy (fun n => (key n.state, n.anchor, n.closed))
    { state := initial } bounds
  let outcome := match result.outcome with
    | .exhausted => .exhausted
    | .limited limit => .limited limit
    | .counterexample failure history =>
      let actions := history.map (·.action)
      match failure with
      | .violation _ =>
        -- An earlier marked segment may have ended in progress. The final mark starts this cycle.
        let suffixLength := (history.reverse.takeWhile (!·.mark)).length + 1
        .counterexample (.starvation (history.length - suffixLength)) actions
      | other => .counterexample other actions
  return ⟨result.states, outcome⟩

end SearchModel
end RollCall
