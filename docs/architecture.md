# Runtime architecture

Roll Call gives each actor exclusive ownership of its state and gives one scheduler owner the authority to admit messages, dispatch turns, and retire actors. This page follows a validation request from a socket to a committed state update, including the case where the destination restarts while the worker runs. It describes the runtime at [`ee72751`](https://github.com/Roasbeef/rollcall/tree/ee7275112ab2a89f37e2de294f7d28af9df68ed6). For runnable examples, start with the [book](../book/index.md).

## Who owns a result in flight?

An actor owns the *ticket* for a pending validation. A worker owns the computation and its result. The worker can finish after the actor has retired. The two meet again only at `World.complete`, where the owner decides whether that result can enter a mailbox.

```mermaid
flowchart TB
    subgraph io["Live execution"]
        pump["TCP.runConnection"]
        owner["Runtime.loop"]
        worker["Service.start workers"]
    end
    subgraph model["Pure scheduler"]
        apply["Input.apply"]
        world["World"]
        handler["Behavior.step"]
    end
    subgraph replay["Recorded execution"]
        frames["replayFrames"]
    end
    pump -->|Runtime.send| owner
    owner -->|Runtime.commit| apply
    frames -->|Frame.input| apply
    apply -->|World.dispatch| world
    world -->|FIFO event| handler
    handler -->|state and List Command| world
    owner -->|Output.job| worker
    worker -->|Runtime.complete| owner
```

`Input.apply` selects the pure transition for each recorded operation. During live dispatch the owner receives the transition's ordered outputs, then hands jobs to the adapter through the observer. During replay the caller receives the reconstructed outputs as values. [Input and replay](../RollCall/Recording.lean) · [Owner and managed service](../RollCall/Runtime.lean)

| Component | Owns | Handoff |
|---|---|---|
| `Directory` | Live role bindings and the next generation to allocate | `World.lookup` combines the generation with the runtime scope to form a typed PID. |
| `Cell` | Actor state, FIFO mailbox, pending ticket serials, monitor keys, and supervision flag | `World.dispatch` runs the behavior and installs the next cell. |
| `World` | Directory, typed cells, ready queue, and per-mailbox capacity | A transition returns a successor world to the native owner or simulator. |
| `Runtime` | Owner task, ingress channel, and watch subscriptions | The owner serializes calls against due timers and ready turns. |
| `Service` | Worker tasks and their job queue | Workers return a ticket and a typed event through `Runtime.complete`. |
| `Simulation` | Its world, held external jobs, virtual clock, and timers | The driver chooses when to release a result or fire a due timer. |

## Startup and supervision

`Service.start` wraps `Runtime.start` when the application wants Roll Call to manage blocking workers. A host with its own executor can call `Runtime.start` directly and route the job outputs itself.

```mermaid
sequenceDiagram
    participant S as Service.start
    participant R as Runtime.start
    participant O as Runtime.loop
    alt workers is zero
        S-->>S: IO.userError
    else workers available
        S->>R: start with capacity and observer
        alt capacity is zero
            R-->>S: IO.userError
        else mailbox capacity positive
            R->>R: allocate scope and inbox
            R->>O: start dedicated owner
            R-->>S: Runtime
            S->>S: start dedicated workers
        end
    end
```

Each live runtime receives a process-local scope from a mutex-protected counter. A successful `World.spawn` also allocates a generation from that world's directory. A PID therefore distinguishes two lifetimes of the same role, including actors with the same generation number in different runtimes. [Runtime startup](../RollCall/Runtime.lean) · [Directory and spawn](../RollCall/World.lean)

The directory binding and cell change in the same pure transition. In this diagram “live” means that lookup returns the PID being addressed.

```mermaid
stateDiagram-v2
    state "lookup returns none" as Absent
    state "lookup returns some pid" as Live
    [*] --> Absent
    Absent --> Live: World.spawn allocates generation
    Live --> Live: World.spawn on occupied role returns none
    Live --> Absent: World.stop retires current PID
    Live --> Absent: World.crash on unsupervised PID
    Live --> Live: World.crash on supervised PID installs fresh cell
```

A stop addressed to an already retired PID leaves its successor alone. Stopping a live actor discards its mailbox and returns a down notification for each registered monitor key. A supervised crash uses those same stop outputs and installs the new cell before the native observer sees the notification. A registered `Runtime.watch` resolves for the old PID. [Retirement and restart](../RollCall/World.lean) · [Watch registration](../RollCall/Runtime.lean)

## From mailbox admission to a worker job

1. **Admit the input.** `TCP.runConnection` decodes an event for the captured connection PID. `Runtime.send` submits the request to the owner. `World.send` checks the PID and mailbox capacity. The pump returns on a stale PID and retries a full mailbox with the same decoded event. EOF and transport failure take the pump through its finalizer, which calls `Runtime.crash` on that captured PID. [TCP pump](../RollCall/TCP.lean)
2. **Claim a turn.** Admission adds a ready token when the mailbox changes from empty to nonempty. `World.dispatch` removes the oldest token and rechecks its PID before consuming an event. A token queued before a stop can therefore be discarded while the replacement's mailbox stays intact. `admitted` acknowledges the earlier mailbox write. [Ready queue and dispatch](../RollCall/World.lean)
3. **Commit the handler's decision.** `Behavior.step` computes the new state and ordered commands. Dispatch reserves serials for jobs and timers, installs the cell, and submits the prepared commands in order. `Turn.ask` builds an outgoing message with the sender's current PID as its reply address. [Commands and behavior](../RollCall/Actor.lean) · [Command preparation](../RollCall/World.lean)
4. **Run the job.** `Service.start` forwards each `Output.job` to the worker queue. A worker runs the application adapter, converts an IO exception to an event with `onError`, and submits the captured ticket together with the event. Two jobs issued in order can finish in either order. [Managed workers](../RollCall/Runtime.lean) · [Fan-in example](../Examples/FanIn.lean)

## Releasing a ticket

A ticket contains its issuing PID and a serial scoped to that incarnation. The order of checks in `World.complete` is what protects the replacement when the old and new tickets have the same serial.

```mermaid
flowchart TD
    complete["World.complete"] --> inspect{"World.inspect ticket.owner"}
    inspect -->|none| stale["Delivery.stale"]
    inspect -->|some cell| pending{"cell.pending contains ticket.serial"}
    pending -->|false| spent["Delivery.spent"]
    pending -->|true| room{"cell.size below World.capacity"}
    room -->|false| full["Delivery.full"]
    room -->|true| admit["erase serial and enqueue event"]
    admit --> admitted["Delivery.admitted"]
    full -->|worker retains result and retries| complete
```

Both `stale` and `full` return the original scheduler world. The worker's next action differs. On stale it can release its copy of the result. On full it keeps the result and retries with the same ticket. An admitted completion consumes its serial even if the actor has yet to handle the event. An immediate duplicate reports `spent`. [Completion transition](../RollCall/World.lean) · [Isolation, retry, and duplicate proofs](../RollCall/Proofs.lean)

A timeout within a *live* incarnation is a different race. The scheduler may admit the original validation after its timeout and retry. The peer's handler records an application attempt number and advances the cursor only for the pending attempt. [Peer behavior](../Examples/Peer.lean) · [Deadline demo](../Examples/Races.lean)

## Recording a native run

`Runtime.commit` records the typed scheduler input and its receipt, including the actual dispatched role and generation for a turn. `replayFrames` starts with the original scope and capacity, reapplies each input, and compares the computed receipt at each step. The TCP test also compares the reconstructed outputs and final peer state. A deliberately altered receipt must fail at the first frame. [Native recording](../RollCall/Recording.lean) · [Loopback comparison](../Examples/Loopback.lean)

The simulation driver can also choose a new history. Its environment tracks external jobs separately from the actor's pending serials, so it can release a genuinely issued job after a crash. The peer scenario stores its chosen actions as JSON for replay and shrinking. [Simulation](../RollCall/Simulation.lean) · [Peer trace actions](../Examples/Trace.lean)

## Execution and shutdown

| Execution context | State or resources it may change |
|---|---|
| Scheduler owner | Current world, ordered alarm list, watch table. It runs record and observer callbacks in commit order. A callback that waits for the same owner can deadlock. |
| Adapter worker | The job it took and the result it retains across backpressure. It submits completions through the owner. |
| Connection pump | The socket read and decoded event awaiting admission. The caller manages the connection task. |
| Caller | Request and watch handles. A state read runs a pure projection on the owner. |

Each pass through `Runtime.loop` gives one queued request, one due timer, and one ready token an opportunity, in that order. Idle actors occupy no worker. A long pure handler can still delay everyone sharing the owner until that turn returns. The mailbox bound applies per actor. Ingress, the job queue, outstanding tickets, and timers can grow with the offered load. [Owner loop](../RollCall/Runtime.lean) · [Scheduling measurements](baseline.md)

`Runtime.close` closes ingress and joins the owner. Accepted caller requests drain during normal shutdown. Future alarms and queued actor messages can be abandoned. Outstanding watches resolve with `none`. `Service.close` then closes the job channel and joins its workers, so a blocking adapter can delay shutdown until its IO returns. [Shutdown implementation](../RollCall/Runtime.lean)

## Proof boundary

The Lean kernel checks freshness, equality of the whole world on stale completion, and the conditions under which a local actor invariant holds in every live cell. The native tests exercise sockets, receipt order, timers, worker errors, and shutdown. General refinement of native IO and eventual service under arbitrary load remain open. Addresses and mailboxes last for the local runtime's lifetime. [Checked statements and assumptions](../book/guarantees.md)
