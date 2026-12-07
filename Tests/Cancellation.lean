import Examples.Cancellation

namespace Tests.Cancellation
open RollCall Examples.Cancellation

private def check (ok : Bool) (reason : String) : IO Unit :=
  unless ok do throw (IO.userError reason)

private def scanWithDeadline : Program protocol := fun _ => Behavior.on 0 fun
  | .scan report => do
    Turn.request report                  -- Serial zero belongs to the worker.
    Turn.after 100 (.failed report)      -- Serial one belongs to the timer.
  | _ => pure ()

/-- A worker, a timer and a caller may present the same untyped serial number to the
scheduler. The job kind and the configured admission policy decide which path can consume it. -/
private def ticketKinds (limit : Option Nat) : IO Unit := do
  let w : World scanWithDeadline := { workLimit := limit, capacity := 1, timerLimit := 1 }
  let (w, some pid) := w.spawn 0 | throw (IO.userError "failed to spawn fixture")
  let (w, _) := w.send pid (.scan 7)
  let (w, _) := w.dispatch
  let job : Ticket (0 : Nat) := ⟨pid, 0⟩
  let timer : Ticket (0 : Nat) := ⟨pid, 1⟩
  let (w, bad) := w.finishJob timer (.counted 7 99)
  check (bad == .spent && w.timerActive timer &&
    (w.inspect pid).any (fun c => c.size == 0 && c.pending.contains timer.serial &&
      c.jobSerials.contains job.serial)) "worker consumed a timer or a different job"
  let (w, fired) := w.complete timer (.failed 7)
  check (fired == .admitted && !w.timerActive timer) "wrong kind leaked the timer slot"
  let (w, attempt) := w.complete job (.counted 7 3)
  check (attempt == (if limit.isSome then .spent else .full) &&
    (w.inspect pid).any (·.jobSerials.contains job.serial)) "raw completion consumed under pressure"
  let (w, _) := w.dispatch
  let (w, done) := if limit.isSome then w.finishJob job (.counted 7 3)
                    else w.complete job (.counted 7 3)
  check (done == .admitted && w.outstanding == 0 &&
    (w.inspect pid).any (fun c => !c.jobSerials.contains job.serial && !c.pending.contains job.serial))
    "successful completion kept its serial"
  check ((w.finishJob job (.counted 7 3)).2 == .spent) "serial accepted twice"

