import Examples.Watch
import Examples.TraceCLI
import Examples.Seats
import Examples.Loopback
import Examples.FanIn
import Examples.Races
import Examples.WorkerPool
import Examples.Pipeline
import Examples.Permit
import Examples.Retry

/-!
# Choose a runnable example

Lake passes the words after `lake exe demo` to `main` as a list of strings.
Run `lake exe demo seats` for the smallest actor or
`lake exe demo worker-pool README.md lean-toolchain` for filesystem work.
Open the imported module with the corresponding name to read its walkthrough.
-/

open Examples RollCall

private def lines (xs : List String) : IO Unit := xs.forM IO.println

/-!
`["seats"]` matches exactly one argument. `"worker-pool" :: paths` splits
off the command and passes *all* remaining arguments as inputs. The race
demos return `Except` because a schedule can fail a check. `IO.ofExcept`
turns such a failure into an error reported by the executable.
-/

def main (args : List String) : IO Unit := do
  match args with
  | ["seats"] => IO.println s!"occupied {← Seats.run}/3"
  | ["watch"] => IO.println (← Watch.run)
  | ["reconnect"] => lines (← IO.ofExcept Races.reconnect)
  | ["loopback"] => lines (← Loopback.run)
  | ["backpressure"] => lines (← IO.ofExcept Races.backpressure)
  | ["deadline"] => lines (← IO.ofExcept Races.deadline)
  | ["fan-in"] => IO.println s!"completion order {← FanIn.run}"
  | "worker-pool" :: paths => WorkerPool.run paths
  | ["pipeline"] => IO.println s!"sum of squares {← Pipeline.run}"
  | ["retry"] => IO.println s!"balance {Retry.run}"
  | ["permit"] => IO.println s!"permit {reprStr Permit.run}"
  | _ => TraceCLI.run args
