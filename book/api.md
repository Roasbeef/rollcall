# API reference

For a worked example with a single actor, start with [Your first actor](first-actor.md). For a service with external workers, see the [file scanner](worker-pool.md). The tables below give the signatures and outcomes to look up when writing your own program.

Import `RollCall` and open its namespace. The public types are parameterized by a role type `R`. The model uses a lawful Boolean equality and hash for role keys. The examples use the standard instances for `Nat` and `Bool`.

## Define a protocol

| Declaration | Contract |
|---|---|
| `Protocol R` | Supplies `State`, `Event`, and `Job` type families indexed by role. |
| `Program p` | Supplies one behavior per role. Roles can carry application keys. |
| `Behavior.on init handle` | Constructs a pure state transition from a handler written in `Turn` do-notation. A behavior can also supply `init` and `step` directly. |
| `Turn.tell dst event` | Submits a message to the exact PID. The commit observer receives `Output.sent` with the admission result. |
| `Turn.ask dst build` | Calls the pure builder with the issuing PID and sends the resulting typed event. The receiver's protocol specifies how to reply. |
| `Turn.request job` | Requests an external job. Admission allocates a fresh ticket for the result. A bounded service reports a refused request through `onFull`. |
| `Turn.after ms event` | Issues a one-shot timer and allocates a separate ticket. Delay is in milliseconds. |

## Run the scheduler

| Operation | Result or effect |
|---|---|
| `Runtime.start prog capacity observe` | Starts a dedicated scheduler owner. Capacity defaults to 64 per mailbox. The observer sees each committed output in order. The optional `record` callback receives replayable scheduler frames. |
| `Service.start prog run onError` | Adds a fixed worker pool. `workers` sets its thread count and `capacity` bounds each mailbox. Use `(admission := .bounded limit onFull)` to cap outstanding jobs across the service. The default is `.unlimited`. |
| `rt.spawn role supervised` | `some pid` for a new live incarnation, `none` for an occupied role. Supervision defaults to false. |
| `rt.lookup role` | Snapshots the PID currently bound to the role. |
| `rt.send pid event` | Acknowledges mailbox admission. |
| `rt.complete ticket event` | Attempts ticketed admission. Only successful admission consumes the live ticket. |
| `rt.state pid` | Returns the current committed state of that incarnation if live. |
| `rt.read projection` | Runs a pure projection on the serialized owner. Keep projections short. |
| `rt.watch pid` | Registers a one-shot task for retirement. A stale target returns `none`. An open watch resolves to `none` on runtime shutdown. |
| `rt.monitor pid key` | Registers an observer key. Repeated registration of that key on the same incarnation is idempotent. `Output.down` carries the PID and key. |
| `rt.stop pid` | Retires that incarnation and discards its queued messages. |
| `rt.crash pid` | Retires that incarnation. Returns a fresh PID if it was supervised. A stale target has no effect. |
| `rt.close`, `service.close` | Refuse new calls and join owned threads. Close may be called repeatedly. |

## Interpret delivery

The bounded service calls `onFull role pid job` on the scheduler owner when a job has no slot. Its observer also receives `Output.jobFull`. Hand the refusal to the caller through a nonblocking notification. The refused request has no ticket. A later retry is a new request. To inspect the number of occupied slots, call `service.runtime.read (·.outstanding)`. Timers use separate tickets. A limit of zero disables job admission.

| Outcome | Caller action |
|---|---|
| `admitted` | The event entered the FIFO mailbox. Await a protocol reply for business completion. |
| `full` | Retain the result if it must be delivered. Retry the same ticket when space becomes available. |
| `stale` | The target incarnation is absent or belongs to another runtime. Release adapter resources. |
| `spent` | The PID is live but the ticket serial is absent. Treat it as an already consumed or unknown completion. |

Plain sends produce the first three outcomes. A ticket contains its own serial and its owner's PID. The PID carries the scope and generation. Acquire live addresses from the runtime. Their constructors also support model fixtures. They carry identity within a process, and provide no authentication for untrusted wire data.

## Simulate

Use `World.spawn`, `send`, `monitor`, `stop`, `crash`, `complete`, and `dispatch` for pure transitions. Thread the returned world through the next call. `Simulation` adds held jobs, virtual time, and timers. `dispatch` records submissions, `release` delivers a held result, `advance` moves the clock and `fire` selects a due timer. A full mailbox leaves the held result or timer available for retry. The [replay chapter](replay.md) covers exploration and trace files.
