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
  | refused (paths : List FilePath)  -- Admission returns every unstarted path in one event.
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
    -- The owner considers these requests in order. Only admitted jobs reach workers.
    for path in paths do Turn.request path
  | .refused _ =>
    -- The caller waits for this event before retrying. Only completed lookups enter Results.
    pure ()
  | .finished path result =>
    -- Append in the order replies reach this collector.
    modify fun results => results.push (path, result)
```

When the collector handles `.scan`, `Turn.request path` records a command. It does no filesystem IO inside that turn. When the collector later handles `.finished`, `modify` receives its current array and replaces it with the result of `push`. Each occurrence of a path gets its own request and its own result.

## Do the blocking work outside the turn

Follow a single path, `lean-toolchain`. The collector receives a scan message, emits a request for that path, and finishes its turn. At that moment its result array is still empty. To get a file size, something has to call the operating system. The service takes that request off the scheduler thread and runs the function named `run` below on a worker thread.

<!-- source: Examples/WorkerPool.lean#service -->
```lean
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
```

`run` is the adapter, the function that performs an external job. The service can run four calls to `path.metadata` concurrently. Its ticket ties each reply to the actor that issued the job. Each admitted job reserves room for its reply. The worker can append a result to its live collector's mailbox even if a new scan arrived first. The collector processes the older scan first, then that result.

## Fill the pool on purpose

Run `lake exe demo worker-pool-full`. The service has four worker threads, but the demo gives it only two outstanding job slots. The collector requests three paths in one turn. The scheduler decides admission for the whole turn before a worker can return a result.

```text
Offering three files to a pool with two slots
pool full: RollCall.lean will be retried after this batch
```

The first two requests each reserve a slot. The third produces `Output.jobFull` with the collector's PID and the refused path. The scheduler allocates tickets only for the two admitted requests. It gathers the refused paths from this turn and calls the pure function `fun _ paths => .refused paths`. The collector receives the resulting event through its mailbox. Replay makes the same decision with the same limit and function.

The caller learns which paths to retry when the observer sees the collector dispatch that event. The observer passes one notice per path through a channel, a queue shared with the caller. After receiving the two completion notices as well, the caller submits the third path again.

Two limits matter while a worker is busy. Across the service, a slot stays occupied until the worker reports back or an unstarted job is removed after retirement. At the collector, a reply reservation lasts until the collector dispatches the result. Otherwise a stream of new scans could occupy every newly freed mailbox slot and leave a finished worker unable to return. The theorem `World.finishJob_admitted` covers a live, pending job with this reservation, even if the mailbox is full.

A crash discards the old mailbox. Work already running can finish against its old ticket, and its result cannot enter the replacement.

Lean checks both sides of the accounting. `World.dispatch_job_count` shows that a turn increases the outstanding count by exactly the number of job outputs it publishes. `Input.work_bound_after` shows that the count stays within the original limit after any sequence of scheduler inputs. A zero limit refuses every job and still allows ordinary messages and timers. The scanner needs a positive limit to make progress on retries. [Guarantees and assumptions](guarantees.md)

## Wait for the collector to commit the last result

<!-- source: Examples/WorkerPool.lean#scan -->
```lean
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
```

For the three-file run, the caller collects exactly three notices in its first batch. One notice carries the refused path. The other two report `finished`. The collector has recorded two results, and the caller has one path in `retry`. In the next batch only that path needs a filesystem lookup. With two admitted jobs of very different durations, the caller waits for the slower one before starting the next batch.

Trace a single file through `scan`. First the runtime admits the batch. The collector submits the file, a worker reads its size, and the service admits a `.finished` reply. Only **dispatching** that reply updates the collector's array. The observer sends a signal at that point. An early signal at job submission would allow the caller to read an empty array and close the service while the lookup was still in progress.

The ordinary scanner submits at most four paths at once. The saturation demo changes only the batch size and the limit. With zero inputs the caller skips the loop and returns an empty array.

**Try it.** Run with one missing path and one existing file. Which part of the program keeps the missing path from preventing the successful result? Find the call to `onError` in the service and follow its return value all the way into the array. Now consider a caller that retries *after* a job has succeeded because its answer was delayed. For a file lookup that costs an extra read. For a credit to an account it can change the balance twice. [Handle retries and delayed unlocks](coordination.md)

You can read the collector, its service, and the command-line caller together in the [complete Lean source](https://github.com/Roasbeef/rollcall/blob/main/Examples/WorkerPool.lean).
