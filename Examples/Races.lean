import Examples.Trace
namespace Examples.Races
open RollCall Peer Trace

private def demand (ok : Bool) (msg : String) : Except String Unit :=
  unless ok do throw msg

/-- Fill B's mailbox before releasing its validation. Drain one place and retry the same ticket. -/
def backpressure : Except String (List String) := do
  let prefixSteps : List Action := [.spawn, .batch 0 7 40 none, .turn, .batch 0 8 50 none,
    .batch 0 9 60 none, .release 0 0]
  let full ← timeline prefixSteps
  demand (full.log.getLast? == some "release 0/0 RollCall.Delivery.full") "expected full"
  demand (full.sim.jobs.length == 1) "adapter lost result on full"
  let retried ← replay full apply [.turn, .release 0 0]
  demand (retried.log.getLast? == some "release 0/0 RollCall.Delivery.admitted") "retry failed"
  let (unchanged, duplicate) := retried.sim.world.complete (r := 0) ⟨⟨0, 0⟩, 0⟩
    (.validated ⟨0, 7⟩ 40)
  demand (duplicate == .spent && view unchanged ⟨0, 0⟩ == view retried.sim.world ⟨0, 0⟩)
    "duplicate accepted"
  return retried.log ++ ["retry consumed ticket; duplicate spent"]

/-- An old validation arrives after a timeout and reuse of request 7 in the same incarnation. -/
def deadline : Except String (List String) := do
  let m ← timeline [.spawn, .batch 0 7 40 (some 5), .turn, .tick 5, .fire 0, .turn,
    .batch 0 7 80 none, .turn, .release 0 0, .turn]
  let some midway := view m.sim.world ⟨0, 0⟩ | throw "peer retired"
  demand (midway.state.commits == 0 && midway.state.pending == some ⟨1, 7⟩)
    "timed-out attempt advanced the retry"
  let done ← replay m apply [.release 0 2, .turn]
  let some final := view done.sim.world ⟨0, 0⟩ | throw "peer retired"
  demand (final.state.cursor == 80 && final.state.commits == 1) "retry did not commit"
  return done.log

def reconnect : Except String (List String) := do
  let m ← timeline Trace.reconnect
  let some b := view m.sim.world ⟨1, 0⟩ | throw "missing replacement"
  demand (b.state.cursor == 80 && b.state.commits == 1 && b.tickets.isEmpty) "positive control failed"
  demand (m.log.count "down 0/0 watcher=41" == 1) "down count"
  return m.log ++ ["replacement cursor=80 commits=1 pendingTickets=0"]

end Examples.Races
