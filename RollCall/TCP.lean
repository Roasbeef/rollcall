import RollCall.Runtime
import Std.Async.TCP

namespace RollCall.TCP
open Std.Async

/-- Pump one connection into a captured incarnation. The decoder owns framing and returns
`none` on EOF. Retry a full mailbox with the decoded event in hand. EOF or a transport
error fails this incarnation, which restarts only when it was supervised. -/
def runConnection {R : Type} [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R]
    {p : Protocol R} {prog : Program p} {r : R} (rt : Runtime prog) (pid : Pid r)
    (socket : TCP.Socket.Client) (readEvent : TCP.Socket.Client → Async (Option (p.Event r))) :
    Async Unit := do
  try
    repeat
      let some e ← readEvent socket | break
      repeat
        match ← rt.send pid e with
        | .admitted => break
        | .full => Std.Async.sleep 1
        | .stale | .spent => return
  finally
    discard <| rt.crash pid
end RollCall.TCP
