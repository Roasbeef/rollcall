# Stop work when its session closes

A client opens a report with a thousand pages. The first page is still downloading when the client disconnects. The session actor can retire immediately. Its worker may still own a network connection and one of a small number of work slots. If retirement returned that slot immediately, a second session could start a download while the first worker was still using the resource.

Run `lake exe demo cancellation`. The example pauses a read on page zero, stops the session, then lets that read return. It prints the pages the adapter actually opened.

```text
Session retired during page 0. Pages opened: #[0]
```

## Choose a place to stop

An adapter started with `Service.startCancellable` receives a `JobCancellation` value alongside its job. The service creates the token for the actor incarnation that issued this particular job. Here is the complete loop that reads the report.

<!-- source: Examples/Cancellation.lean#scan-pages -->
```lean
def countPages (cancel : JobCancellation) (readPage : Nat → IO (Option ByteArray)) :
    IO Nat := do
  let mut page := 0
  let mut bytes := 0
  repeat
    cancel.checkpoint  -- Throws when the issuing session has retired.
    let some data ← readPage page | return bytes
    bytes := bytes + data.size
    page := page + 1
  return bytes
```

The reader returns `some data` for a page and `none` at the end of the report. In Lean, the line beginning `let some data ←` both runs the read and looks at the result. The expression after the vertical bar handles the end of the report. When the read succeeds, the loop counts its bytes and comes around to the checkpoint again.

Follow the run from the worker's point of view. Its first checkpoint returns normally. It opens page zero. The scheduler signals the token while the worker is inside that read. The read returns three bytes. Before opening page one, the next checkpoint throws. Lean runs any surrounding `finally` blocks. After the adapter has returned or unwound, the worker settles its ticket. A cancellation exception produces no failure event for the replacement session.

The location of a checkpoint determines the amount of work cancellation can save. A blocking system call may continue until the operating system returns it. For adapters that already select on cancellation, `cancel.isCancelled` reads the signal and `cancel.wait` sleeps until retirement or service shutdown. A completed external write remains completed when a token is signalled.

## Account for a waiting job and a running job

Imagine that session A has a scan on the only worker and another in the service queue. Session B has a third scan waiting behind them. Set the service's admission limit to three and retire A.

| Job at retirement | What the service does | When the slot becomes available |
| --- | --- | --- |
| A's scan in the queue | Removes the payload before a worker takes it | During the retirement transition's native handling |
| A's scan already assigned to a worker | Signals its token. The worker skips the adapter if it sees the signal before starting | After the worker returns the ticket, including any cleanup |
| B's queued scan | Keeps it in FIFO order | After its own worker settles its ticket |

At this point two slots remain occupied. A replacement for A can use the third slot immediately. If it submits a second scan before the old worker finishes cleanup, the pool can refuse it. The tests arrange this exact sequence using promises, including a restart triggered by a *sibling's* crash. The receipt recording includes the removed ticket and the worker's eventual settlement. Replaying those inputs checks the outstanding count and the replacement's state.

`World.abandonJob` permits an event-free settlement only after the ticket's original PID has retired. `Input.holds_between_dispatches` checks that settlement preserves every other held reservation. `Input.work_bound_after` supplies the service-wide upper bound across all recorded scheduler inputs. The native worker's cooperation and the time a blocking call takes to unwind are outside those propositions.

A timer and a worker from one actor can both have pending results. The actor records which serials it gave to workers. Handing a worker's settlement operation a timer ticket returns `spent` and leaves the original timer able to fire. Lean checks that distinction for bounded and unlimited services in `World.finishJob_wrong_kind`. In a bounded pool, `World.complete_reserved_job` also prevents raw host completion from consuming a worker's reserved return position.

`Service.start` also removes queued jobs when their issuer retires. An already running adapter created through that entry point has no token and runs until it returns. Both service entry points join their workers on close. Use `startCancellable` for work that can check between pages, release a lease, or wake from a cancellable wait. [Source for the scan](../Examples/Cancellation.lean) · [Cancellation and restart tests](../Tests/Cancellation.lean) · [Worker admission](worker-pool.md)
