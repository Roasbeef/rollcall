import Examples.Watch
import Examples.TraceCLI
import Examples.Seats
import Examples.Loopback
import Examples.FanIn
import Examples.Races

open Examples RollCall

private def lines (xs : List String) : IO Unit := xs.forM IO.println

def main (args : List String) : IO Unit := do
  match args with
  | ["seats"] => IO.println s!"occupied {← Seats.run}/3"
  | ["watch"] => IO.println (← Watch.run)
  | ["reconnect"] => lines (← IO.ofExcept Races.reconnect)
  | ["loopback"] => lines (← Loopback.run)
  | ["backpressure"] => lines (← IO.ofExcept Races.backpressure)
  | ["deadline"] => lines (← IO.ofExcept Races.deadline)
  | ["fan-in"] => IO.println s!"completion order {← FanIn.run}"
  | _ => TraceCLI.run args
