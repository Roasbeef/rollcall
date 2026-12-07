# Runtime architecture

Roll Call gives each actor exclusive ownership of its state and gives one scheduler owner the authority to admit messages, dispatch turns, and retire actors. Follow a validation request from a socket to a committed state update, including the case where the destination restarts while the worker runs. [Scheduler implementation](../RollCall/World.lean) · [Runnable examples](../book/index.md)

## Who owns a result in flight?

An actor owns the *ticket* for a pending validation. A worker owns the computation and its result. The worker can finish after the actor has retired. A raw host returns the ticket to `World.complete`. A managed worker uses `World.finishJob` to settle work credit and deliver its result through the reserved return path.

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
    apply -->|emitTurn and deliver| world
    world -->|FIFO event| handler
    handler -->|state and List Command| world
    owner -->|Output.job| worker
    worker -->|ticket and result| owner
```

`Input.apply` selects the pure transition for each recorded operation. During live dispatch the owner installs the successor world, offers admitted jobs to its managed adapter queue and publishes outputs to a separate observer task. During replay the caller receives the reconstructed outputs as values. [Input and replay](../RollCall/Recording.lean) · [Owner and managed service](../RollCall/Runtime.lean)

| Component | Owns | Handoff |
|---|---|---|
| `Directory` | Live role bindings and the next generation to allocate | `World.lookup` combines the generation with the runtime scope to form a typed PID. |
| `Cell` | Actor state, FIFO mailbox, pending serials, timer slots, reserved return positions and monitor keys | `World.dispatch` runs the behavior and installs the next cell. |
| `World` | Directory, typed cells, ready queue, in-flight envelopes, supervision forest, limits and work reservations | A transition returns a successor world to the native owner or simulator. |
| `Runtime` | Owner and observer tasks, bounded ingress, alarm agenda and watch subscriptions | The owner serializes calls against due timers and ready turns. |
| `Service` | Worker tasks and their job queue | Workers return a ticket and a typed event to the owner. Retirement removes queued assignments and signals execution tokens. The worker returns a result or acknowledges cancellation. |
| `Simulation` | Its world, held external jobs, virtual clock, and timers | The driver chooses when to release a result or fire a due timer. |

## Which Erlang/OTP features carry over?

Roll Call adopts actor-local state, asynchronous messages addressed to a process ID, static supervision forests and one-shot retirement monitors. The directory binds a role to its current incarnation. Each parent specifies one-for-one, one-for-all or rest-for-one restart and a rolling restart budget. A standalone child may use the simpler supervised flag. Ordinary messages and system events share FIFO dispatch. Linked exits, selective receive and distributed processes remain outside the local API. [Actor operations](../RollCall/World.lean) · [Supervision example](../Examples/Watch.lean)

**Scheduling is cooperative at message boundaries.** Many actors share one dedicated Lean thread per runtime. `World.dispatch` takes one event and computes its handler to completion. BEAM-style reductions, mid-handler suspension, and an M:N pool for actor turns would require different execution machinery. The OS can preempt the owner thread, but only that owner can dispatch another actor in its runtime. [Dispatch](../RollCall/World.lean) · [Owner loop](../RollCall/Runtime.lean)

A four-worker `Service` has one owner and four dedicated adapter workers. Four blocking jobs can overlap while actors continue to process messages on the owner. A separate dedicated task handles user observers and recordings in commit order. The host application and Lean IO facilities can have threads of their own. [File pool](../Examples/WorkerPool.lean) · [Worked scheduler trace](../book/execution.md)

## Startup and supervision

`Service.start` starts the owner and manages blocking workers. A host with its own executor can call `Runtime.start` directly and route the job outputs itself.

```mermaid
sequenceDiagram
    participant S as Service.start
    participant R as Runtime.startWithLimits
    participant O as Runtime.loop
    alt workers is zero
        S-->>S: IO.userError
    else workers available
        S->>R: start with mailbox capacity, work policy and observer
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

A forest validates its depth-first declaration order before it starts any member. A child failure selects siblings according to its parent's strategy. Retirement runs in reverse declaration order and startup in forward order. An exhausted budget escalates the failure. Recovery uses virtual time in simulation and records a monotonic timestamp in the native scheduler. [Supervision forest](../RollCall/Supervision.lean) · [Recovery walkthrough](../book/supervision.md)

A stop addressed to an already retired PID leaves its successor alone. Stopping a live actor discards its mailbox and returns a down notification for each registered monitor key. A restarting crash installs a fresh cell before the ordered callback observes the retirement. Actor monitors enqueue a typed exit event for a surviving watcher. A registered `Runtime.watch` resolves for the old PID. [Retirement and restart](../RollCall/World.lean) · [Watch registration](../RollCall/Runtime.lean)

## From mailbox admission to a worker job

