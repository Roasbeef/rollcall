import RollCall

/-!
# Fan out, transform, and fan in

Run `lake exe demo pipeline`. A source sends 2 to one worker actor and 3 to
another. Each squares its input and forwards it to a sink. The sink should
total 13 whichever answer reaches it first.
-/

namespace Examples.Pipeline
open RollCall

inductive Role where
  | source | worker (lane : Bool) | sink
  deriving DecidableEq, Hashable

structure Start where
  left : Pid (Role.worker false)
  right : Pid (Role.worker true)
  sink : Pid Role.sink

structure Item where
  value : Nat
  sink : Pid Role.sink

/-!
## Give each stage its input type

The source receives addresses in a `Start` message. Each worker receives an
`Item` with a value and a forwarding address. Only the sink receives a bare
number and keeps a running total. In `Event | .worker _ => Item`, the
underscore matches either lane. Both lanes accept the same kind of item.
-/

abbrev protocol : Protocol Role where
  State | .sink => Nat | _ => Unit
  Event | .source => Start | .worker _ => Item | .sink => Nat
  Job _ := Empty  -- Every stage can finish its work inside an actor turn.

-- ANCHOR: stages
def stages : Program protocol
  | .source => Behavior.on () fun start => do
    -- Give both lanes the same sink address so their results meet in one mailbox.
    Turn.tell start.left ⟨2, start.sink⟩
    Turn.tell start.right ⟨3, start.sink⟩
  | .worker _ => Behavior.on () fun item =>
    -- This PID accepts a Nat, so send the square without the routing fields.
    Turn.tell item.sink (item.value * item.value)
  | .sink => Behavior.on 0 fun value =>
    modify fun total => total + value
-- ANCHOR_END: stages

/-!
## Check that a swap preserves the total

Take two actual sink steps and name the resulting total. The theorem covers
any starting total and any two inputs. After `change` exposes the additions,
`omega` proves the arithmetic equality. If the sink overwrote its state with
the last answer, the theorem would fail.
-/

def twoAnswers (total a b : Nat) : Nat :=
  let sink := stages .sink
  -- The inner step handles a. Its first component is the total used to handle b.
  (sink.step (sink.step total a).1 b).1

theorem swap_answers (total a b : Nat) : twoAnswers total a b = twoAnswers total b a := by
  change total + a + b = total + b + a
  -- Both orders add the same three natural numbers. Lean checks the arithmetic.
  omega

/-!
## Wire the three stages on one runtime

Spawning the sink and both workers first gives the source live addresses.
Our one-shot pipeline emits only two numbers, so both fit even if they
reach the sink before its first turn. Observe two committed sink turns before
reading the total. Report a refused stage-to-stage send as an error so the
caller can stop waiting if an item could not enter its mailbox.
Each worker is an actor on the shared scheduler owner.
For simultaneous blocking jobs, see the file pool's `Service.start`.
-/

def run : IO Nat := do
  let arrivals : Std.Channel (Except String Unit) ← Std.Channel.new
  let rt ← Runtime.start stages (capacity := 2) (observe := fun out => do
    match out with
    | .dispatched .sink _ _ => discard <| arrivals.trySend (.ok ())
    -- If an item cannot enter a mailbox, wake the caller with the failed delivery.
    | .sent _ outcome =>
      if outcome != .admitted then
        discard <| arrivals.trySend (.error s!"pipeline delivery {reprStr outcome}")
    | _ => pure ())
  try
    let some sink ← rt.spawn .sink | throw (IO.userError "sink already running")
    let some left ← rt.spawn (.worker false) | throw (IO.userError "left worker already running")
    let some right ← rt.spawn (.worker true) | throw (IO.userError "right worker already running")
    let some source ← rt.spawn .source | throw (IO.userError "source already running")
    unless (← rt.send source ⟨left, right, sink⟩) == .admitted do
      throw (IO.userError "pipeline refused input")
    -- Each successful signal accounts for one sink turn. A failed send exits this wait.
    for _ in [:2] do IO.ofExcept (← arrivals.sync.recv)
    let some total ← rt.state sink | throw (IO.userError "sink retired")
    return total
  finally rt.close

end Examples.Pipeline
