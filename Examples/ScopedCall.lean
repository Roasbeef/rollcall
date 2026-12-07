import RollCall.Simulation

namespace Examples.ScopedCall
open RollCall

inductive CallerEvent where
  | begin (worker : Pid true) (ms : Nat)
  | answer (n : Nat)
  | timeout | cancel | scheduleThree | resetAlarm
  deriving Repr

inductive WorkerEvent where
  | request (ref : CallRef false)
  | finish (n : Nat)

abbrev protocol : Protocol Bool where
  State | false => List Nat | true => Option (CallRef false)
  Event | false => CallerEvent | true => WorkerEvent
  Job := fun _ => Empty

-- ANCHOR: scoped-call
def startQuery (worker : Pid true) (ms : Nat) : Turn protocol false Unit :=
  Turn.call 7 worker .request ms .timeout

def reportAnswer (ref : CallRef false) (value : Nat) : Turn protocol true Unit :=
  Turn.reply ref (.answer value)
-- ANCHOR_END: scoped-call

def actors : Program protocol
  | false => Behavior.on [] fun e => do
    match e with
    | .begin dst ms => startQuery dst ms
    | .answer n => modify (n :: ·)
    | .timeout => modify (0 :: ·)
    | .cancel => Turn.cancelTimer 7
    | .scheduleThree =>
      Turn.after 10 .timeout
      Turn.afterKey 2 20 .timeout
      Turn.after 20 .timeout
    | .resetAlarm =>
      Turn.afterKey 7 0 (.answer 1)
      Turn.afterKey 7 0 (.answer 2)
  | true => Behavior.on none fun e => do
    match e with
    | .request ref => set (some ref)
    | .finish n =>
      if let some ref ← get then reportAnswer ref n

private def submit (s : Simulation actors) (pid : Pid r) (e : protocol.Event r) :
    Except String (Simulation actors) := do
  let (world, result) := s.world.send pid e
  unless result == .admitted do throw s!"driver input refused: {reprStr result}"
  return s.withWorld world

/-- Hold the first reply in transit while the same caller issues a second request. -/
def run : Except String (List String) := do
  let initial : World actors := { timerLimit := 1 }
  let (world, some caller) := initial.spawn false | throw "caller unavailable"
  let (world, some worker) := world.spawn true | throw "worker unavailable"
  let s : Simulation actors := { world }
  let c : Address Bool := ⟨false, caller⟩
  let w : Address Bool := ⟨true, worker⟩

  let s ← submit s caller (.begin worker 50)
  let (s, _) := s.emitTurn
  let (s, _) ← s.deliver c w
  let (s, _) := s.emitTurn
  let s ← submit s worker (.finish 7)
  let (s, _) := s.emitTurn

  let s ← submit s caller (.begin worker 50)
  let (s, _) := s.emitTurn
  let (s, first) ← s.deliver w c
  unless first.any (fun o => o matches .sent _ .spent) do throw "first reply was not spent"

  let (s, _) ← s.deliver c w
  let (s, _) := s.emitTurn
  let s ← submit s worker (.finish 42)
  let (s, _) := s.emitTurn
  let (s, second) ← s.deliver w c
  unless second.any (fun o => o matches .sent _ .admitted) do throw "second reply was not admitted"
  let (s, _) := s.emitTurn
  let some live := s.world.inspect caller | throw "caller retired"
  unless live.state == [42] && s.timers.isEmpty do throw "wrong result or deadline still armed"
  return ["First reply 7 is in transit.", "The same caller reuses its one deadline slot.",
    "First reply arrives: spent.", "Second reply arrives: admitted.",
    s!"Results {live.state}, active deadlines {s.timers.length}."]

end Examples.ScopedCall
