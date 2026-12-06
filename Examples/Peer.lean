import RollCall

namespace Examples.Peer
open RollCall

structure Attempt where
  number : Nat
  request : Nat
  deriving Repr, DecidableEq, Inhabited

structure State where
  cursor : Nat := 0
  commits : Nat := 0
  nextAttempt : Nat := 0
  pending : Option Attempt := none
  deriving Repr, DecidableEq, Inhabited

inductive Event where
  | batch (request height : Nat) (deadline : Option Nat := none)
  | validated (attempt : Attempt) (height : Nat)
  | timeout (attempt : Attempt)
  deriving Repr, DecidableEq, Inhabited

structure Validation where
  attempt : Attempt
  height : Nat
  deriving Repr, Inhabited

abbrev protocol : Protocol Nat := ⟨fun _ => State, fun _ => Event, fun _ => Validation⟩

def peers : Program protocol := fun r => Behavior.on (r := r) {} fun e => do
  let s ← get
  match e with
  | .batch request height deadline =>
    let a := { number := s.nextAttempt, request }
    set { s with pending := some a, nextAttempt := s.nextAttempt + 1 }
    Turn.emit (.request ⟨a, height⟩)
    if let some ms := deadline then Turn.emit (.after ms (.timeout a))
  | .validated a height =>
    if s.pending == some a then
      set { s with cursor := max s.cursor height, commits := s.commits + 1, pending := none }
  | .timeout a =>
    if s.pending == some a then set { s with pending := none }

/-- Stable observations used in both the pure and loopback acceptance tests. -/
structure View where
  state : State
  mailbox : List Event
  tickets : List Nat
  deriving Repr, DecidableEq

def view (w : World peers) (pid : Pid (0 : Nat)) : Option View := do
  let c ← w.inspect pid
  return ⟨c.state, c.mailbox.toArray.toList, c.pending.toList.mergeSort⟩

def observe : Output protocol → String
  | .dispatched r pid e => s!"dispatch {r}/{pid.generation} {reprStr e}"
  | .job r t j => s!"job {r}/{t.owner.generation}/{t.serial} request={j.attempt.request}"
  | .timer r t ms _ => s!"timer {r}/{t.owner.generation}/{t.serial} +{ms}ms"
  | .sent addr d => s!"send {addr.role}/{addr.pid.generation} {reprStr d}"
  | .down d => s!"down {d.role}/{d.pid.generation} watcher={d.watcher}"
end Examples.Peer