1. **Admit the input.** `TCP.runConnection` decodes an event for the captured connection PID. `Runtime.send` submits the request to the owner. `World.send` checks the PID and mailbox capacity. The pump returns on a stale PID and retries a full mailbox with the same decoded event. EOF and transport failure take the pump through its finalizer, which calls `Runtime.crash` on that captured PID. [TCP pump](../RollCall/TCP.lean)
2. **Claim a turn.** Admission adds a ready token when the mailbox changes from empty to nonempty. A turn removes the oldest token and rechecks its PID before consuming an event. A token queued before a stop can therefore be discarded while the replacement's mailbox stays intact. `admitted` acknowledges the earlier mailbox write. [Ready queue and dispatch](../RollCall/World.lean)
3. **Commit the handler's decision.** `Behavior.step` computes the new state and ordered commands. An oversized result consumes the input and emits `turnRejected` with the old application state intact. An accepted turn reserves work and timer tickets, installs the cell, and emits commands in order. `Turn.ask` builds an outgoing message with the sender's current PID as its reply address. [Commands and behavior](../RollCall/Actor.lean) · [Command preparation](../RollCall/World.lean)
4. **Run the job.** `Service.start` forwards each `Output.job` to the worker queue. A worker runs the application adapter, converts an IO exception to an event with `onError`, and submits the captured ticket together with the event. Two jobs issued in order can finish in either order. [Managed workers](../RollCall/Runtime.lean) · [Fan-in example](../Examples/FanIn.lean)

## Bounded work admission

Four worker threads can run four adapters at once. A single turn can offer many more jobs than there are workers, up to its configured command limit. Pass `(admission := .bounded limit onFull)` to `Service.start` to cap outstanding jobs across every actor in the service. The owner reserves one slot before it publishes each `Output.job`. At capacity it emits `Output.jobFull` with the issuer and the refused job, allocates no ticket, and proceeds to the next command. The pure `onFull role jobs` builder produces one typed event for the issuer containing all refusals from that turn. Its handler chooses when to retry. The default policy is `.unlimited`. [Service API](../book/api.md) · [File pool walkthrough](../book/worker-pool.md)

A reservation covers queue wait and adapter execution. Accepted managed work has return admission into its live issuer's FIFO. A bounded service tracks return positions so an actor with unconsumed results can also saturate its work capacity. On retirement, the owner discards queued jobs for that PID and settles their reservations. Running work keeps its credit until the worker reports a result or acknowledges cancellation. A timer or a repeated completion cannot release another job's slot. [Reservation keys and proofs](../RollCall/WorkAdmission.lean) · [Restart, retry and shutdown tests](../Tests/WorkAdmission.lean)

`World.dispatch_job_count` relates the outstanding count to the actual job outputs in a turn. `Input.work_bound_after` proves the original limit holds after any finite scheduler history. Together, they check admission across multiple producers, regardless of completion order or supervised restarts. [Dispatch proof](../RollCall/World.lean) · [History proof](../RollCall/Proofs.lean)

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
    full -->|raw host retains result and retries| complete
