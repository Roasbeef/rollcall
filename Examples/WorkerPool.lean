import RollCall

/-!
# Scan files with four workers

Run `lake exe demo worker-pool README.md lean-toolchain README.md`. Expect three
lines, including two for the same file. Each line pairs a path with its size in
bytes. Try adding a missing path. Its error travels back through the same mailbox
as a successful size. The lines can arrive in a different order on each run.

Run `lake exe demo worker-pool-full` to offer three files in one turn to a
pool with two slots. The caller prints the refused path, waits for the two
admitted jobs, then submits that path again.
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
  | refused (paths : List FilePath)  -- Admission returns every unstarted path in one event.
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
    -- The owner considers these requests in order. Only admitted jobs reach workers.
    for path in paths do Turn.request path
  | .refused _ =>
    -- The caller waits for this event before retrying. Only completed lookups enter Results.
    pure ()
  | .finished path result =>
    -- Append in the order replies reach this collector.
    modify fun results => results.push (path, result)
-- ANCHOR_END: collector

/-!
## Put the filesystem call on a worker

The service gives each admitted job a ticket addressed to the collector.
Four workers can perform IO. A separate limit covers queued and running jobs
across all actors in this service. Each admitted job also reserves space for its reply.
`let info ← path.metadata` performs the IO action and binds its result to
`info`. If the call throws, `onError` builds a reply for that same path.
A live worker appends its reply once, even if ordinary messages fill the mailbox.
-/

-- ANCHOR: service
def startPool (limit : Nat) (observe : Output files → BaseIO Unit) : IO (Service collector) :=
  Service.start collector
    (run := fun _ path => do
      let info ← path.metadata  -- The worker can block here while the collector keeps running.
      return .finished path (.ok info.byteSize.toNat))
    -- A failed lookup still owes the caller one completion.
    (onError := fun _ path err => .finished path (.error err.toString))
    (workers := 4)
    -- Build one message for this collector. Refused paths never reach path.metadata.
    (admission := .bounded limit fun _ paths => .refused paths)
    (observe := observe)
-- ANCHOR_END: service

/-!
## Know when the answer is ready

There are two milestones. Admission means the batch entered the mailbox.
Dispatching a `finished` event means the collector has stored that result.
For each path the caller gets one notice. A refused path can be retried.
A finished path already has its result in the array. Collect the whole batch's
notices before the next submission so its admitted jobs have freed their slots.
-/

-- ANCHOR: scan
inductive Notice where
  | finished
  | full (path : FilePath)
  deriving Inhabited

def scan (paths : List FilePath) (limit := 4) (batchSize := limit)
    (onFull : FilePath → IO Unit := fun _ => pure ()) : IO Results := do
  if limit == 0 || batchSize == 0 then throw (IO.userError "scanner needs a positive limit and batch size")
  let notices : Std.Channel Notice ← Std.Channel.new
  let pool ← startPool limit fun out => do
    -- The observer runs outside the owner and reports only committed collector turns.
    match out with
    | .dispatched _ _ (.finished ..) => discard <| notices.trySend .finished
    | .dispatched _ _ (.refused paths) =>
      for path in paths do discard <| notices.trySend (.full path)
    | _ => pure ()
  try
    let some pid ← pool.runtime.spawn () | throw (IO.userError "collector already running")
    let mut waiting := paths
    while !waiting.isEmpty do
      -- Each path emits one command. Keep every submitted batch within the turn budget.
      let (batch, rest) := waiting.splitAt (min batchSize defaultCommandLimit)
      unless (← pool.runtime.send pid (.scan batch)) == .admitted do
        throw (IO.userError "collector mailbox refused the batch")
      let mut retry := []
      for _ in batch do
        match ← notices.sync.recv with
        | .finished => pure ()
        | .full path =>
          onFull path  -- This callback runs on the caller and may print.
          retry := path :: retry
      -- Reverse the prepended paths to retry them in their original order.
      waiting := retry.reverse ++ rest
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

private def printResults (results : Results) : IO Unit := do
  for (path, result) in results do
    -- A missing path has its own error entry, so later successes still get printed.
    match result with
    | .ok bytes => IO.println s!"{path}: {bytes} bytes"
    | .error reason => IO.println s!"{path}: {reason}"

def run (args : List String) : IO Unit := do
  printResults (← scan (args.map FilePath.mk))

/-- All three requests come from one turn, so even a fast filesystem cannot hide saturation. -/
def runFull : IO Unit := do
  IO.println "Offering three files to a pool with two slots"
  let results ← scan ["lean-toolchain", "lakefile.toml", "RollCall.lean"] 2 3 fun path =>
    IO.println s!"pool full: {path} will be retried after this batch"
  printResults results

end Examples.WorkerPool
