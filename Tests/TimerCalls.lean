import RollCall.Runtime
import Examples.ScopedCall

namespace Tests.TimerCalls
open RollCall Examples.ScopedCall

private def check (cond : Bool) (reason : String) : IO Unit :=
  unless cond do throw (IO.userError reason)

private def enqueue (s : Simulation actors) {r : Bool} (pid : Pid r) (e : protocol.Event r) :
    IO (Simulation actors) := do
  let (w, d) := s.world.send pid e
  check (d == .admitted) "fixture send refused"
  return s.withWorld w

private def capAndCancellation : IO Unit := do
  let w : World actors := { timerLimit := 1 }
  let (w, some caller) := w.spawn false | throw (IO.userError "spawn caller")
  let (w, some worker) := w.spawn true | throw (IO.userError "spawn worker")
  let s : Simulation actors := { world := w }
  let s ← enqueue s caller .scheduleThree
  let (s, out) := s.dispatch
  check (s.timers.length == 1 && (out.filter (fun o => o matches .timerFull ..)).length == 2)
    "unkeyed timers bypassed cap"
  let s ← enqueue s caller (.begin worker 50)
  let (s, refused) := s.dispatch
  check (refused.any (fun o => o matches .timerFull ..) &&
    (s.world.inspect worker).any (·.size == 0)) "cap refusal sent an RPC"
  let (s, d) ← IO.ofExcept ((s.advance 10).fire 0)
  check (d == .admitted && s.timers.isEmpty) "fired timer kept its reservation"
  let (s, _) := s.dispatch
  let s ← enqueue s caller (.begin worker 50)
  let (s, _) := s.dispatch
  let (s, _) := s.dispatch
  let some (some first) := (s.world.inspect worker).map (·.state) | throw (IO.userError "first ref")
  let delayed ← enqueue s worker (.finish 9)
  let (delayed, _) := delayed.emitTurn
  let delayed ← enqueue delayed caller (.begin worker 50)
  let (delayed, _) := delayed.emitTurn
  let (delayed, receipt) ← IO.ofExcept (delayed.deliver ⟨true, worker⟩ ⟨false, caller⟩)
  check (receipt.any (fun o => o matches .sent _ .spent) &&
    (delayed.world.inspect caller).any (·.size == 0))
    "in-flight reply bypassed replacement on arrival"
  let s ← enqueue s caller (.begin worker 50)
  let (s, _) := s.dispatch
  let (s, _) := s.dispatch
  let some (some second) := (s.world.inspect worker).map (·.state) | throw (IO.userError "second ref")
  check (s.timers.length == 1 && first.ticket.serial != second.ticket.serial) "replacement leaked a slot"
  check ((s.world.complete (r := false) first.ticket (.answer 1)).2 == .spent) "superseded reply reached caller"
  check ((s.world.cancelTimer first.ticket).2 == .absent) "late cancellation touched new timer"
  let (cancelled, disposition) := s.world.cancelTimer second.ticket
  check (disposition == .cancelled && (cancelled.complete (r := false) second.ticket .timeout).2 == .spent &&
    (cancelled.complete (r := false) second.ticket (.answer 2)).2 == .spent) "cancel did not invalidate both paths"
  let queued ← enqueue s caller .cancel
  let (keyCancelled, outputs) := queued.dispatch
  check (keyCancelled.timers.isEmpty && outputs.any (fun o => o matches .timerCancelled _ _ _ .cancelled) &&
    (keyCancelled.world.complete (r := false) second.ticket (.answer 2)).2 == .spent)
    "actor cancellation left its timer active"
  let (timedOut, d) ← IO.ofExcept ((s.advance 50).fire 0)
  check (d == .admitted && (timedOut.world.complete (r := false) second.ticket (.answer 2)).2 == .spent)
    "late reply after timeout was accepted"
  let s ← enqueue s worker (.finish 42)
  let (s, _) := s.dispatch
  check (s.timers.isEmpty && (s.world.complete (r := false) second.ticket .timeout).2 == .spent)
    "RPC reply failed to disarm its deadline"
  let (s, _) := s.dispatch
  check ((s.world.inspect caller).any (·.state == [42, 0])) "actor did not handle reply"
  let s ← enqueue s caller (.begin worker 50)
  let (s, _) := s.dispatch
  let (s, _) := s.dispatch
  let some (some third) := (s.world.inspect worker).map (·.state) | throw (IO.userError "third ref")
  let (w, _) := s.world.stop caller
  let (w, some next) := w.spawn false | throw (IO.userError "respawn caller")
  check ((s.withWorld w).timers.isEmpty && (w.complete (r := false) third.ticket (.answer 3)).2 == .stale &&
    (w.inspect next).any (·.size == 0)) "retirement leaked alarm or delivered an old reply"

private def nativeReplace : IO Unit := do
  let fired ← IO.Promise.new
  let count ← IO.mkRef 0
  let rt ← Runtime.start actors (timerLimit := 1) (record := fun f => do
    if let .complete .. := f.input then count.modify (· + 1)) (observe := fun o => do
    if let .dispatched false _ (.answer 2) := o then fired.resolve ())
  try
    let some pid ← rt.spawn false | throw (IO.userError "native spawn")
    check ((← rt.send pid .resetAlarm) == .admitted) "native input"
    discard <| IO.wait fired.result?
    check ((← rt.state pid) == some [2] && (← count.get) == 1)
      "native agenda retained or delivered a superseded zero-delay timer"
  finally rt.close

private def nativeCall : IO Unit := do
  let received : Std.CloseableChannel (CallRef false) ← Std.CloseableChannel.new
  let answered ← IO.Promise.new
  let rt ← Runtime.start actors (timerLimit := 1) (observe := fun o => do
    match o with
    | .dispatched true _ (.request ref) => discard <| received.trySend ref
    | .dispatched false _ (.answer 42) => answered.resolve ()
    | _ => pure ())
  try
    let some caller ← rt.spawn false | throw (IO.userError "native caller spawn")
    let some worker ← rt.spawn true | throw (IO.userError "native worker spawn")
    check ((← rt.send caller (.begin worker 120000)) == .admitted) "native first attempt"
    let some first ← received.sync.recv | throw (IO.userError "native first request")
    check ((← rt.send caller (.begin worker 120000)) == .admitted) "native second attempt"
    let some second ← received.sync.recv | throw (IO.userError "native second request")
    check ((← rt.reply first (.answer 7)) == .spent && (← rt.cancelCall first) == .absent)
      "native replacement kept its earlier reference"
    check ((← rt.send worker (.finish 42)) == .admitted) "native reply"
    discard <| IO.wait answered.result?
    check ((← rt.state caller) == some [42] && (← rt.cancelCall second) == .absent)
      "native actor reply did not win its deadline"
  finally rt.close

def run : IO Unit := do
  capAndCancellation
  nativeReplace
  nativeCall
  IO.println "PASS bounded anonymous/keyed timers, replacement, scoped RPC winners, cancellation, restart"

end Tests.TimerCalls