```

`World.complete` returns the original scheduler world on both `stale` and `full`. A managed worker reports through `World.finishJob`, which settles a reservation in bounded mode. Its stale result can free the old job's slot while preserving the replacement actor. A live pending job's result uses return admission even when ordinary sends report full. An admitted completion consumes its serial even if the actor has yet to handle the event. An immediate duplicate reports `spent`. [Completion transition](../RollCall/World.lean) · [Isolation, retry, and duplicate proofs](../RollCall/Proofs.lean)

A timeout within a *live* incarnation is a different race. The scheduler may admit the original validation after its timeout and retry. The raw peer example uses an application attempt number for this decision. An actor-to-actor `Turn.call` shares one ticket between the reply and the deadline. Replacing the key invalidates the previous attempt before either event can be admitted. [Calls and timers](../book/calls-and-timers.md) [Peer behavior](../Examples/Peer.lean) · [Deadline demo](../Examples/Races.lean)

## Who owns a timer or a call?

The cell owns the reservation. The interpreter owns the clock and the pending alarm. Each reservation contains its serial and an optional key. Reusing a key removes the old serial from the pending set before allocating the new one. A successful call publishes a deadline and sends its typed reply reference to the callee. If no slot is available it publishes a refusal and omits the request. On arrival a reply passes through the same ticket check as its timeout. Whichever enters the mailbox first consumes the serial. [Worked race](../book/calls-and-timers.md) · [Timer book and proofs](../RollCall/Timers.lean)

The native owner uses a sorted list of alarms. It filters the list against live timer reservations after a commit, which removes deadlines for cancelled calls and retired actors. This representation makes cleanup and tie ordering explicit. Insertion and cleanup can scan all outstanding alarms across the runtime, even though each actor has its own cap. The simulator retains virtual due times so a driver can choose between eligible timers deterministically. [Owner agenda](../RollCall/Runtime.lean) · [Virtual clock](../RollCall/Simulation.lean)

## Recording a native run

`Runtime.commit` records the typed scheduler input and its receipt, including the actual dispatched role and generation for a turn. `replayFrames` starts with the original scope, capacities, limits and refusal policy, reapplies each input, and compares the computed receipt at each step. The TCP test also compares the reconstructed outputs and final peer state. A deliberately altered receipt must fail at the first frame. [Native recording](../RollCall/Recording.lean) · [Loopback comparison](../Examples/Loopback.lean)

The simulation driver can also choose a new history. Its environment tracks external jobs separately from the actor's pending serials, so it can release a genuinely issued job after a crash. The peer scenario stores its chosen actions as JSON for replay and shrinking. A driver can use `emitTurn` to leave envelopes in flight, then `deliver` to select the oldest envelope on a route. The native owner eagerly delivers pending envelopes after each turn. [Bounded search](../book/exploration.md) [Simulation](../RollCall/Simulation.lean) · [Peer trace actions](../Examples/Trace.lean)

## Execution and shutdown

| Execution context | State or resources it may change |
|---|---|
| Scheduler owner | Current world, alarm agenda, watch table and worker assignment queue. It serializes mutations and enqueues ordered callbacks. |
| Observer task | Runs user output and frame callbacks in commit order. A slow callback delays later observations. |
| Adapter worker | The job it took, its cancellation token and its computed result. It submits completions through the owner. |
| Connection pump | The socket read and decoded event awaiting admission. The caller manages the connection task. |
| Caller | Request and watch handles. A state read runs a pure projection on the owner. |

Each pass through `Runtime.loop` gives one queued request, one due timer, and one ready token an opportunity, in that order. Idle actors occupy no worker. A long pure handler can still delay everyone sharing the owner until that turn returns. Mailbox capacity applies per actor, and bounded work admission applies across the service. The native ingress capacity defaults to 256, the per-actor timer cap to 64, and the turn command limit to 256. An optional transit limit bounds in-flight envelopes. A handler can allocate temporary memory before it returns. An explicit observer or recorder owns a lossless FIFO on a separate task. The FIFO can grow when callbacks cannot keep pace. Omitting both hooks skips this queue and its task. [Owner loop](../RollCall/Runtime.lean) · [Scheduling measurements](baseline.md)

`Runtime.close` closes ingress and joins the owner. Accepted caller requests drain during normal shutdown. Future alarms and queued actor messages can be abandoned. Outstanding watches resolve with `none`. Shutdown discards queued assignments and signals running workers. `Service.close` joins workers, so an adapter that ignores cancellation can delay shutdown until its IO returns. From a separate caller, `joinObservers` waits for remaining callbacks after close. [Shutdown implementation](../RollCall/Runtime.lean)

## Where to improve the runtime

The following are proposed changes. Each has a workload that would expose the problem and a check that would catch an incorrect implementation.

1. **Measure admission under sustained load.** Hold worker count fixed and vary the work limit and batch size. Record throughput, refused requests, outstanding jobs, return positions awaiting dispatch, and resident memory. Compare a burst from one producer with interleaved requests from several actors. The capacity theorem permits a busy producer to claim the next free slot every time. These workloads can show whether producers need an explicit fairness policy. [Bounded work admission](#bounded-work-admission) · [File pool](../Examples/WorkerPool.lean)
2. **Measure long turns and cooperative slices.** Record turn duration and time spent waiting in the ready queue on the live host. Keep timing out of pure state. The heartbeat benchmark already compares 640,000 iterations in one turn to 10,000 per turn. The [chunking protocol](../RollCall/Chunking.lean) stores progress in a cursor and proves that completed slices agree with uninterrupted evaluation. Measure scheduling delays across slice sizes and the overhead for a fixed total workload. [Benchmark](../Examples/Benchmark.lean) · [Recorded measurements](baseline.md)
3. **Specify what a parallel owner must preserve before adding threads.** A prototype could shard independent roles across owners. Give sends, cross-shard replies, and retirement a precise point at which they take effect. Exercise the difficult case first: an old worker finishes while another shard replaces its owner. Require every committed history to have a legal ordering in the reference `World`, including identical receipts and untouched replacement tickets. Measure independent actors and contended actors separately to see when extra owners pay for coordination. A native handler that never returns would still need separate support for mid-turn preemption. [Replay semantics](../RollCall/Recording.lean) · [Restart isolation](../RollCall/Proofs.lean)

## Proof boundary

The Lean kernel checks freshness, equality of the whole world on stale completion, and the conditions under which a local actor invariant holds in every live cell. The native tests exercise sockets, receipt order, timers, worker errors, and shutdown. General refinement of native IO and eventual service under arbitrary load remain open. Addresses and mailboxes last for the local runtime's lifetime. [Checked statements and assumptions](../book/guarantees.md)
