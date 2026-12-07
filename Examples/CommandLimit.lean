import RollCall.World

/-!
# A batch can change state only if all its commands fit

One event asks the coordinator to submit a job, arm a timeout, and tell a peer.
Its tentative state records that it has launched the batch. If the scheduler
accepted only a prefix, that state could tell the next handler all three actions
had started. Run `lake exe demo command-limit` to try the same turn with room
for two commands and then with room for three.
-/

namespace Examples.CommandLimit
open RollCall

inductive Event where
  | burst (peer : Pid true)
  | increment

abbrev protocol : Protocol Bool := ⟨fun _ => Nat, fun _ => Event, fun _ => Unit⟩

def actors : Program protocol := fun _ => Behavior.on 0 fun e => do
  match e with
  | .increment => modify (· + 1)
  | .burst peer =>
    -- State and commands are proposals while the pure handler is running.
    set 100
    Turn.request ()
    Turn.after 60000 .increment
    Turn.tell peer .increment

def run : IO Unit := do
  for limit in [2, 3] do
    let empty : World actors := { commandLimit := limit, workLimit := some 1 }
    let (w, some issuer) := empty.spawn false | throw (IO.userError "issuer spawn failed")
    let (w, some peer) := w.spawn true | throw (IO.userError "peer spawn failed")
    let (w, _) := w.send issuer (.burst peer)
    -- Inspect immediately after the turn, before delivering any outgoing message.
    let (after, outputs) := w.emitTurn
    let some c := after.inspect issuer | throw (IO.userError "issuer disappeared")
    let status := if outputs.any (fun o => o matches .turnRejected ..) then "rejected" else "committed"
    IO.println s!"limit={limit} {status} state={c.state} jobs={after.outstanding} timers={c.timers.slots.length} inFlight={after.inFlight.length}"

end Examples.CommandLimit
