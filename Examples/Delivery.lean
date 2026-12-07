import RollCall.Simulation

/-!
# Deliver two producers' messages to one receiver

Run `lake exe demo delivery`. Producer 0 emits the numbers 1 and 2 in one
turn. Producer 1 emits 3 in the next. Choosing which route moves first
changes the receiver's view while each individual producer stays in order.
-/
namespace Examples.Delivery
open RollCall

inductive Event where
  | produce (destination : Pid (2 : Nat)) (values : List Nat)
  | item (value : Nat)
  | receipt (value : Nat) (result : RollCall.Delivery)
  deriving Repr, DecidableEq

structure State where
  values : List Nat := []
  receipts : List (Nat × RollCall.Delivery) := []
  deriving Repr, DecidableEq

abbrev protocol : Protocol Nat := ⟨fun _ => State, fun _ => Event, fun _ => Empty⟩

-- ANCHOR: producers
def actors : Program protocol := fun role => Behavior.on (r := role) {} fun e => do
  match e with
  | .produce destination values =>
    for n in values do Turn.tellChecked destination (.item n) (.receipt n)
  | .item n => modify fun s => { s with values := s.values ++ [n] }
  | .receipt n result =>
    modify fun s => { s with receipts := s.receipts ++ [(n, result)] }
-- ANCHOR_END: producers

/-- Capture the three incarnations. Restarting role 2 later creates a different route. -/
structure Producers where
  sim : Simulation actors
  first : Pid (0 : Nat)
  second : Pid (1 : Nat)
  sink : Pid (2 : Nat)

def setup (world : World actors := {}) : Except String Producers := do
  let (w, some first) := world.spawn 0 | throw "first producer already exists"
  let (w, some second) := w.spawn 1 | throw "second producer already exists"
  let (w, some sink) := w.spawn 2 | throw "sink already exists"
  return ⟨{ world := w }, first, second, sink⟩

/-- Drive a producer in a quiet simulation. The turn leaves its accepted sends in transit. -/
def produce (s : Simulation actors) {r : Nat} (pid : Pid r) (sink : Pid (2 : Nat))
    (ns : List Nat) : Except String (Simulation actors × List (Output protocol)) := do
  let (w, d) := s.world.send pid (.produce sink ns)
  unless d == .admitted do throw "producer mailbox unavailable"
  return (s.withWorld w).emitTurn

def run : Except String (List Nat) := do
  let p ← setup
  let (s, _) ← produce p.sim p.first p.sink [1, 2]
  let (s, _) ← produce s p.second p.sink [3]
  let sink := ⟨2, p.sink⟩
-- ANCHOR: selection
  let (s, _) ← s.deliver ⟨1, p.second⟩ sink
  let (s, _) ← s.deliver ⟨0, p.first⟩ sink
  let (s, _) ← s.deliver ⟨0, p.first⟩ sink
-- ANCHOR_END: selection
  -- The three payloads and their three receipts are now ready for ordinary actor turns.
  let endState := (List.range 6).foldl (fun (s : Simulation actors) _ => s.emitTurn.1) s
  let some cell := endState.world.inspect p.sink | throw "receiver retired"
  return cell.state.values
end Examples.Delivery
