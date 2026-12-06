import RollCall

/-!
# Gather replies that finish out of order

Run `lake exe demo fan-in`. The coordinator sends 2 then 3 to be squared,
yet always prints `completion order [9, 4]`. Follow the reply address through
the protocol, then look for what makes that order repeatable.
-/

namespace Examples.FanIn
open RollCall

/-!
## Give each side its own mailbox

We use `Bool` for two roles. A coordinator (`false`) receives `Gather`
messages. A worker actor (`true`) receives `Work` messages. A `Pid false`
inside a job tells the worker where to send an answer. The protocol's three
fields match on the role to select a type. For example, only the worker can
describe an external job because the coordinator's job type is `Empty`.
-/

inductive Gather where
  | start (worker : Pid true)
  | answer (value : Nat)

inductive Work where
  | square (replyTo : Pid false) (value : Nat)
  | finished (replyTo : Pid false) (value : Nat)

structure Job where
  replyTo : Pid false  -- Keep the coordinator's original address with the job.
  value : Nat

/-- The coordinator and worker have different state, mailbox and effect types. -/
abbrev protocol : Protocol Bool where
  State | false => List Nat | true => Unit
  Event | false => Gather | true => Work
  Job | false => Empty | true => Job

/-!
## Follow the number 3

`Turn.ask` gives the message builder the coordinator's current PID as `self`.
The worker receives `.square self 3` and requests a job. When its adapter
returns `.finished`, the worker sends `.answer 9` to that captured PID.
`modify (· ++ [value])` appends to the list. The dot stands for the current list.
-/

-- ANCHOR: conversation
def program : Program protocol
  | false => Behavior.on [] fun e => do
    match e with
    | .start worker =>
      -- Roll Call supplies the coordinator's PID as self for each outgoing request.
      for value in [2, 3] do Turn.ask worker fun self => .square self value
    | .answer value => modify (· ++ [value])
  | true => Behavior.on () fun e => do
    match e with
    | .square replyTo value => Turn.request ⟨replyTo, value⟩
    -- The adapter has returned to the worker. Forward its answer to the waiting coordinator.
    | .finished replyTo value => Turn.tell replyTo (.answer value)

-- ANCHOR_END: conversation

/-!
## Arrange a reproducible race

The worker actor handles one message at a time. Two *adapter workers* can run
its jobs concurrently. An `IO.Promise` lets one participant signal another.
The job for 2 waits until the coordinator has handled 9. The caller then waits
until it has handled 4 before reading the list. These waits tie the ordering
to actual events on any machine. With just one adapter worker the first job
would occupy the only worker while waiting for the second.
-/

def run : IO (List Nat) := do
  let nine ← IO.Promise.new
  let four ← IO.Promise.new
  let adapter (r : Bool) : protocol.Job r → IO (protocol.Event r) := match r with
    -- There is no constructor for Empty. Lean can close this case with nomatch.
    | false => fun impossible => nomatch impossible
    | true => fun j => do
      -- Hold the square of 2 until the coordinator has handled the square of 3.
      if j.value == 2 then discard <| IO.wait nine.result?
      return .finished j.replyTo (j.value * j.value)
  let failure (r : Bool) : protocol.Job r → IO.Error → protocol.Event r := match r with
    | false => fun impossible => nomatch impossible
    | true => fun j _ => .finished j.replyTo 0
  let service ← Service.start program adapter failure (workers := 2) (observe := fun o => do
    -- These signals track replies actually appended to the coordinator's list.
    if let .dispatched false _ (.answer n) := o then
      if n == 9 then nine.resolve () else four.resolve ())
  try
    let some worker ← service.runtime.spawn true | throw (IO.userError "worker already live")
    let some gather ← service.runtime.spawn false | throw (IO.userError "collector already live")
    unless (← service.runtime.send gather (.start worker)) == .admitted do
      throw (IO.userError "collector rejected the start")
    -- The signal for 4 comes last, so both entries are available to read.
    discard <| IO.wait four.result?
    let some values ← service.runtime.state gather | throw (IO.userError "collector stopped")
    unless values == [9, 4] do throw (IO.userError s!"unexpected completion order {values}")
    return values
  finally
    -- Also release a blocked adapter if setup failed before 9 could be delivered.
    nine.resolve ()
    service.close
end Examples.FanIn
