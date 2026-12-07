import Examples.Peer
import Examples.WorkerPool

namespace Tests.WorkAdmission
open RollCall Examples.Peer

private def check (ok : Bool) (msg : String) : IO Unit :=
  unless ok do throw (IO.userError msg)

/-- An ordinary event fills the mailbox before the worker finishes. Its reserved result still
enters once, behind that event. Keep the return reservation until dispatch consumes the result. -/
private def reservedFIFO : IO Unit := do
  let initial : World peers := { capacity := 1, workLimit := some 1, onRefused := some refusal }
  let (w, some a) := initial.spawn 0 | throw (IO.userError "spawn")
  let (w, _) := w.send a (.batch 7 40 (some 5))
  let (s, _) := ({ world := w } : Simulation peers).dispatch
  check (s.jobs.length == 1 && s.timers.length == 1 && s.world.outstanding == 1)
    "timer charged a worker slot"
  let t : Ticket (0 : Nat) := ⟨a, 0⟩
  let reply := Event.validated ⟨0, 7⟩ 40
  let (w, delivery) := s.world.send a (.batch 8 80)
  check (delivery == .admitted && (w.send a (.batch 9 90)).2 == .full) "ordinary queue not full"
  let (s, d) ← IO.ofExcept ({ s with world := w }.release t reply)
  check (d == .admitted && s.jobs.isEmpty && s.world.outstanding == 0) "finished worker retried"
  let some c := s.world.inspect a | throw (IO.userError "retired collector")
  check (c.mailbox.toArray.toList == [.batch 8 80, reply] && c.replyPositions.size == 1)
    "reserved result overtook ordinary mail or lost its reservation"
  let (s, out) := s.dispatch
  check (out.any (fun o => o matches .jobFull ..) && s.jobs.isEmpty)
    "a completed result waiting for dispatch lost its return space"
  let some c := s.world.inspect a | throw (IO.userError "retired collector")
  check (c.nextTicket == 2 && c.pending.size == 1 &&
    c.mailbox.toArray.toList == [reply, .refused [⟨1, 8⟩]]) "refusal lost or reordered"
  let (s, _) := s.dispatch  -- Dispatch of the returned worker event frees the return position.
  let (s, _) := s.dispatch  -- The actor clears the rejected attempt in its own turn.
  let some c := s.world.inspect a | throw (IO.userError "retired collector")
  check (c.state.pending.isNone && c.replyPositions.isEmpty) "refusal or completion not settled"
  let (w, _) := s.world.send a (.batch 9 90)
  let (s, _) := ({ s with world := w } : Simulation peers).dispatch
  let (w, duplicate) := s.world.finishJob t reply
  check (duplicate == .spent && w.outstanding == 1) "duplicate freed another job's slot"
  let (s, _) ← IO.ofExcept (({ s with world := w }).advance 5 |>.fire 0)
  check (s.world.outstanding == 1) "firing a timer released a worker reservation"
  -- A zero-sized service may still run ordinary turns and issue timers.
  let empty : World peers := { workLimit := some 0, onRefused := some refusal }
  let (w, some a) := empty.spawn 0 | throw (IO.userError "zero-limit spawn")
  let (w, _) := w.send a (.batch 7 40 (some 5))
  let (s, out) := ({ world := w } : Simulation peers).dispatch
  check (s.jobs.isEmpty && s.timers.length == 1 && out.any (fun o => o matches .jobFull ..))
    "zero limit accepted a job or suppressed a timer"
  let (s, out) := s.dispatch
  check (out.any (fun o => o matches .dispatched _ _ (.refused [_])) &&
    (s.world.inspect a).any (·.state.pending.isNone)) "zero-limit refusal never reached the actor"

