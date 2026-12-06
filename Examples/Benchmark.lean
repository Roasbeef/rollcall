import RollCall

namespace Examples.Benchmark
open RollCall

inductive Event (role : Nat) where
  | prime (self : Pid role) (depth rounds : Nat)
  | work (self : Pid role) (rounds : Nat)
  | heartbeat

abbrev protocol : Protocol Nat := ⟨fun _ => UInt64, Event, fun _ => Empty⟩

private def burn (rounds : Nat) (state : UInt64) : UInt64 := Id.run do
  let mut acc := state
  for _ in [:rounds] do acc := acc * 6364136223846793005 + 1442695040888963407
  return acc

def actors : Program protocol := fun r => Behavior.on (r := r) 1 fun e => do
  match e with
  | .prime self depth rounds =>
    for _ in [:depth] do Turn.tell self (.work self rounds)
  | .work self rounds =>
    modify (burn rounds)
    Turn.tell self (.work self rounds)
  | .heartbeat => pure ()

private def rss : IO String := do
  let data ← IO.FS.readFile "/proc/self/status"
  return (data.splitOn "\n").find? (·.startsWith "VmRSS:") |>.getD "unavailable"

private def measure (label : String) (depth rounds count : Nat) : IO Unit := do
  let pulses : Std.CloseableChannel Nat ← Std.CloseableChannel.new
  let started ← IO.Promise.new
  let rt ← Runtime.start actors 128 fun out => do
    match out with
    | .dispatched _ _ .heartbeat => discard <| pulses.trySend (← IO.monoNanosNow)
    | .dispatched _ _ (.work ..) => started.resolve ()
    | _ => pure ()
  try
    let some hot ← rt.spawn 0 | throw (IO.userError "load actor")
    let some heartbeat ← rt.spawn 1 | throw (IO.userError "heartbeat actor")
    discard <| rt.send hot (.prime hot depth rounds)
    discard <| IO.wait started.result?
    let mut samples := #[]
    let begin ← IO.monoNanosNow
    for _ in [:count] do
      let before ← IO.monoNanosNow
      unless (← rt.send heartbeat .heartbeat) == .admitted do throw (IO.userError "heartbeat full")
      let some after ← pulses.sync.recv | throw (IO.userError "missing heartbeat")
      samples := samples.push ((after - before) / 1000)
    let elapsed := ((← IO.monoNanosNow) - begin) / 1000000
    let sorted := samples.qsort (· < ·)
    let pct := fun (percent : Nat) => sorted[((count * percent + 99) / 100) - 1]!
    IO.println s!"{label}: depth={depth} iterations/turn={rounds} n={count} elapsed={elapsed}ms p50={pct 50}us p99={pct 99}us"
    rt.stop hot
  finally rt.close

def run : IO Unit := do
  IO.println "scheduler owners=1 adapter workers=0 mailbox capacity=128; one heartbeat in flight"
  let parked ← Runtime.start actors 128
  try
    let before ← rss
    for r in [:2000] do discard <| parked.spawn r
    IO.println s!"2000 parked actors: {before} -> {← rss}"
  finally parked.close
  -- Each 64 short turns performs the same arithmetic as one long turn.
  unless (burn 640000 1 == (List.range 64).foldl (fun s _ => burn 10000 s) 1) do
    throw (IO.userError "chunking changed computation")
  measure "mailbox flood" 128 0 200
  measure "CPU-heavy" 1 640000 200
  measure "chunked" 1 10000 200
end Examples.Benchmark

def main : IO Unit := Examples.Benchmark.run
