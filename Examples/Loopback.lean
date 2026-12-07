import Examples.Trace

/-!
# Drive the reconnect through two real sockets

Run `lake exe demo loopback`. The first client sends height 40 and disconnects.
Its replacement sends height 80. We hold both validations until the replacement
is live, then compare what happened with the simulator. Each wait below names
the event that lets the caller take its next step.
-/

namespace Examples.Loopback
open RollCall Peer Std.Async

private def check (ok : Bool) (reason : String) : IO Unit :=
  unless ok do throw (IO.userError reason)

/-!
## Bind the connection to one PID

Connect the client, accept the server end, and start a task to read that end.
Each byte encodes a whole height. `recv? 1` returns `none` at end of stream.
The pump reports the disconnect for the PID captured here. Returning both the
client and the pump task lets the caller write a byte and later wait for retirement.
-/

private def connect (listener : TCP.Socket.Server) (rt : Runtime peers) (pid : Pid (0 : Nat)) :
    IO (TCP.Socket.Client × AsyncTask Unit) := do
  let client ← TCP.Socket.Client.mk
  (client.connect (← listener.getSockName)).block
  -- Read from the server end. The caller keeps the client end for sending the test bytes.
  let incoming ← listener.accept.block
  -- A frame is one octet (height). Reading one byte also handles a fragmented TCP stream.
  let pump ← (RollCall.TCP.runConnection rt pid incoming fun socket => do
    let some bytes ← socket.recv? 1 | return none
    let some height := bytes[0]? | return none
    -- Both connections reuse request 7. runConnection captures the PID for this socket.
    return some (.batch 7 height.toNat)).asTask
  return (client, pump)

/-!
## Hold the workers at known points

The observer saves each job and ticket on a channel. Receiving a ticket
establishes that its actor already issued the job. A separate promise signals
that the replacement *handled* its result. The two logs serve different
checks below. `log` holds application observations and `frames` holds the
scheduler inputs and receipts needed to reconstruct the world.
-/

def run : IO (List String) := do
  let tickets : Std.CloseableChannel (Ticket (0 : Nat) × Validation) ← Std.CloseableChannel.new
  let log ← IO.mkRef (#[] : Array String)
  let frames ← IO.mkRef (#[] : Array (Frame protocol))
  let advanced ← IO.Promise.new  -- This promise resolves when the validated event has run.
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
    -- Keep A's job in hand across the disconnect so we can choose when it finishes.
    let some (ta, ja) ← tickets.sync.recv | throw (IO.userError "missing first ticket")
    -- Wait for the first pump to finish reporting EOF before looking up the new PID.
    first.shutdown.block
    pumpA.block
    let some b ← rt.read (·.lookup 0) | throw (IO.userError "missing replacement")
    check (b.generation != a.generation) "PID reused"
    let (second, pumpB) ← connect listener rt b
    (second.send ⟨#[80]⟩).block
    let some (tb, jb) ← tickets.sync.recv | throw (IO.userError "missing second ticket")
    -- B now owns a ticket with the same serial as A. Release A first, then B.
    let before ← rt.read (view · b)
    check ((← rt.complete ta (.validated ja.attempt ja.height)) == .stale) "old completion admitted"
    check ((← rt.read (view · b)) == before) "replacement changed"
    check ((← rt.complete tb (.validated jb.attempt jb.height)) == .admitted) "valid completion lost"
    -- Admission put B's reply in its mailbox. Wait for dispatch before inspecting its cursor.
    discard <| IO.wait advanced.result?
    let some final ← rt.read (view · b) | throw (IO.userError "replacement retired")
    check (final.state.cursor == 80 && final.state.commits == 1 && final.tickets.isEmpty)
      "valid completion did not advance exactly once"
    rt.flushObservers  -- Include all outputs already committed by the owner.
    let actual := (← log.get).toList
    -- The pure driver's release lines describe calls. Compare the shared outputs here.
    let model ← IO.ofExcept (Trace.timeline Trace.reconnect)
    let expected := model.log.filter (fun line => !line.startsWith "release ")
    check (actual == expected) s!"trace mismatch\nmodel {expected}\nlive  {actual}"
    let recording ← frames.get
    -- Replay with the live scope and capacity so address and admission checks match.
    let initial : World peers := { scope := a.scope, capacity := 2 }
    let (replayed, outputs) ← IO.ofExcept (replayFrames initial recording)
    check (view replayed b == some final && outputs.toList.map Peer.observe == actual)
      "native frame replay did not reconstruct the final state and outputs"
    -- Change only the first receipt to check that replay detects a disagreement.
    let corrupt := recording.modify 0 fun f => { f with receipt := .admission .full }
    check ((replayFrames initial corrupt) matches .error "frame 0: scheduler receipt differs")
      "recording accepted a false admission receipt"
    second.shutdown.block
    pumpB.block
    return actual
  finally rt.close
end Examples.Loopback
