import Examples.Delivery
import RollCall.Runtime

namespace Tests.Delivery
open RollCall Examples.Delivery

private def ensure (b : Bool) (why : String) : IO Unit :=
  unless b do throw (IO.userError why)

private def saturation : IO Unit := do
  let p ← IO.ofExcept (setup { transitLimit := some 1 })
  let (s, out) ← IO.ofExcept (produce p.sim p.first p.sink [4, 5])
  ensure (s.world.inFlight.length == 1 && (s.world.inspect p.sink).any (·.size == 0))
    "bounded transport must retain only the first envelope, before mailbox admission"
  ensure (out.any (fun o => o matches .checked _ _ .full .admitted))
    "the second envelope must nack the sender when the transport is full"
  let headEvent := (s.world.inspect p.first).bind fun c => c.mailbox.dequeue?.map (·.1)
  ensure (headEvent == some (.receipt 5 .full)) "nack did not identify the refused send"
  let (s, out) ← IO.ofExcept (s.deliver ⟨0, p.first⟩ ⟨2, p.sink⟩)
  ensure (out.any (fun o => o matches .checked _ _ .admitted .admitted))
    "the remaining envelope must admit both payload and receipt"
  ensure ((s.deliver ⟨0, p.first⟩ ⟨2, p.sink⟩).isOk == false) "delivery repeated"

private def fullFeedback : IO Unit := do
  let p ← IO.ofExcept (setup { capacity := 1 })
  let (s, _) ← IO.ofExcept (produce p.sim p.first p.sink [4])
  let (w, _) := s.world.send p.first (.item 0)
  let (w, _) := w.send p.sink (.item 1)
  let (_, out) ← IO.ofExcept ((s.withWorld w).deliver ⟨0, p.first⟩ ⟨2, p.sink⟩)
  ensure (out.any (fun o => o matches .checked _ _ .full .full))
    "full destination and full feedback mailbox must both be observable"

private def incarnation : IO Unit := do
  let p ← IO.ofExcept setup
  let (s, _) ← IO.ofExcept (produce p.sim p.first p.sink [4])
  let (w, _) := s.world.stop p.sink
  let (w, some replacement) := w.spawn 2 | throw <| IO.userError "failed to replace sink"
  let (s, out) ← IO.ofExcept ((s.withWorld w).deliver ⟨0, p.first⟩ ⟨2, p.sink⟩)
  ensure (out.any (fun o => o matches .checked _ _ .stale .admitted))
    "stale destination must nack the sender"
  ensure ((s.world.inspect replacement).any (·.size == 0)) "old message crossed incarnations"

private def recording : IO Unit := do
  let log ← IO.mkRef (#[] : Array (Frame protocol))
  let rt ← Runtime.start actors (record := fun f => log.modify (·.push f))
  let initial : World actors := { scope := ← rt.read (·.scope) }
  try
    let some first ← rt.spawn 0 | throw (IO.userError "spawn first")
    let some sink ← rt.spawn 2 | throw (IO.userError "spawn sink")
    ensure ((← rt.send first (.produce sink [7])) == .admitted) "native producer unavailable"
    -- Each owner round serves one request and one ready turn. A receipt can take one extra round.
    for _ in [:4] do discard <| rt.read (·.inFlight.length)
    let actual ← rt.state sink
    ensure (actual.any (·.values == [7])) "native receiver never processed its payload"
    rt.flushObservers
    let frames ← log.get
    ensure (frames.any (fun f => f.input matches .emitTurn)) "emission frame missing"
    ensure (frames.any (fun f => f.input matches .deliver ..)) "delivery frame missing"
    let (w, outs) ← IO.ofExcept (replayFrames initial frames)
    ensure ((w.inspect sink).map (·.state) == actual && w.inFlight.isEmpty) "native replay diverged"
    ensure (outs.any (fun o => o matches .checked _ _ .admitted .admitted)) "replayed receipt missing"
    let missing : Frame protocol := ⟨.deliver ⟨0, first⟩ ⟨2, sink⟩, .delivered none⟩
    ensure (!(replayFrames initial (frames.push missing)).isOk) "replay accepted absent route"
  finally
    rt.close
    rt.joinObservers

/-- Hold the recorder while commits accumulate, then close the owner before releasing it.
Joining must drain every committed frame, including the tail queued during shutdown. -/
private def closeWithRecording : IO Unit := do
  let gate ← IO.Promise.new
  let log ← IO.mkRef (#[] : Array (Frame protocol))
  let rt ← Runtime.start actors (record := fun f => do
    discard <| IO.wait gate.result?
    log.modify (·.push f))
  try
    let some sink ← rt.spawn 2 | throw (IO.userError "spawn sink")
    for n in [:32] do
      ensure ((← rt.send sink (.item n)) == .admitted) "unexpected refused test input"
    let live ← rt.state sink
    rt.close
    gate.resolve ()
    rt.joinObservers
    let frames ← log.get
    ensure ((frames.filter (fun f => f.input matches .send ..)).size == 32)
      "slow recorder lost a committed input"
    let (w, _) ← IO.ofExcept <| replayFrames ({ scope := sink.scope } : World actors) frames
    ensure ((w.inspect sink).map (·.state) == live) "closing truncated the recording"
  finally
    gate.resolve ()
    rt.close
    rt.joinObservers
  let quiet ← Runtime.start actors
  quiet.close
  quiet.flushObservers
  quiet.joinObservers

def check : IO Unit := do
  ensure ((← IO.ofExcept run) == [3, 1, 2]) "route selection broke per-pair FIFO order"
  saturation
  fullFeedback
  incarnation
  recording
  closeWithRecording
  IO.println "PASS delayed routes, checked sends, bounded transit and native delivery replay"
end Tests.Delivery
