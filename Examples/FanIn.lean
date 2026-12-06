import RollCall

namespace Examples.FanIn
open RollCall

inductive Gather where
  | start (worker : Pid true)
  | answer (value : Nat)

inductive Work where
  | square (replyTo : Pid false) (value : Nat)
  | finished (replyTo : Pid false) (value : Nat)

structure Job where
  replyTo : Pid false
  value : Nat

/-- The coordinator and worker have different state, mailbox and effect types. -/
abbrev protocol : Protocol Bool where
  State | false => List Nat | true => Unit
  Event | false => Gather | true => Work
  Job | false => Empty | true => Job

-- ANCHOR: conversation
def program : Program protocol
  | false => Behavior.on [] fun e => do
    match e with
    | .start worker =>
      for value in [2, 3] do Turn.ask worker fun self => .square self value
    | .answer value => modify (· ++ [value])
  | true => Behavior.on () fun e => do
    match e with
    | .square replyTo value => Turn.request ⟨replyTo, value⟩
    | .finished replyTo value => Turn.tell replyTo (.answer value)

-- ANCHOR_END: conversation

/-- Hold the first worker until the second answer has actually dispatched. -/
def run : IO (List Nat) := do
  let nine ← IO.Promise.new
  let four ← IO.Promise.new
  let adapter (r : Bool) : protocol.Job r → IO (protocol.Event r) := match r with
    | false => fun impossible => nomatch impossible
    | true => fun j => do
      if j.value == 2 then discard <| IO.wait nine.result?
      return .finished j.replyTo (j.value * j.value)
  let failure (r : Bool) : protocol.Job r → IO.Error → protocol.Event r := match r with
    | false => fun impossible => nomatch impossible
    | true => fun j _ => .finished j.replyTo 0
  let service ← Service.start program adapter failure (workers := 2) (observe := fun o => do
    if let .dispatched false _ (.answer n) := o then
      if n == 9 then nine.resolve () else four.resolve ())
  try
    let some worker ← service.runtime.spawn true | throw (IO.userError "worker already live")
    let some gather ← service.runtime.spawn false | throw (IO.userError "collector already live")
    unless (← service.runtime.send gather (.start worker)) == .admitted do
      throw (IO.userError "collector rejected the start")
    discard <| IO.wait four.result?
    let some values ← service.runtime.state gather | throw (IO.userError "collector stopped")
    unless values == [9, 4] do throw (IO.userError s!"unexpected completion order {values}")
    return values
  finally
    nine.resolve ()
    service.close
end Examples.FanIn
