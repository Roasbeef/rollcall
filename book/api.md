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
| `Turn.tellChecked dst event receipt` | Returns the destination admission outcome to the sender as a typed event. `Output.checked` records both the destination outcome and admission of the receipt to the sender. |
| `Turn.monitor target key onDown` | Subscribes to one incarnation. The handler receives a typed event when the target retires, or an unavailable notification for an already stale target. |
| `Turn.call key dst build ms timeout`, `Turn.reply ref event` | Gives the destination a typed, one-shot reply reference. A reply and its deadline compete for one admission. Reusing the key invalidates the old reference. |
| `Turn.request job` | Requests an external job. Admission allocates a fresh ticket for the result. A bounded service collects refusals from one turn in a typed event for the issuer. |
| `Turn.after ms event` | Requests a one-shot timer in milliseconds. At the per-actor timer limit the scheduler emits `Output.timerFull`. |
| `Turn.afterKey key ms event`, `Turn.cancelTimer key` | Replace or cancel the current timer or call deadline under that key. |

## Run the scheduler

| Operation | Result or effect |
|---|---|
| `Runtime.start prog capacity observe` | Starts a dedicated scheduler owner. Capacity defaults to 64 per mailbox. A separate observer task consumes outputs and replay frames in commit order. `ingressCapacity` defaults to 256 and `timerLimit` to 64 per incarnation. `commandLimit` defaults to 256 per turn. `transitLimit` optionally bounds pending envelopes. |
| `Service.start prog run onError` | Adds a fixed worker pool. `workers` sets its thread count and `capacity` bounds ordinary mailbox admission. Use `(admission := .bounded limit onFull)` to cap outstanding jobs across the service. The default is `.unlimited`. |
| `Service.startCancellable prog run onError` | Passes a cancellation token to each adapter. Retirement removes queued work for that PID and signals running work. |
| `rt.startForest specs` | Validates and starts a static supervision forest in declaration order. A rejected specification leaves the world unchanged. |
| `rt.spawn role supervised` | `some pid` for a new live incarnation, `none` for an occupied role. Supervision defaults to false. |
| `rt.lookup role` | Snapshots the PID currently bound to the role. |
| `rt.send pid event` | Acknowledges mailbox admission. |
| `rt.complete ticket event` | Attempts ticketed admission. Only successful admission consumes the live ticket. |
| `rt.reply ref event`, `rt.cancelCall ref` | Deliver or cancel a specific call attempt. Cancellation reports `cancelled`, `absent` or `stale`. |
| `rt.flushObservers`, `rt.joinObservers` | From a separate caller, wait for callbacks for earlier commits, or join the observer task after closing. |
| `rt.state pid` | Returns the current committed state of that incarnation if live. |
| `rt.read projection` | Runs a pure projection on the serialized owner. Keep projections short. |
| `rt.watch pid` | Registers a one-shot task for retirement. A stale target returns `none`. An open watch resolves to `none` on runtime shutdown. |
| `rt.monitor pid key` | Registers an observer key. Repeated registration of that key on the same incarnation is idempotent. `Output.down` carries the PID and key. |
| `rt.stop pid` | Retires that incarnation and discards its queued messages. Stopping a forest member also stops its subtree. |
| `rt.crash pid` | Applies the restart policy, returning the replacement PID when one starts. A stale target has no effect. |
| `rt.close`, `service.close` | Close ingress and join the owner. The service also joins its workers. Use `joinObservers` to wait for the remaining callbacks. |

`rt.send` waits for an ingress slot before the owner reports mailbox admission. A handler returning more than `commandLimit` commands consumes its input and emits `Output.turnRejected`. Its previous application state stays installed and none of that handler's commands take effect. [Worked turn-limit example](https://github.com/Roasbeef/rollcall/blob/main/Examples/CommandLimit.lean)

## Interpret delivery

The bounded service uses the pure builder `onFull role refusedJobs` to deliver one refusal event to the issuing actor for the turn. The observer sees each `Output.jobFull`. A refused job receives no ticket. The actor can choose when to retry. To inspect the number of occupied slots, call `service.runtime.read (·.outstanding)`. Timers use separate tickets. A limit of zero disables job admission.

| Outcome | Caller action |
|---|---|
| `admitted` | The event entered the FIFO mailbox. Await a protocol reply for business completion. |
| `full` | Retain the result if it must be delivered. Retry the same ticket when space becomes available. |
| `stale` | The target incarnation is absent or belongs to another runtime. Release adapter resources. |
| `spent` | The PID is live but the ticket serial is absent. Treat it as an already consumed or unknown completion. |

Plain sends produce the first three outcomes. A ticket contains its own serial and its owner's PID. The PID carries the scope and generation. Acquire live addresses from the runtime. Their constructors also support model fixtures. They carry identity within a process, and provide no authentication for untrusted wire data.

## Simulate

Use `World.spawn`, `send`, `monitor`, `stop`, `crash`, `complete`, and `dispatch` for pure transitions. Thread the returned world through the next call. `Simulation` adds held jobs, virtual time, and timers. `dispatch` commits one ready turn, `advance` moves the clock and `fire` selects a due timer. `release` delivers a managed result through reserved return admission. With a manually managed adapter, use `releaseRaw` to keep the result across a full mailbox. A timer that reports full also stays available. `emitTurn` can leave envelopes in flight and `deliver source destination` selects the oldest envelope on one route. The [replay chapter](replay.md) covers exploration and trace files.
