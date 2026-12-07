import Examples.Watch
import Tests.Axioms
import Tests.Documentation
import Tests.WorkAdmission
import Tests.Explorer
import Tests.Composition
import Tests.Cancellation
import Tests.CommandLimit
import Tests.Supervision
import Tests.TimerCalls
import Tests.Delivery
import Examples.FanIn
import Examples.WorkerPool
import Examples.Pipeline
import Examples.Loopback
import Examples.Races

open RollCall Examples Peer

private def check (ok : Bool) (label : String) : IO Unit :=
  unless ok do throw <| IO.userError label

private def ordering : IO Unit := do
  let interleavings : List (List Trace.Action) := [
    [.spawn, .batch 0 7 20 none, .turn, .release 0 0, .turn, .crash 0],
    [.spawn, .batch 0 7 20 none, .turn, .stop 0, .release 0 0, .spawn],
    [.spawn, .batch 0 7 20 none, .turn, .release 0 0, .crash 0, .batch 1 7 80 none, .turn]]
  for history in interleavings do
    let m ← IO.ofExcept (Trace.timeline history)
    let some b := view m.sim.world ⟨1, 0⟩ | throw (IO.userError "missing B")
    check (b.state == {}) "replacement processed retired envelope"
  let m ← IO.ofExcept (Trace.timeline interleavings[2]!)
  let some b := view m.sim.world ⟨1, 0⟩ | throw (IO.userError "missing replacement mailbox")
  check (b.mailbox == [.batch 7 80]) "old ready token consumed B's own message"
  let m ← IO.ofExcept (Trace.apply m .turn)
  check ((view m.sim.world ⟨1, 0⟩).any (·.state.pending == some ⟨0, 7⟩)) "B not scheduled"
  let down ← IO.ofExcept (Trace.timeline [.spawn, .watch 0 5, .watch 0 5, .batch 0 7 40 none,
    .batch 0 8 60 none, .crash 0])
  check (down.log == ["retired 0/0", "down 0/0 watcher=5"]) "monitor lost to backpressure or notified twice"
  let (unchanged, duplicate) := down.sim.world.stop (r := 0) ⟨0, 0⟩
  check (duplicate.isEmpty && (unchanged.lookup 0).isSome) "retired stop unbound B"
  let early := Trace.timeline [.spawn, .batch 0 1 40 (some 3), .turn, .fire 0]
  check (early matches .error "step 3: timer is not due") "disabled timer replay"
  IO.println "PASS completion before stop, during gap, after restart; stale ready token; reliable monitor"

private def histories : IO Unit := do
  let mut steps := 0
  for schedule in [:256] do
    let run := Trace.sample schedule (schedule % 13) 64
    check run.failure.isNone s!"schedule {schedule}: {run.failure}"
    let h := run.history
    let decoded ← IO.ofExcept (decodeTrace (encodeTrace h))
    check (h == decoded) "choices changed in JSON round trip"
    let a ← IO.ofExcept (Trace.timeline decoded)
    let b ← IO.ofExcept (Trace.timeline h)
    check (a.log == b.log) "replay observations changed"
    steps := steps + h.length
  IO.println s!"PASS 256 schedules, {steps} recorded and replayed choices"

private def realTimer : IO Unit := do
  let fired ← IO.Promise.new
  let rt ← Runtime.start peers (observe := fun out => do
    if let .dispatched _ _ (.timeout _) := out then fired.resolve ())
  try
    let some a ← rt.spawn 0 | throw (IO.userError "spawn")
    discard <| rt.send a (.batch 7 10 (some 5))
    discard <| IO.wait fired.result?
    check ((← rt.state a).any (·.pending.isNone)) "live clock did not expire request"
    -- A sleeping long timer must yield when a new request or shutdown arrives.
    discard <| rt.send a (.batch 8 10 (some 60000))
    check ((← rt.state a).any (·.pending.isSome)) "mailbox wake lost to timer"
  finally rt.close
  let rejected ← (rt.spawn 0).toBaseIO
  check (rejected matches .error _) "closed runtime accepted new call"
  IO.println "PASS native timer, earlier inbox wake, shutdown and rejection"

