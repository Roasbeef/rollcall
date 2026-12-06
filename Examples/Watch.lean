import Examples.Seats

/-!
# Watch a particular room retire

Run `lake exe demo watch`. Room 12 closes and immediately reopens under
supervision. A client still holds the old address. Which reservation will
the scheduler admit?
-/

namespace Examples.Watch
open RollCall

/-!
## Subscribe before the crash

`Pid (12 : Nat)` is an address for room number 12. Its value also identifies
the particular lifetime of that room. `rt.watch` gives us a task to wait on.
Register first, crash the room, then wait for the retirement notice. Checking
its generation ties the notice to the PID the client actually watched.
The return type `Delivery × Delivery` is a pair in old-address, new-address order.
-/

-- ANCHOR: retire
def watchRestart (rt : Runtime Seats.rooms) (room : Pid (12 : Nat)) : IO (Delivery × Delivery) := do
  -- Register while this PID is live so retirement can resolve the returned task.
  let some down ← rt.watch room | throw (IO.userError "room already closed")
  let some fresh ← rt.crash room | throw (IO.userError "room had no supervisor")
  -- The task can already be resolved by the time we wait on it.
  let some notice ← IO.wait down | throw (IO.userError "runtime closed")
  unless notice.pid.generation == room.generation do throw (IO.userError "wrong retirement")
  -- Send the same event to both generations. The PID is the only difference.
  return (← rt.send room .reserve, ← rt.send fresh .reserve)
-- ANCHOR_END: retire

/-!
## Try both addresses

The `true` in `spawn 12 true` enables supervision. `let (retired, current) ← …`
names the two outcomes. The first send should be `stale` and the second
`admitted`. The two PIDs have the same Lean type, so this lifetime check happens
when the scheduler admits the message.
-/

def run : IO String := do
  let rt ← Runtime.start Seats.rooms
  try
    let some room ← rt.spawn 12 true | throw (IO.userError "room already open")
    let (retired, current) ← watchRestart rt room  -- Unpack the receipts in send order.
    unless retired == .stale && current == .admitted do throw (IO.userError "unexpected delivery")
    return "old address: stale; replacement: admitted"
  finally rt.close
end Examples.Watch
