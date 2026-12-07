import Examples.Exploration

namespace Tests.Explorer
open RollCall

private def expect (ok : Bool) (reason : String) : IO Unit := unless ok do throw (IO.userError reason)

/-- Actions name their exact destination in these small finite graphs. -/
private def graph (edges : Nat → List Nat) (terminal : Nat → Bool)
    (bad : Nat → Option String := fun _ => none) : SearchModel Nat Nat where
  enabled := edges
  terminal := terminal
  violation := bad
  step := fun source target =>
    if target ∈ edges source then .ok target else .error "disabled edge"

private def boundsAndKeys : IO Unit := do
  let edges : Nat → List Nat
    | 0 => [1, 2]
    | 1 | 2 => [3]
    | _ => []
  let diamond := graph edges (· == 3)
  let byKey := diamond.searchBy id 0 ⟨2, 4⟩
  expect (byKey.outcome == .exhausted && byKey.states == 4) "diamond did not merge at node 3"
  let allPaths := diamond.search 0 ⟨2, 5⟩
  expect (allPaths.outcome == .exhausted && allPaths.states == 5) "unkeyed search lost a history"
  let noCycle := diamond.starvationBy id (fun _ => true) (fun _ _ _ => false) 0 ⟨5, 100⟩
  expect (noCycle.outcome == .exhausted) "reconverging branches were mistaken for a cycle"
  expect ((diamond.searchBy id 0 ⟨2, 0⟩).outcome == .limited .states) "zero-state budget ignored"
  expect ((diamond.searchBy id 0 ⟨2, 3⟩).outcome == .limited .states) "state cutoff misreported"
  expect ((diamond.searchBy id 0 ⟨1, 20⟩).outcome == .limited .depth) "depth cutoff misreported"
  expect ((diamond.searchBy id 3 ⟨0, 1⟩).outcome == .exhausted) "initial terminal not recognized"
  expect ((diamond.searchBy id 4 ⟨0, 1⟩).outcome == .counterexample .deadlock []) "initial deadlock missed"

private def shortest : IO Unit := do
  let model := graph (fun | 0 => [1, 2] | 1 => [3] | 3 => [4] | _ => []) (fun _ => false)
    (fun n => if n == 4 then some "deep" else if n == 2 then some "shallow" else none)
  let result := model.searchBy id 0 ⟨10, 10⟩
  expect (result.outcome == .counterexample (.violation "shallow") [2]) "longer witness returned"
  let invalid := { model with step := fun s t => if s == 1 then .error "bad edge" else model.step s t }
  expect ((invalid.searchBy id 0 ⟨10, 10⟩).outcome == result.outcome)
    "depth-two step error hid depth-one violation"
  let rejected := { model with step := fun _ _ => .error "bad edge" }
  expect ((rejected.searchBy id 0 ⟨10, 10⟩).outcome == .counterexample (.invalidStep "bad edge") [1])
    "invalid action was silently pruned"
  expect (model.violation (← IO.ofExcept (replay 0 model.step [2])) == some "shallow") "witness did not replay"

private def starvation : IO Unit := do
  -- The prefix reaches 1. Cycle 1 → 2 → 1 can postpone the alternative edge to terminal 3 forever.
  let model := graph (fun | 0 => [1] | 1 => [2, 3] | 2 => [1] | _ => []) (· == 3)
  let waiting := fun n : Nat => n == 1 || n == 2
  let report := model.starvationBy id waiting (fun _ _ target => target == 3) 0 ⟨5, 100⟩
  let .counterexample (.starvation start) actions := report.outcome | throw (IO.userError "lost cycle")
  let (lead, cycle) := actions.splitAt start
  let anchor ← IO.ofExcept (replay 0 model.step lead)
  let again ← IO.ofExcept (replay anchor model.step cycle)
  expect (lead == [1] && cycle == [2, 1] && anchor == again) "cycle witness did not replay"
  -- If the 2 → 1 edge services the request, every possible cycle includes progress.
  let fair := model.starvationBy id waiting (fun s _ t => s == 2 && t == 1) 0 ⟨8, 100⟩
  expect (fair.outcome == .exhausted) "progress edge counted as starvation"
  let self := graph (fun _ => [0]) (fun _ => false)
  let loop := self.starvationBy id (fun _ => true) (fun _ _ _ => false) 0 ⟨1, 10⟩
  expect (loop.outcome == .counterexample (.starvation 0) [0]) "missed a one-edge cycle"

private def actorSchedule : IO Unit := do
  let start ← IO.ofExcept Examples.Exploration.initial
  let model := Examples.Exploration.model
  let report := model.search start ⟨6, 100⟩
  let .counterexample .deadlock actions := report.outcome | throw (IO.userError "lost mailbox race")
  expect (actions == [.ping, .turn, .turn]) "unexpected deadlock schedule"
  let encoded := encodeTrace actions
  let decoded ← IO.ofExcept (decodeTrace encoded)
  let stopped ← IO.ofExcept (replay start model.step decoded)
  expect (!model.terminal stopped && (model.enabled stopped).isEmpty) "wrong replay for deadlock"
  let completed ← IO.ofExcept (replay start model.step [.turn, .ping, .turn, .turn])
  expect (model.terminal completed) "positive schedule did not deliver the answer"

def run : IO Unit := do
  boundsAndKeys
  shortest
  starvation
  actorSchedule
  IO.println "PASS bounded BFS, shortest replay, state keys, cutoffs, deadlock and starvation cycle"

end Tests.Explorer
