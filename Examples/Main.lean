import Examples.Seats
import Examples.Loopback
import Examples.FanIn
import Examples.Races

open Examples RollCall

private def num (s : String) : IO Nat :=
  match s.toNat? with
  | some n => pure n
  | none => throw <| IO.userError s!"expected a natural number, got {s}"

private def lines (xs : List String) : IO Unit := xs.forM IO.println

def main (args : List String) : IO Unit := do
  match args with
  | ["seats"] => IO.println s!"occupied {← Seats.run}/3"
  | ["reconnect"] => lines (← IO.ofExcept Races.reconnect)
  | ["loopback"] => lines (← Loopback.run)
  | ["backpressure"] => lines (← IO.ofExcept Races.backpressure)
  | ["deadline"] => lines (← IO.ofExcept Races.deadline)
  | ["fan-in"] => IO.println s!"completion order {← FanIn.run}"
  | ["explore", schedule, dataSeed, fuel, path] =>
    let run := Trace.sample (← num schedule) (← num dataSeed) (← num fuel)
    IO.FS.writeFile path (encodeTrace run.history ++ "\n")
    if let some reason := run.failure then throw (IO.userError reason)
    IO.println s!"recorded {run.history.length} choices"
  | ["record-reconnect", path] => IO.FS.writeFile path (encodeTrace Trace.reconnect ++ "\n")
  | ["replay", path] =>
    let history ← IO.ofExcept (decodeTrace (← IO.FS.readFile path))
    lines (← IO.ofExcept (Trace.timeline history)).log
    IO.println s!"replayed {history.length} choices"
  | ["minimize", input, path] =>
    let history ← IO.ofExcept (decodeTrace (← IO.FS.readFile input))
    let .error failure := Trace.timeline history
      | throw <| IO.userError "this trace passed; no failure to minimize"
    let reason := (failure.splitOn "violation: ").getLast!
    unless failure.contains "violation: " do throw <| IO.userError failure
    let trace := shrink history fun candidate =>
      match Trace.timeline candidate with
      | .error e => e.endsWith ("violation: " ++ reason)
      | .ok _ => false
    IO.FS.writeFile path (encodeTrace trace ++ "\n")
    IO.println s!"{failure}; witness {trace.length} steps"
  | _ => throw <| IO.userError "usage: demo seats|reconnect|loopback|backpressure|deadline|fan-in|explore SCHEDULE DATA STEPS FILE|record-reconnect FILE|replay FILE|minimize INPUT OUTPUT"
