import Examples.Trace

/-!
# Test three ways a completion can arrive late

Run `lake exe demo backpressure`, `lake exe demo deadline`, and
`lake exe demo reconnect`. Each run controls a different reason for delay.
`timeline` starts from an empty simulator. `replay` can continue from the
world returned by an earlier step, so we can inspect the race partway through.
-/

namespace Examples.Races
open RollCall Peer Trace

private def demand (ok : Bool) (msg : String) : Except String Unit :=
  unless ok do throw msg

/-!
## The worker has a result and the mailbox is full

Dispatch the first batch to create a job, then fill both mailbox slots with
more batches. Releasing the result must report `full` and leave the job held.
Free one slot with a turn and retry the same ticket. A third delivery attempt
now reports `spent`. `demand` turns each prediction into an executable check.
-/

def backpressure : Except String (List String) := do
  let prefixSteps : List Action := [.spawn, .batch 0 7 40 none, .turn, .batch 0 8 50 none,
    .batch 0 9 60 none, .release 0 0]
  -- The first turn issued a job. The next two batches occupy both mailbox slots.
  let full ← timeline prefixSteps
  demand (full.log.getLast? == some "release 0/0 RollCall.Delivery.full") "expected full"
  demand (full.sim.jobs.length == 1) "adapter lost result on full"
  -- One turn frees a slot. Retry the result held for ticket 0/0.
  let retried ← replay full apply [.turn, .release 0 0]
  demand (retried.log.getLast? == some "release 0/0 RollCall.Delivery.admitted") "retry failed"
  -- Bypass the simulated worker to try delivering an already consumed ticket again.
  let (unchanged, duplicate) := retried.sim.world.complete (r := 0) ⟨⟨0, 0⟩, 0⟩
    (.validated ⟨0, 7⟩ 40)  -- Resubmit the first job's attempt and height.
  demand (duplicate == .spent && view unchanged ⟨0, 0⟩ == view retried.sim.world ⟨0, 0⟩)
    "duplicate accepted"
  return retried.log ++ ["retry consumed ticket; duplicate spent"]

/-!
## The timeout wins but the peer stays alive

Advance the virtual clock by five milliseconds, fire the timer, then dispatch
its event. The retry reuses request 7 with a fresh attempt. The first job
had serial 0 and its timer had serial 1, so the retry's job has serial 2.
Only its result may advance the cursor to 80.
-/

def deadline : Except String (List String) := do
  let m ← timeline [.spawn, .batch 0 7 40 (some 5), .turn, .tick 5, .fire 0, .turn,
    .batch 0 7 80 none, .turn, .release 0 0, .turn]
  -- The old validation has dispatched. The second attempt must still be waiting.
  let some midway := view m.sim.world ⟨0, 0⟩ | throw "peer retired"
  demand (midway.state.commits == 0 && midway.state.pending == some ⟨1, 7⟩)
    "timed-out attempt advanced the retry"
  -- Serial 1 belonged to the timer, so the second validation uses serial 2.
  let done ← replay m apply [.release 0 2, .turn]
  let some final := view done.sim.world ⟨0, 0⟩ | throw "peer retired"
  demand (final.state.cursor == 80 && final.state.commits == 1) "retry did not commit"
  return done.log

/-!
## Deliver the two results in either order

At virtual time 5 the timer is due and the validation job is still held.
The mailbox has room for both events. Release the validation first, then
try the same history with the timer first. Only their delivery order changes.
-/

-- ANCHOR: deadlineCursor
def deadlineCursor (order : List Action) : Except String Nat := do
  let start : List Action := [.spawn, .batch 0 7 40 (some 5), .turn, .tick 5]
  -- Both results are ready. Admit them in the supplied order, then handle both.
  let m ← timeline (start ++ order ++ [.turn, .turn])
  let some pid := m.sim.world.lookup 0 | throw "peer is absent"
  let some cell := m.sim.world.inspect pid | throw "peer retired"
  return cell.state.cursor

#guard (deadlineCursor [.release 0 0, .fire 0]).toOption == some 40
#guard (deadlineCursor [.fire 0, .release 0 0]).toOption == some 0
-- ANCHOR_END: deadlineCursor

/-!
## The peer itself is replaced

Here the old result belongs to a retired generation. The scheduler checks
that address before the replacement's handler can run. Look for two pieces
of evidence in the log and final view. The old watch fires once, and the new
peer commits its own validation once.
-/

def reconnect : Except String (List String) := do
  let m ← timeline Trace.reconnect
  -- Inspect generation 1. Dropping both completions would leave its cursor at zero.
  let some b := view m.sim.world ⟨1, 0⟩ | throw "missing replacement"
  demand (b.state.cursor == 80 && b.state.commits == 1 && b.tickets.isEmpty) "positive control failed"
  demand (m.log.count "down 0/0 watcher=41" == 1) "down count"
  return m.log ++ ["replacement cursor=80 commits=1 pendingTickets=0"]

end Examples.Races