/-- Multiple refusals in a single scanner turn produce one actor event, in submission order. -/
private def batchedRefusal : IO Unit := do
  let initial : World Examples.WorkerPool.collector := {
    workLimit := some 1, onRefused := some fun _ paths => .refused paths }
  let (w, some pid) := initial.spawn () | throw (IO.userError "scanner spawn")
  let (w, _) := w.send pid (.scan ["start", "retry-b", "retry-a", "retry-b"])
  let (w, out) := w.dispatch
  let some c := w.inspect pid | throw (IO.userError "scanner missing")
  let [.refused paths] := c.mailbox.toArray.toList | throw (IO.userError "expected one refusal")
  check (w.outstanding == 1 && c.nextTicket == 1 && paths.map (·.toString) == ["retry-b", "retry-a", "retry-b"] &&
    out.countP (fun o => o matches .jobFull ..) == 3) "batched refusal lost order or multiplicity"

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
    (admission := .bounded 2 refusal)
    (record := fun f => frames.modify (·.push f))
    (observe := fun o => do
      outputs.modify (·.push (observe o))
      match o with
      | .dispatched _ pid (.refused [attempt]) => refused.resolve (pid.generation, attempt.request)
      | .dispatched _ _ (.timeout _) => failed.resolve ()
      | .dispatched _ _ (.validated ..) => recovered.resolve ()
      | _ => pure ())
  try
    let rt := s.runtime
    let some a ← rt.spawn 0 true | throw (IO.userError "spawn A")
    let some other ← rt.spawn 1 | throw (IO.userError "spawn other producer")
    check ((← rt.send a (.batch 10 40)) == .admitted) "first batch"
    discard <| IO.wait started.result?
    -- A host cannot forge the live managed worker's result with the public completion API.
    let before ← rt.read (fun w => view w a)
    check ((← rt.complete ⟨a, 0⟩ (.validated ⟨0, 10⟩ 999)) == .spent) "raw completion stole ticket"
    check ((← rt.read (fun w => view w a)) == before && (← rt.read (·.outstanding)) == 1)
      "raw completion changed managed work"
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
    let initial : World peers := { scope := a.scope, workLimit := some 2, onRefused := some refusal }
    rt.flushObservers  -- Wait for recorded frames and observed outputs to reach their consumers.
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
    (admission := .bounded 1 refusal)
    (observe := fun out => do
      if let .dispatched _ _ (.refused _) := out then full.resolve ())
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

private inductive SpinEvent (role : Unit) where
  | start (self : Pid role)
  | spin (self : Pid role)
  | done

private abbrev spinProtocol : Protocol Unit := ⟨fun _ => Bool, SpinEvent, fun _ => Unit⟩

private def spinner : Program spinProtocol := fun r => Behavior.on (r := r) false fun
  | .start self => do
    Turn.request ()
    Turn.tell self (.spin self)
  | .spin self => Turn.tell self (.spin self)  -- Fill the sole external slot on every turn.
  | .done => set true

/-- Hold an adapter until its owner has circulated a message through a one-place mailbox.
Re-enter the runtime from the output observer to check the mailbox before releasing the adapter. -/
private def saturated : IO Unit := do
  let gate ← IO.Promise.new
  let observed ← IO.Promise.new
  let done ← IO.Promise.new
  let turns ← IO.mkRef 0
  let handle ← IO.mkRef (none : Option (Runtime spinner))
  let service ← Service.start spinner (workers := 1) (capacity := 1)
    (admission := .bounded 1 (fun _ _ => .done))
    (run := fun _ _ => do
      discard <| IO.wait gate.result?
      return .done)
    (onError := fun _ _ _ => .done)
    (observe := fun out => do
      match out with
      | .dispatched _ pid (.spin _) =>
        if (← turns.modifyGet fun n => (n + 1, n + 1)) == 8 then
          let some rt ← handle.get | do
            observed.resolve false
            gate.resolve ()
            return
          let snapshot ← (rt.read (fun w =>
            w.outstanding == 1 && (w.inspect pid).any (fun c => c.size == 1))).toBaseIO
          observed.resolve (snapshot matches .ok true)
          gate.resolve ()
      | .dispatched _ _ .done => done.resolve ()
      | _ => pure ())
  try
    handle.set (some service.runtime)
    let some pid ← service.runtime.spawn () | throw (IO.userError "spin actor missing")
    check ((← service.runtime.send pid (.start pid)) == .admitted) "start failed"
    check ((← IO.wait observed.result?) == some true) "observer did not reenter a saturated owner"
    discard <| IO.wait done.result?
    check ((← service.runtime.state pid) == some true && (← service.runtime.read (·.outstanding)) == 0)
      "saturated actor stalled completion"
  finally
    gate.resolve ()
    service.close

def run : IO Unit := do
  reservedFIFO
  batchedRefusal
  saturated
  restart
  shutdown
  IO.println "PASS global work limit, refusal, reserved FIFO completion under load, stale and duplicate completions, replay and shutdown"

end Tests.WorkAdmission
