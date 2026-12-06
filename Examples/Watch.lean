import Examples.Seats

namespace Examples.Watch
open RollCall

-- ANCHOR: retire
def watchRestart (rt : Runtime Seats.rooms) (room : Pid (12 : Nat)) : IO (Delivery × Delivery) := do
  let some down ← rt.watch room | throw (IO.userError "room already closed")
  let some fresh ← rt.crash room | throw (IO.userError "room had no supervisor")
  let some notice ← IO.wait down | throw (IO.userError "runtime closed")
  unless notice.pid.generation == room.generation do throw (IO.userError "wrong retirement")
  return (← rt.send room .reserve, ← rt.send fresh .reserve)
-- ANCHOR_END: retire

def run : IO String := do
  let rt ← Runtime.start Seats.rooms
  try
    let some room ← rt.spawn 12 true | throw (IO.userError "room already open")
    let (retired, current) ← watchRestart rt room
    unless retired == .stale && current == .admitted do throw (IO.userError "unexpected delivery")
    return "old address: stale; replacement: admitted"
  finally rt.close
end Examples.Watch
