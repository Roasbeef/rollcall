import RollCall

/-!
# Scan files with four workers

Run `lake exe demo worker-pool README.md lean-toolchain README.md`. Expect three
lines, including two for the same file. Each line pairs a path with its size in
bytes. Try adding a missing path. Its error travels back through the same mailbox
as a successful size. The lines can arrive in a different order on each run.
-/

namespace Examples.WorkerPool
open RollCall System

/-!
## Give the collector a vocabulary

Follow one path from submission to reply. An `inductive` type lists the shapes
of message we can send. The caller sends one `scan` for the batch. Each worker
returns one `finished` carrying a path and either an error string or a byte count.
`Except String Nat` names those two possibilities, with the error type first.
-/

-- ANCHOR: protocol
inductive Event where
  | scan (paths : List FilePath)
  | finished (path : FilePath) (result : Except String Nat)

abbrev Results := Array (FilePath × Except String Nat)

abbrev files : Protocol Unit where
  State _ := Results
  Event _ := Event
  Job _ := FilePath  -- One job carries one path, even when the batch repeats it.
-- ANCHOR_END: protocol

/-!
## Describe one turn

`Unit` has one value, `()`, so this service has one actor role. The underscore
in `fun _ =>` ignores that role. The collector starts with an empty array (`#[]`).
For a scan it describes work by issuing one request per path. For a reply it
updates its own array. Only the collector touches that array.
-/

-- ANCHOR: collector
def collector : Program files := fun _ => Behavior.on #[] fun
  | .scan paths => do
    -- Emit all the requests now. The service runs them after the turn commits.
    for path in paths do Turn.request path
  | .finished path result =>
    -- Append in the order replies reach this collector.
    modify fun results => results.push (path, result)
-- ANCHOR_END: collector

/-!
## Put the filesystem call on a worker

The service gives each job a ticket addressed to the collector. Up to four
workers can handle jobs at once. More jobs can wait in the service queue.
`let info ← path.metadata` performs the IO action and binds its result to
`info`. If the call throws, `onError` builds a reply for that same path.
If the mailbox is full, the service retries delivery with the computed reply.
-/

-- ANCHOR: service
def startPool (observe : Output files → BaseIO Unit) : IO (Service collector) :=
  Service.start collector
    (run := fun _ path => do
      let info ← path.metadata  -- The worker can block here while the collector keeps running.
      return .finished path (.ok info.byteSize.toNat))
    -- A failed lookup still owes the caller one completion.
    (onError := fun _ path err => .finished path (.error err.toString))
    (workers := 4)
    (observe := observe)
-- ANCHOR_END: service

/-!
## Know when the answer is ready

There are two milestones. Admission means the batch entered the mailbox.
Dispatching a `finished` event means the collector has stored that result.
The observer sends a unit value on a channel after each such dispatch.
The caller waits for one signal per input, including repeated or missing paths.
An empty list needs zero signals. Waiting happens on the caller so the owner
is free to dispatch the next event.
-/

-- ANCHOR: scan
def scan (paths : List FilePath) : IO Results := do
  let completions : Std.Channel Unit ← Std.Channel.new
  let pool ← startPool fun out => do
    -- Signal only after the collector has appended a result. The dots ignore its payload.
    if let .dispatched _ _ (.finished ..) := out then
      discard <| completions.trySend ()
  try
    let some pid ← pool.runtime.spawn () | throw (IO.userError "collector already running")
    unless (← pool.runtime.send pid (.scan paths)) == .admitted do
      throw (IO.userError "batch refused")
    -- Wait once per submission, including duplicates. An empty batch skips the wait.
    for _ in paths do discard <| completions.sync.recv
    let some results ← pool.runtime.state pid | throw (IO.userError "collector retired")
    return results
  finally pool.close  -- Join the workers even if the caller exits with an error.
-- ANCHOR_END: scan

/-!
## Read the results

`finally` above closes the runtime and joins the workers, including when the
caller throws. Now we can print the collected values. Lean checks that the
`match` handles both constructors of `Except`. To collect in input order,
try attaching each path's list index to its job and carrying it back in the reply.
-/

def run (args : List String) : IO Unit := do
  for (path, result) in ← scan (args.map FilePath.mk) do
    -- A missing path has its own error entry, so later successes still get printed.
    match result with
    | .ok bytes => IO.println s!"{path}: {bytes} bytes"
    | .error reason => IO.println s!"{path}: {reason}"

end Examples.WorkerPool