/-- A group restart retires a sibling's queued and running work. A third, independent role
keeps its place. Barriers distinguish signalling a worker from completing its cleanup. -/
private def cascade : IO Unit := do
  let started ← IO.Promise.new
  let cancelled ← IO.Promise.new
  let resume ← IO.Promise.new
  let cleaned ← IO.mkRef false
  let queuedOld ← IO.Promise.new
  let queuedOther ← IO.Promise.new
  let refused ← IO.Promise.new
  let counted ← IO.Promise.new
  let calls ← IO.mkRef (#[] : Array Nat)
  let frames ← IO.mkRef (#[] : Array (Frame protocol))
  let service ← Service.startCancellable sessions (workers := 1)
    (run := fun _ report token => do
      calls.modify (·.push report)
      if report == 1 then
        try
          started.resolve ()
          token.wait
          cancelled.resolve ()
          discard <| IO.wait resume.result?
          token.checkpoint
        finally cleaned.set true
      else token.checkpoint
      return .counted report report)
    (onError := fun _ report _ => .failed report)
    (admission := .bounded 3 fun _ jobs => .refused jobs)
    (record := fun frame => frames.modify (·.push frame))
    (observe := fun out => match out with
      | .job _ _ 2 => queuedOld.resolve ()
      | .job _ _ 3 => queuedOther.resolve ()
      | .dispatched _ _ (.refused [5]) => refused.resolve ()
      | .dispatched _ _ (.counted 4 _) => counted.resolve ()
      | _ => pure ())
  let rt := service.runtime
  try
    let initial ← rt.read id
    check (← rt.startForest [
      ⟨10, none, some ⟨.oneForAll, ⟨1, 60000⟩⟩⟩, ⟨0, some 10, none⟩, ⟨1, some 10, none⟩])
      "failed to start forest"
    let some failed ← rt.lookup 0 | throw (IO.userError "missing child")
    let some old ← rt.lookup 1 | throw (IO.userError "missing sibling")
    let some other ← rt.spawn 2 | throw (IO.userError "missing independent actor")
    check ((← rt.send old (.scan 1)) == .admitted) "running work refused"
    discard <| IO.wait started.result?
    check ((← rt.send old (.scan 2)) == .admitted) "old queued work refused"
    discard <| IO.wait queuedOld.result?
    check ((← rt.send other (.scan 3)) == .admitted) "independent work refused"
    discard <| IO.wait queuedOther.result?
    -- Apply a fabricated abandon to a snapshot only. A live ticket must retain its reservation.
    let (afterAttempt, retired) ← rt.read fun w => w.abandonJob ⟨old, 0⟩
    check (!retired && afterAttempt.outstanding == 3) "abandon released a live reservation"
    let some _ ← rt.crash failed | throw (IO.userError "group restart failed")
    discard <| IO.wait cancelled.result?
    let some fresh ← rt.lookup 1 | throw (IO.userError "missing replacement sibling")
    check (fresh.generation != old.generation && (← rt.read (·.outstanding)) == 2)
      "retirement must free only the unassigned job"
    check ((← rt.send fresh (.scan 4)) == .admitted) "replacement request refused"
    check ((← rt.send fresh (.scan 5)) == .admitted) "replacement message refused"
    discard <| IO.wait refused.result?
    check ((← calls.get) == #[1] && !(← cleaned.get) && (← rt.read (·.outstanding)) == 3)
      "cleanup returned running credit early"
    resume.resolve ()
    discard <| IO.wait counted.result?
    rt.flushObservers
    check ((← calls.get) == #[1, 3, 4] && (← cleaned.get)) "cancelled job ran or FIFO changed"
    check ((← rt.state fresh) == some 4 && (← rt.state other) == some 3 &&
      (← rt.read (·.outstanding)) == 0) "generation mixup or leaked reservation"
    let history ← frames.get
    let abandons := history.filterMap fun f => match f.input with
      | .abandonJob t => some t.workKey
      | _ => none
    check (abandons == #[Ticket.workKey ⟨old, 1⟩, Ticket.workKey ⟨old, 0⟩])
      "worker and FIFO did not each settle their exact ticket once"
    let (replayed, _) ← IO.ofExcept (replayFrames initial history)
    check (replayed.outstanding == 0 && (replayed.inspect fresh).any (·.state == 4))
      "retirement replay diverged"
  finally
    resume.resolve ()
    service.close

private def shutdown : IO Unit := do
  let started ← IO.Promise.new
  let queued ← IO.Promise.new
  let calls ← IO.mkRef (#[] : Array Nat)
  let released ← IO.mkRef false
  let service ← Service.startCancellable sessions (workers := 1)
    (run := fun _ report cancel => do
      calls.modify (·.push report)
      try
        started.resolve ()
        cancel.wait
        cancel.checkpoint
        return .counted report 0
      finally released.set true)
    (onError := fun _ report _ => .failed report)
    (observe := fun out => do if let .job _ _ 2 := out then queued.resolve ())
  try
    let some pid ← service.runtime.spawn 0 | throw (IO.userError "failed to start")
    check ((← service.runtime.send pid (.scan 1)) == .admitted) "shutdown first scan"
    discard <| IO.wait started.result?
    check ((← service.runtime.send pid (.scan 2)) == .admitted) "shutdown queued scan"
    discard <| IO.wait queued.result?
  finally service.close
  check ((← calls.get) == #[1] && (← released.get)) "shutdown failed to cancel and join"

/-- Close from the output observer while producers contend for the native ingress channel.
The observer waits for every producer's first acknowledgement. The owner must keep serving
them during that wait, and all producers must wake when the observer closes the service. -/
private def closeFromObserver (ingressCapacity : Nat) : IO Unit := do
  let handle ← IO.mkRef (none : Option (Service sessions))
  let beganClose ← IO.mkRef false
  let allowClose ← IO.Promise.new
  let closed ← IO.Promise.new
  let started ← IO.Promise.new
  let released ← IO.mkRef false
  let service ← Service.startCancellable sessions (ingressCapacity := ingressCapacity)
    (run := fun _ report token => do
      started.resolve ()
      try
        token.wait
        token.checkpoint
        return .counted report 0
      finally released.set true)
    (onError := fun _ report _ => .failed report)
    (observe := fun out => do
      if let .dispatched _ _ (.failed _) := out then
        unless ← beganClose.get do
          beganClose.set true
          discard <| IO.wait allowClose.result?
          let some s ← handle.get | return
          let result ← s.close.toBaseIO
          closed.resolve (result.isOk))
  handle.set (some service)
  try
    let rt := service.runtime
    let some pid ← rt.spawn 0 | throw (IO.userError "missing session")
    check ((← rt.send pid (.scan 0)) == .admitted) "could not park adapter"
    discard <| IO.wait started.result?
    let mut producers := #[]
    let mut firstRequests := #[]
    for i in [:8] do
      let first ← IO.Promise.new
      firstRequests := firstRequests.push first
      let task ← IO.asTask (prio := .dedicated) do
        repeat
          let receipt ← (rt.send pid (.failed i)).toBaseIO
          if receipt.isOk then first.resolve true
          else
            first.resolve false
            break
      producers := producers.push task
    for first in firstRequests do
      check ((← IO.wait first.result?) == some true) "producer lost its first RPC"
    allowClose.resolve ()
    check ((← IO.wait closed.result?) == some true) "observer could not close its service"
    for task in producers do IO.ofExcept (← IO.wait task)
    check (← released.get) "close returned before adapter finished"
    check (!(← (rt.lookup 0).toBaseIO).isOk) "runtime accepted calls after close"
    rt.joinObservers
  finally
    allowClose.resolve ()
    service.close
    handle.set none

def run : IO Unit := do
  ticketKinds none
  ticketKinds (some 1)
  cascade
  shutdown
  closeFromObserver 1
  closeFromObserver 0
  discard Examples.Cancellation.run
  IO.println "PASS adapter cancellation, queued and running credits, group restart, shutdown and replay"

end Tests.Cancellation
