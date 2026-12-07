import RollCall.Runtime
import Examples.CommandLimit

namespace Tests.CommandLimit
open RollCall

open Examples.CommandLimit (actors protocol)

private def check (condition : Bool) (reason : String) : IO Unit :=
  unless condition do throw (IO.userError reason)

private def model : IO Unit := do
  let initial : World actors := { commandLimit := 2, workLimit := some 2 }
  let (w, some sender) := initial.spawn false | throw (IO.userError "sender spawn")
  let (w, some peer) := w.spawn true | throw (IO.userError "peer spawn")
  let (w, _) := w.send sender (.burst peer)
  let (w, _) := w.send sender .increment
  -- One extra command rejects even the first job and timer. The next FIFO event survives.
  for (refused, outputs) in [w.emitTurn, w.dispatch] do
    check (outputs matches [.turnRejected false _ (.burst _) 2]) "missing typed quota refusal"
    check ((refused.inspect sender).any (fun c => c.state == 0 && c.size == 1 &&
      c.nextTicket == 0 && c.pending.isEmpty && c.readIndex == 1)) "refusal changed issuer or lost next input"
    check (refused.outstanding == 0 && refused.inFlight.isEmpty &&
      (refused.inspect peer).any (·.size == 0)) "partial commands escaped"
    let (next, _) := refused.emitTurn
    check ((next.inspect sender).any (·.state == 1)) "rejected turn starved its successor"
  -- An exact fit commits the entire list. Delayed delivery leaves the last tell in transit.
  let roomy := { w with commandLimit := 3 }
  let (accepted, outputs) := roomy.emitTurn
  check (outputs matches [.dispatched false _ (.burst _), .job false _ (), .timer false _ _ _])
    "exactly-at-limit commands did not publish in order"
  check (accepted.outstanding == 1 && accepted.inFlight.length == 1 &&
    (accepted.inspect sender).any (·.state == 100)) "exactly-at-limit turn failed to commit"
  -- A zero quota permits handlers that only change actor state.
  let zero := { w with commandLimit := 0 }
  let (zero, refused) := zero.dispatch
  let (zero, accepted) := zero.dispatch
  check ((refused matches [.turnRejected false _ _ 0]) &&
    (accepted matches [.dispatched false _ .increment]) && (zero.inspect sender).any (·.state == 1))
    "zero quota changed boundary behavior"

private def native : IO Unit := do
  let recorded ← IO.mkRef (#[] : Array (Frame protocol))
  let rejected ← IO.mkRef false
  let rt ← Runtime.start actors (commandLimit := 2) (record := fun f => recorded.modify (·.push f))
    (observe := fun o => if o matches .turnRejected false _ (.burst _) 2 then rejected.set true else pure ())
  try
    let some sender ← rt.spawn false | throw (IO.userError "native sender spawn")
    let some peer ← rt.spawn true | throw (IO.userError "native peer spawn")
    check ((← rt.send sender (.burst peer)) == .admitted) "native ingress refused burst"
    check ((← rt.state sender) == some 0) "native overflow committed local state"
    rt.flushObservers
    check (← rejected.get) "observer missed quota refusal"
    let frames ← recorded.get
    let initial : World actors := { scope := sender.scope, commandLimit := 2 }
    let (replayed, _) ← IO.ofExcept (replayFrames initial frames)
    check ((replayed.inspect sender).any (·.state == 0)) "quota refusal failed to replay"
    check (replayFrames { initial with commandLimit := 3 } frames matches .error _)
      "replay accepted a committed turn for a rejected turn"
  finally rt.close

def run : IO Unit := do
  model
  native
  IO.println "PASS command quota, whole-turn rollback, exact fit, zero limit and native replay"

end Tests.CommandLimit
