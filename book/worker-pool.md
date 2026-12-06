# Build a file-scanning worker pool

Suppose a command takes a list of paths and prints the size of each file. A slow filesystem call can hold up every path behind it. Start four workers so other files can finish while one call waits. Give one actor, the *collector*, ownership of the results. The workers never have to lock an array or agree on which one finished first.

From the checkout, try a repeated path and one that does not exist.

```sh
lake exe demo worker-pool lean-toolchain README.md lean-toolchain missing-file
```

Expect two lines for `lean-toolchain`, one for the README, and an error for `missing-file` if that path is absent. The sizes depend on the checkout. The order follows the collector's mailbox. You can build your own copy by starting a new Lean file with `import RollCall` and `open RollCall System`, then adding the four blocks below in order.

## Give every accepted job a way to answer

A file may disappear between submission and the filesystem call. If a worker silently drops a failed lookup, the caller could wait forever for the last result. Give the reply two possible outcomes. `Except String Nat` holds an error message or a successful byte count. Keeping the path beside either outcome lets the caller identify what happened.

<!-- source: Examples/WorkerPool.lean#protocol -->
```lean
inductive Event where
  | scan (paths : List FilePath)
  | finished (path : FilePath) (result : Except String Nat)

abbrev Results := Array (FilePath × Except String Nat)

abbrev files : Protocol Unit where
  State _ := Results
  Event _ := Event
  Job _ := FilePath  -- One job carries one path, even when the batch repeats it.
```

`abbrev` gives a type a short name. Here `Results` names an array of pairs. In `Protocol Unit`, the role can have only one value, written `()`. The underscores in the three fields ignore that value because the collector always uses the same state, events, and jobs. The four workers belong to the service and need no actor roles.

## Describe work inside a turn

<!-- source: Examples/WorkerPool.lean#collector -->
```lean
def collector : Program files := fun _ => Behavior.on #[] fun
  | .scan paths => do
    -- Emit all the requests now. The service runs them after the turn commits.
    for path in paths do Turn.request path
  | .finished path result =>
    -- Append in the order replies reach this collector.
    modify fun results => results.push (path, result)
```

When the collector handles `.scan`, `Turn.request path` records a command. It does no filesystem IO inside that turn. When the collector later handles `.finished`, `modify` receives its current array and replaces it with the result of `push`. Each occurrence of a path gets its own request and its own result.

## Do the blocking work outside the turn

<!-- source: Examples/WorkerPool.lean#service -->
```lean
def startPool (observe : Output files → BaseIO Unit) : IO (Service collector) :=
  Service.start collector
    (run := fun _ path => do
      let info ← path.metadata  -- The worker can block here while the collector keeps running.
      return .finished path (.ok info.byteSize.toNat))
    -- A failed lookup still owes the caller one completion.
    (onError := fun _ path err => .finished path (.error err.toString))
    (workers := 4)
    (observe := observe)
```

`run` is the adapter, the function that performs an external job. The service can run four calls to `path.metadata` concurrently. Its ticket ties each reply to the actor that issued the job. If the mailbox is full, the worker retains its computed reply and retries delivery. Looking up the file again on a retry could produce a different size.

Four workers bound how many jobs can be in progress. The batch above still queues one job for every path in a single turn. For a long stream, keep a window of outstanding jobs. Submit the next path when the collector handles a completion. That bounds queued work as well as active filesystem calls.

## Wait for the collector to commit the last result

<!-- source: Examples/WorkerPool.lean#scan -->
```lean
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
```

Trace a single file through `scan`. First the runtime admits the batch. The collector submits the file, a worker reads its size, and the service admits a `.finished` reply. Only **dispatching** that reply updates the collector's array. The observer sends a signal at that point. An early signal at job submission would allow the caller to read an empty array and close the service while the lookup was still in progress.

The channel carries `Unit` because the array already holds the data. In the pattern `.finished ..`, the two dots ignore the fields of that constructor. `finally` closes the service on both return and error. With zero inputs the caller waits for zero signals and returns an empty array.

**Try it.** Run with one missing path and one existing file. Which part of the program keeps the missing path from preventing the successful result? Find the call to `onError` in the service and follow its return value all the way into the array. Then try `lake exe demo fan-in` for an example that deliberately forces one job to finish before another. [Typed conversations](conversations.md)

You can read the collector, its service, and the command-line caller together in the [complete Lean source](https://github.com/Roasbeef/rollcall/blob/main/Examples/WorkerPool.lean).
