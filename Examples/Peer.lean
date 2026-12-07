import RollCall

/-!
# Validate a batch while a peer can disconnect

A peer receives a batch at height 40. While a worker checks it, the connection
may close or the request may time out. Run `lake exe demo reconnect` and
`lake exe demo deadline` to exercise both races. This module defines the
handler they share. It can run in memory or behind a real TCP socket.
-/

namespace Examples.Peer
open RollCall

/-!
## Distinguish two uses of request 7

`request` comes from the client, which may reuse it. The peer allocates its
own attempt number for each batch. `pending : Option Attempt` is either
`none` or `some a`. Only a result matching that pending attempt can advance
the cursor (the greatest height the peer has accepted).
-/

structure Attempt where
  number : Nat  -- The peer allocates a fresh attempt number for each batch.
  request : Nat  -- The caller can reuse this request number after a timeout.
  deriving Repr, DecidableEq, Inhabited

structure State where
  cursor : Nat := 0
  commits : Nat := 0
  nextAttempt : Nat := 0
  pending : Option Attempt := none
  deriving Repr, DecidableEq, Inhabited

/-!
## Send the attempt along on both return paths

A batch can start a validation and arm a timer. Each carries a copy of the
attempt so its eventual event can name the work it belongs to. A deadline of
`none` leaves the timer unarmed. All peers use the same message shapes, with
a natural number identifying each peer role.
-/

inductive Event where
  | batch (request height : Nat) (deadline : Option Nat := none)
  | validated (attempt : Attempt) (height : Nat)
  | timeout (attempt : Attempt)
  | refused (attempts : List Attempt)
  deriving Repr, DecidableEq, Inhabited

structure Validation where
  attempt : Attempt
  height : Nat
  deriving Repr, Inhabited

/-- The scheduler returns one event containing all validations refused in this turn. -/
def refusal (_ : Nat) (jobs : List Validation) : Event := .refused (jobs.map (·.attempt))

abbrev protocol : Protocol Nat := ⟨fun _ => State, fun _ => Event, fun _ => Validation⟩

/-!
## Commit whichever matching event arrives first

`get` reads the current state inside a pure turn. `set { s with … }` replaces
the listed fields and preserves the rest. A batch sets `pending` before it
requests work. A matching validation increments `commits` and clears
`pending`. A matching timeout clears it too, so a later validation for that
attempt leaves the cursor alone.
-/

def peers : Program protocol := fun r => Behavior.on (r := r) {} fun e => do
  let s ← get
  match e with
  | .batch request height deadline =>
    -- Copy this attempt into both the worker job and its optional timeout.
    let a := { number := s.nextAttempt, request }
    set { s with pending := some a, nextAttempt := s.nextAttempt + 1 }
    Turn.emit (.request ⟨a, height⟩)
    if let some ms := deadline then Turn.emit (.after ms (.timeout a))
  | .validated a height =>
    -- A newer batch may have replaced this attempt while its worker was busy.
    if s.pending == some a then
      set { s with cursor := max s.cursor height, commits := s.commits + 1, pending := none }
  | .timeout a =>
    -- An old timer can also arrive late. Only its own pending attempt may expire.
    if s.pending == some a then set { s with pending := none }

  | .refused attempts =>
    -- A delayed refusal for an older batch cannot clear the current attempt.
    if s.pending.any (fun a => attempts.contains a) then set { s with pending := none }

/-!
## Inspect what survived a restart

To check a stale completion, take a snapshot of the replacement before and
after releasing the old result. Compare its state, queued events and outstanding
ticket serials. Sort the serials because iteration order in a hash set has no
meaning here. `observe` also gives the simulator and the TCP demo a common
vocabulary for comparing the sequence of outputs.
-/

structure View where
  state : State
  mailbox : List Event
  tickets : List Nat
  deriving Repr, DecidableEq

def view (w : World peers) (pid : Pid (0 : Nat)) : Option View := do
  let c ← w.inspect pid  -- In an Option block, a retired PID makes the whole view return none.
  -- Sort ticket serials so two snapshots can be compared regardless of hash-set order.
  return ⟨c.state, c.mailbox.toArray.toList, c.pending.toList.mergeSort⟩

def observe : Output protocol → String
  | .dispatched r pid e => s!"dispatch {r}/{pid.generation} {reprStr e}"
  | .turnRejected r pid e limit => s!"turn rejected {r}/{pid.generation} {reprStr e} command limit={limit}"
  | .job r t j => s!"job {r}/{t.owner.generation}/{t.serial} request={j.attempt.request}"
  | .jobFull r pid j => s!"pool full {r}/{pid.generation} request={j.attempt.request}"
  | .timerFull r pid key => s!"timer full {r}/{pid.generation} key={key}"
  | .timerCancelled r pid key status => s!"cancel timer {r}/{pid.generation} key={key} {reprStr status}"
  | .timer r t ms _ => s!"timer {r}/{t.owner.generation}/{t.serial} +{ms}ms"
  | .checked _ dst d ack => s!"checked {dst.role}/{dst.pid.generation} {reprStr d} feedback={reprStr ack}"
  | .sent addr d => s!"send {addr.role}/{addr.pid.generation} {reprStr d}"
  | .retired a => s!"retired {a.role}/{a.pid.generation}"
  | .monitored a b key live => s!"monitor {a.role}/{a.pid.generation} -> {b.role}/{b.pid.generation} key={key} live={live}"
  | .down d => s!"down {d.role}/{d.pid.generation} watcher={d.watcher}"
end Examples.Peer