private def concurrentClients : IO Unit := do
  let frames ← IO.mkRef (#[] : Array (Frame protocol))
  let rt ← Runtime.start peers 4 (record := fun f => frames.modify (·.push f))
  try
    let some a ← rt.spawn 0 true | throw (IO.userError "spawn")
    let barrier ← IO.Promise.new
    let mut clients := #[]
    for i in [:16] do
      clients := clients.push (← IO.asTask (prio := .dedicated) do
        discard <| IO.wait barrier.result?
        rt.send a (.batch i i))
    barrier.resolve ()
    let mut accepted := 0
    for t in clients do
      let d ← IO.ofExcept (← IO.wait t)
      if d == .admitted then accepted := accepted + 1
      else check (d == .full) "unexpected send outcome"
    let some state ← rt.state a | throw (IO.userError "missing actor")
    check (state.nextAttempt == accepted) "accepted sends not all dispatched"
    let initial : World peers := { scope := a.scope, capacity := 4 }
    rt.flushObservers
    let (replayed, _) ← IO.ofExcept (replayFrames initial (← frames.get))
    check ((replayed.inspect a).any (·.state == state)) "producer admission order did not replay"
  finally rt.close
  IO.println "PASS concurrent producers and bounded admission"

private def runtimeScopes : IO Unit := do
  let left ← Runtime.start peers
  let right ← Runtime.start peers
  try
    let some a ← left.spawn 0 true | throw (IO.userError "spawn A")
    let some b ← right.spawn 0 true | throw (IO.userError "spawn B")
    check (a.generation == b.generation && a.scope != b.scope) "runtime scopes collided"
    check ((← right.send a (.batch 0 0)) == .stale) "foreign PID accepted"
    check ((← right.watch a).isNone) "foreign watch accepted"
    check ((← right.crash a).isNone && (← right.state b).isSome) "foreign crash retired B"
    let some watched ← left.watch a | throw (IO.userError "watch A")
    let some replacement ← left.crash a | throw (IO.userError "restart A")
    let some down ← IO.wait watched | throw (IO.userError "watch ended early")
    check (down.pid.generation == a.generation && down.pid.scope == a.scope) "wrong down notice"
    let some abandoned ← left.watch replacement | throw (IO.userError "watch replacement")
    left.close
    check ((← IO.wait abandoned).isNone) "open watch hung at shutdown"
  finally
    left.close
    right.close
  IO.println "PASS runtime-scoped PIDs, one-shot watch and shutdown"

private def adapterFailure : IO Unit := do
  let failed ← IO.Promise.new
  let service ← Service.start peers
    (fun _ _ => throw (IO.userError "unavailable validator"))
    (fun _ job _ => .timeout job.attempt)
    (workers := 1) (observe := fun o => do
      if let .dispatched _ _ (.timeout _) := o then failed.resolve ())
  try
    let some pid ← service.runtime.spawn 0 | throw (IO.userError "spawn")
    discard <| service.runtime.send pid (.batch 7 10)
    discard <| IO.wait failed.result?
    let final ← service.runtime.read (view · pid)
    check (final.any (fun v => v.tickets.isEmpty && v.state.pending.isNone && v.state.commits == 0))
      "adapter exception stranded a request"
  finally service.close
  IO.println "PASS adapter IO error returns a typed event and consumes its ticket"

private def workerPool : IO Unit := IO.FS.withTempDir fun dir => do
  let first := dir / "first"
  let second := dir / "second"
  let missing := dir / "missing"
  IO.FS.writeFile first "abc"
  IO.FS.writeFile second "🍐"
  let paths := [first, missing, second, first, first, first]
  let refused ← IO.mkRef (#[] : Array System.FilePath)
  let results ← WorkerPool.scan paths 2 3 fun path => refused.modify (·.push path)
  check ((← refused.get) == #[second, first]) "unexpected refused paths or retry order"
  let mut seen := #[]
  for (path, result) in results do
    match result with
    | .ok bytes =>
      check ((path == first && bytes == 3) || (path == second && bytes == 4))
        "worker pool returned the wrong path or byte count"
    | .error message => check (path == missing && !message.isEmpty) "unexpected worker error"
    seen := seen.push path.toString
  check (seen.toList.mergeSort == (paths.map (·.toString)).mergeSort)
    "worker pool lost or duplicated a result"
  check (← WorkerPool.scan []).isEmpty "empty batch returned results"
  IO.println "PASS worker pool, repeated paths, byte sizes, IO error and empty batch"

private def suite : IO Unit := do
  Tests.Documentation.check
  discard <| IO.ofExcept Races.reconnect
  discard <| IO.ofExcept Races.deadline
  discard <| IO.ofExcept Races.backpressure
  IO.println "PASS stale drop, valid cursor advance, timeout/reuse, full retry and duplicate"
  ordering
  histories
  realTimer
  concurrentClients
  runtimeScopes
  discard <| Watch.run
  adapterFailure
  workerPool
  Tests.WorkAdmission.run
  Tests.Explorer.run
  Tests.Composition.run
  Tests.TimerCalls.run
  Tests.Cancellation.run
  Tests.CommandLimit.run
  Tests.Supervision.run
  Tests.Delivery.check
  check ((← Pipeline.run) == 13) "pipeline lost or duplicated a square"
  discard <| FanIn.run
  IO.println "PASS two-worker fan-in with forced reverse completions"
  let actual ← Loopback.run
  IO.println s!"PASS TCP reconnect, {actual.length} live observations equal reference; native recording replayed"

def main : IO Unit := do
  let task ← IO.asTask (prio := .dedicated) suite
  let deadline := (← IO.monoMsNow) + 60000
  repeat
    if ← IO.hasFinished task then break
    if (← IO.monoMsNow) ≥ deadline then throw (IO.userError "suite exceeded its 60-second deadline")
    IO.sleep 10
  IO.ofExcept (← IO.wait task)
