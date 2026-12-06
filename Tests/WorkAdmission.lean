import Examples.Peer

namespace Tests.WorkAdmission
open RollCall Examples.Peer

private def check (ok : Bool) (msg : String) : IO Unit :=
  unless ok do throw (IO.userError msg)

/-- Drive a worker completion into a full mailbox, then retry it and try a duplicate. -/
private def mailboxRetry : IO Unit := do
  let initial : World peers := { capacity := 1, workLimit := some 1 }
  let (w, some a) := initial.spawn 0 | throw (IO.userError "spawn")
  let (w, _) := w.send a (.batch 7 40 (some 5))
  let (s, _) := ({ world := w } : Simulation peers).dispatch
  check (s.jobs.length == 1 && s.timers.length == 1 && s.world.outstanding == 1)
    "timer charged a worker slot"
  let t : Ticket (0 : Nat) := ⟨a, 0⟩
  let reply := Event.validated ⟨0, 7⟩ 40
  let (w, _) := s.world.send a (.batch 8 80)
  let (s, d) ← IO.ofExcept ({ s with world := w }.release t reply)
  check (d == .full && s.jobs.length == 1 && s.world.outstanding == 1)
    "mailbox pressure returned a slot early"
  let (s, out) := s.dispatch
  check (out.any (fun o => o matches .jobFull ..) && s.jobs.length == 1)
    "second job entered a saturated pool"
  let some cell := s.world.inspect a | throw (IO.userError "actor retired")
  check (cell.nextTicket == 2 && cell.pending.size == 2) "refusal allocated a ticket"
  let (s, d) ← IO.ofExcept (s.release t reply)
  check (d == .admitted && s.jobs.isEmpty && s.world.outstanding == 0) "slot lost after retry"
  let (s, _) := s.dispatch
  let (w, _) := s.world.send a (.batch 9 90)
  let (s, _) := { s with world := w : Simulation peers }.dispatch
  let (w, duplicate) := s.world.finishJob t reply
  check (duplicate == .spent && w.outstanding == 1) "duplicate freed another job's slot"
  let (s, _) ← IO.ofExcept (({ s with world := w }).advance 5 |>.fire 0)
  check (s.world.outstanding == 1) "firing a timer released a worker reservation"
  -- A zero-sized service may still run ordinary turns and issue timers.
  let empty : World peers := { workLimit := some 0 }
  let (w, some a) := empty.spawn 0 | throw (IO.userError "zero-limit spawn")
  let (w, _) := w.send a (.batch 7 40 (some 5))
  let (s, out) := ({ world := w } : Simulation peers).dispatch
  check (s.jobs.isEmpty && s.timers.length == 1 && out.any (fun o => o matches .jobFull ..))
    "zero limit accepted a job or suppressed a timer"

/-- One worker is blocked on a promise and a second job is queued behind it.
Crash the blocked job's owner while both slots are held. Replay the same run from its frames. -/
private def restart : IO Unit := do
  let started ← IO.Promise.new
  let resume ← IO.Promise.new
  let refused ← IO.Promise.new
  let failed ← IO.Promise.new
  let recovered ← IO.Promise.new
  let frames ← IO.mkRef (#[] : Array (Frame protocol))
  let outputs ← IO.mkRef (#[] : Array String)
  let calls ← IO.mkRef (#[] : Array Nat)
  let s ← Service.start peers (workers := 1)
    (run := fun _ j => do
      calls.modify (·.push j.attempt.request)
      if j.attempt.request == 10 then
        started.resolve ()
        discard <| IO.wait resume.result?
      if j.attempt.request == 11 then throw (IO.userError "failed validation")
      return .validated j.attempt j.height)
    (onError := fun _ j _ => .timeout j.attempt)
    (admission := .bounded 2 fun _ pid j => refused.resolve (pid.generation, j.attempt.request))
    (record := fun f => frames.modify (·.push f))
    (observe := fun o => do
      outputs.modify (·.push (observe o))
      match o with
      | .dispatched _ _ (.timeout _) => failed.resolve ()
      | .dispatched _ _ (.validated ..) => recovered.resolve ()
      | _ => pure ())
  try
    let rt := s.runtime
    let some a ← rt.spawn 0 true | throw (IO.userError "spawn A")
    let some other ← rt.spawn 1 | throw (IO.userError "spawn other producer")
    check ((← rt.send a (.batch 10 40)) == .admitted) "first batch"
    discard <| IO.wait started.result?
    check ((← rt.send other (.batch 11 50)) == .admitted) "queued batch"
    let some b ← rt.crash a | throw (IO.userError "restart")
    check ((← rt.send b (.batch 12 80)) == .admitted) "replacement batch"
    check ((← IO.wait refused.result?) == some (b.generation, 12)) "wrong refused request"
    check ((← rt.read (·.outstanding)) == 2 && (← calls.get) == #[10])
      "queued or retired-owner work escaped admission"
    check ((← rt.complete ⟨a, 0⟩ (.validated ⟨0, 10⟩ 40)) == .stale) "old PID became live"
    check ((← rt.read (·.outstanding)) == 2) "an external completion returned a worker's credit"
    resume.resolve ()
    discard <| IO.wait failed.result?
    check ((← rt.read (·.outstanding)) == 0) "stale completion or IO error leaked a slot"
    check ((← rt.send b (.batch 12 80)) == .admitted) "retry batch"
    discard <| IO.wait recovered.result?
    check ((← calls.get) == #[10, 11, 12]) "refused work ran or retry ran twice"
    let initial : World peers := { scope := a.scope, workLimit := some 2 }
    let (final, replayed) ← IO.ofExcept (replayFrames initial (← frames.get))
    check (final.outstanding == 0 && (final.inspect b).any (·.state.cursor == 80) &&
      replayed.map observe == (← outputs.get)) "bounded service replay diverged"
  finally
    resume.resolve ()
    s.close

private def shutdown : IO Unit := do
  let started ← IO.Promise.new
  let resume ← IO.Promise.new
  let full ← IO.Promise.new
  let s ← Service.start peers (workers := 1)
    (admission := .bounded 1 fun _ _ _ => full.resolve ())
    (run := fun _ j => do
      started.resolve ()
      discard <| IO.wait resume.result?
      return .validated j.attempt j.height)
    (onError := fun _ j _ => .timeout j.attempt)
  try
    let some a ← s.runtime.spawn 0 | throw (IO.userError "shutdown spawn")
    let some down ← s.runtime.watch a | throw (IO.userError "shutdown watch")
    discard <| s.runtime.send a (.batch 1 10)
    discard <| IO.wait started.result?
    discard <| s.runtime.send a (.batch 2 20)
    discard <| IO.wait full.result?
    let closing ← IO.asTask (prio := .dedicated) s.close
    -- Shutdown resolves this watch while the adapter still holds the only slot.
    check (← IO.wait down).isNone "owner could not close while saturated"
    let late ← (s.runtime.send a (.batch 3 30)).toBaseIO
    check (late matches .error _) "closed service accepted a batch"
    resume.resolve ()
    IO.ofExcept (← IO.wait closing)
  finally
    resume.resolve ()
    s.close

def run : IO Unit := do
  mailboxRetry
  restart
  shutdown
  IO.println "PASS global work limit, refusal, mailbox retry, stale and duplicate completions, replay and shutdown"

end Tests.WorkAdmission
