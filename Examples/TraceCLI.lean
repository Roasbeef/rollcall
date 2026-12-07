import Examples.Trace

/-!
# Save a race and replay it from a file

Run `lake exe demo explore 42 7 64 /tmp/rc.json`, then
`lake exe demo replay /tmp/rc.json`. You can hand that file to someone else.
It includes the actual inputs and ordering. Replay requires neither seed.
-/

namespace Examples.TraceCLI
open RollCall

private def num (s : String) : IO Nat :=
  match s.toNat? with
  | some n => pure n  -- A parsed number becomes the successful result of this IO action.
  | none => throw <| IO.userError s!"expected a natural number, got {s}"

/-!
## Choose what to preserve

`explore` takes a scheduling seed, a data seed, and a maximum number of steps.
The arguments arrive as strings, so `num` checks each conversion. `replay`
decodes the saved choices and prints the resulting observations. `minimize`
tries deleting choices from a failing run. A deletion counts only if replay
still reaches the original violation. Removing the initial spawn, for example,
could cause a different error that explains nothing about the original race.
-/

def run (args : List String) : IO Unit := do
  match args with
  | ["explore", schedule, dataSeed, fuel, path] =>
    -- Use one seed to choose actions and another to generate their payloads. Fuel bounds the run.
    let run := Trace.sample (← num schedule) (← num dataSeed) (← num fuel)
    -- Write before reporting a failure so its last choice can be replayed.
    IO.FS.writeFile path (encodeTrace run.history ++ "\n")
    if let some reason := run.failure then throw (IO.userError reason)
    IO.println s!"recorded {run.history.length} choices"
  | ["record-reconnect", path] => IO.FS.writeFile path (encodeTrace Trace.reconnect ++ "\n")
  | ["replay", path] =>
    let history ← IO.ofExcept (decodeTrace (← IO.FS.readFile path))
    -- Replay the decoded actions in order. A disabled action stops replay at its recorded step.
    (← IO.ofExcept (Trace.timeline history)).log.forM IO.println
    IO.println s!"replayed {history.length} choices"
  | ["minimize", input, path] =>
    let history ← IO.ofExcept (decodeTrace (← IO.FS.readFile input))
    -- Match the failing run to capture the reason we want a shorter history to reproduce.
    let .error failure := Trace.timeline history
      | throw <| IO.userError "this trace passed; no failure to minimize"
    let reason := (failure.splitOn "violation: ").getLast!
    unless failure.contains "violation: " do throw <| IO.userError failure
    let trace := shrink history fun candidate =>
      match Trace.timeline candidate with
      -- Deleting a step can move the failure to a new index. Compare the reason at the end.
      | .error e => e.endsWith ("violation: " ++ reason)
      | .ok _ => false
    IO.FS.writeFile path (encodeTrace trace ++ "\n")
    IO.println s!"{failure}; witness {trace.length} steps"
  | _ => throw <| IO.userError "usage: demo seats|watch|reconnect|loopback|backpressure|deadline|fan-in|pipeline|retry|permit|delivery|scoped-call|supervision|composed|search|cancellation|command-limit|worker-pool [PATH ...]|worker-pool-full|explore SCHEDULE DATA STEPS FILE|record-reconnect FILE|replay FILE|minimize INPUT OUTPUT"
end Examples.TraceCLI
