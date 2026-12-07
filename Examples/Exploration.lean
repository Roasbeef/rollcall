import RollCall.Explorer
import RollCall.GlobalInvariant
import RollCall.Simulation
import RollCall.Proofs

/-!
# Look for a lost request in a full mailbox

The caller sends one question and expects an answer from the server. Meanwhile another
producer can put a ping into the server's one-place mailbox. Choose which operation
happens first. A refused question leaves the caller waiting for an answer that the
server never received. Run `lake exe demo search` to print the shortest such schedule.
-/

namespace Examples.Exploration
open RollCall

inductive Event where
  | start (server : Pid true)
  | question (caller : Pid false)
  | answer
  | ping

abbrev protocol : Protocol Bool := ⟨fun _ => Bool, fun _ => Event, fun _ => Empty⟩

def conversation : Program protocol
  | false => Behavior.on false fun e => do
    match e with
    | .start server => Turn.ask server fun caller => .question caller
    | .answer => set true  -- Only dispatch of an answer finishes this caller.
    | _ => pure ()
  | true => Behavior.on false fun e => do
    if let .question caller := e then Turn.tell caller .answer

inductive Action where
  | turn
  | ping
  deriving Repr, DecidableEq, Lean.ToJson, Lean.FromJson

structure Scenario where
  sim : Simulation conversation
  caller : Pid false
  server : Pid true
  pingOffered : Bool := false

/-- Start with one pending call and let the search choose when the other producer sends. -/
def initial : Except String Scenario := do
  let empty : World conversation := { capacity := 1 }
  let (w, some caller) := empty.spawn false | throw "caller spawn failed"
  let (w, some server) := w.spawn true | throw "server spawn failed"
  let (w, d) := w.send caller (.start server)
  unless d == .admitted do throw "initial request refused"
  return ⟨{ world := w }, caller, server, false⟩

def choices (s : Scenario) : List Action :=
  (if s.sim.world.ready.isEmpty then [] else [.turn]) ++
    (if s.pingOffered then [] else [.ping])

def advance (s : Scenario) : Action → Except String Scenario
  | .turn => do
    if s.sim.world.ready.isEmpty then throw "no ready actor"
    -- The eager simulation also attempts the outgoing send before the next turn.
    let (sim, _) := s.sim.dispatch
    return { s with sim }
  | .ping => do
    if s.pingOffered then throw "the other producer already sent its ping"
    let (w, _) := s.sim.world.send s.server .ping
    -- The producer tries exactly once, even when the server refuses its ping.
    return { s with sim.world := w, pingOffered := true }

def done (s : Scenario) : Bool := (s.sim.world.inspect s.caller).any (·.state)

def model : SearchModel Scenario Action where
  enabled := choices
  step := advance
  terminal := done

def run : IO Unit := do
  let start ← IO.ofExcept initial
  let report := model.search start { maxDepth := 6, maxStates := 100 }
  let .counterexample .deadlock history := report.outcome
    | throw (IO.userError s!"expected a deadlock, got {repr report.outcome}")
  -- Replay the concrete choices. The final world has neither a reply nor a runnable actor.
  let final ← IO.ofExcept (replay start advance history)
  unless !done final && (choices final).isEmpty do throw (IO.userError "witness did not replay")
  IO.println s!"caller still waiting after {encodeTrace history}"

/-!
## Can two producers both occupy the single work slot?

A service with a single external resource can protect it by admitting only
one job at a time. The following property compares tickets issued by *different*
actors. Their serial numbers can be identical. Their role-indexed keys remain distinct.
It applies to arbitrary scheduler inputs, including retirements while workers run.
-/

private theorem exclusiveKeys {K : Type} [BEq K] [Hashable K] [LawfulBEq K]
    [LawfulHashable K] (s : Std.HashSet K) (small : s.size ≤ 1)
    {a b : K} (different : a ≠ b) (held : a ∈ s) : b ∉ s := by
  intro other
  -- Removing a would leave b, so the remaining set must contain at least one element.
  have remains : b ∈ s.erase a := by simp [different, other]
  have nonempty := Std.HashSet.isEmpty_eq_false_iff_exists_mem.mpr ⟨b, remains⟩
  rw [Std.HashSet.isEmpty_eq_size_eq_zero, Std.HashSet.size_erase, ite_eq_left held] at nonempty
  simp at nonempty
  omega

/-- When the service starts with one slot, no history lets two distinct roles hold it. -/
theorem producers_exclusive {R : Type} [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R]
    {p : Protocol R} {prog : Program p} (w : World prog) (limit : w.workLimit = some 1)
    (inputs : List (Input p)) {a b : R} (different : a ≠ b) (left : Ticket a) (right : Ticket b) :
    let final := Input.runHistory w inputs
    final.holdsWork left.workKey → ¬final.holdsWork right.workKey := by
  -- Project onto the service's configuration. Every scheduler operation preserves that view.
  have configured : (Input.runHistory w inputs).workLimit = some 1 :=
    Input.projected_invariant (·.workLimit) (P := (· = some 1))
      (fun current input _ changes => (changes (Input.workLimit_apply current input)).elim)
      w limit inputs (Input.permitted_all w inputs)
  have keys : left.workKey ≠ right.workKey := fun h => different (congrArg Prod.fst h)
  exact exclusiveKeys _ ((Input.runHistory w inputs).work.bounded 1 configured) keys

end Examples.Exploration
