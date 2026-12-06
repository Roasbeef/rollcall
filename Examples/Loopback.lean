import Examples.Trace

namespace Examples.Loopback
open RollCall Peer Std.Async

private def check (ok : Bool) (reason : String) : IO Unit :=
  unless ok do throw (IO.userError reason)

private def connect (listener : TCP.Socket.Server) (rt : Runtime peers) (pid : Pid (0 : Nat)) :
    IO (TCP.Socket.Client × AsyncTask Unit) := do
  let client ← TCP.Socket.Client.mk
  (client.connect (← listener.getSockName)).block
  let incoming ← listener.accept.block
  -- A frame is one octet (height). Reading one byte also handles a fragmented TCP stream.
  let pump ← (RollCall.TCP.runConnection rt pid incoming fun socket => do
    let some bytes ← socket.recv? 1 | return none
    let some height := bytes[0]? | return none
    return some (.batch 7 height.toNat)).asTask
  return (client, pump)

/-- Exercise EOF supervision, cross-incarnation ticket reuse and ordered observations on loopback. -/
def run : IO (List String) := do
  let tickets : Std.CloseableChannel (Ticket (0 : Nat) × Validation) ← Std.CloseableChannel.new
  let log ← IO.mkRef (#[] : Array String)
  let frames ← IO.mkRef (#[] : Array (Frame protocol))
  let advanced ← IO.Promise.new
  let rt ← Runtime.start peers 2 (record := fun f => frames.modify (·.push f)) fun out => do
    log.modify (·.push (Peer.observe out))
    match out with
    | .job _ t job => discard <| tickets.trySend (⟨⟨t.owner.generation, t.owner.scope⟩, t.serial⟩, job)
    | .dispatched _ _ (.validated ..) => advanced.resolve ()
    | _ => pure ()
  try
    let listener ← TCP.Socket.Server.mk
    listener.bind (.v4 ⟨.ofParts 127 0 0 1, 0⟩)
    listener.listen 8
    let some a ← rt.spawn 0 true | throw (IO.userError "occupied role")
    check (← rt.monitor a 41) "monitor registration failed"
    let (first, pumpA) ← connect listener rt a
    (first.send ⟨#[40]⟩).block
    let some (ta, ja) ← tickets.sync.recv | throw (IO.userError "missing first ticket")
    first.shutdown.block
    pumpA.block
    let some b ← rt.read (·.lookup 0) | throw (IO.userError "missing replacement")
    check (b.generation != a.generation) "PID reused"
    let (second, pumpB) ← connect listener rt b
    (second.send ⟨#[80]⟩).block
    let some (tb, jb) ← tickets.sync.recv | throw (IO.userError "missing second ticket")
    let before ← rt.read (view · b)
    check ((← rt.complete ta (.validated ja.attempt ja.height)) == .stale) "old completion admitted"
    check ((← rt.read (view · b)) == before) "replacement changed"
    check ((← rt.complete tb (.validated jb.attempt jb.height)) == .admitted) "valid completion lost"
    discard <| IO.wait advanced.result?
    let some final ← rt.read (view · b) | throw (IO.userError "replacement retired")
    check (final.state.cursor == 80 && final.state.commits == 1 && final.tickets.isEmpty)
      "valid completion did not advance exactly once"
    let actual := (← log.get).toList
    let model ← IO.ofExcept (Trace.timeline Trace.reconnect)
    let expected := model.log.filter (fun line => !line.startsWith "release ")
    check (actual == expected) s!"trace mismatch\nmodel {expected}\nlive  {actual}"
    let recording ← frames.get
    let initial : World peers := { scope := a.scope, capacity := 2 }
    let (replayed, outputs) ← IO.ofExcept (replayFrames initial recording)
    check (view replayed b == some final && outputs.toList.map Peer.observe == actual)
      "native frame replay did not reconstruct the final state and outputs"
    let corrupt := recording.modify 0 fun f => { f with receipt := .admission .full }
    check ((replayFrames initial corrupt) matches .error "frame 0: scheduler receipt differs")
      "recording accepted a false admission receipt"
    second.shutdown.block
    pumpB.block
    return actual
  finally rt.close
end Examples.Loopback
