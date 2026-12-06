# Runtime architecture

Roll Call has one owner for each live scheduler world. All actor decisions, mailbox admissions, generation allocations and ticket checks are pure. The owner orders incoming calls against ready turns. IO adapters carry values across that boundary.

```mermaid
flowchart LR
  C[Callers and TCP pumps] --> I[Owner inbox]
  I --> W[Pure World transitions]
  W --> T[Behavior turn]
  T --> W
  W --> O[Committed outputs]
  O --> J[Adapter workers]
  O --> K[Timer agenda]
  J -->|captured ticket and result| I
  K -->|due event| W
  S[Simulation and replay] --> W
  P[Lean theorems] -. about .-> W
```

## Follow one turn

1. An admitted send appends to the incarnation's two-list FIFO mailbox. The empty-to-nonempty transition also enqueues a ready token containing the captured PID.
2. Dispatch removes the oldest ready token and checks the current role binding. A token surviving a stop can be discarded without reading the replacement's mailbox.
3. For a live token, dispatch takes one event and applies the behavior. It allocates tickets for returned jobs and timers, installs the new state and mailbox, and requeues the actor if needed. A proof field tracks the state's reachability and is erased by compilation.
4. Prepared commands submit in handler order. Actor-to-actor sends reenter ordinary bounded admission. The observer sees the dispatch followed by ordered output records. Adapter code can now perform IO. [Pure scheduler](../RollCall/World.lean) · [Handler API](../RollCall/Actor.lean)

## Name and ticket ownership

A directory maps a role to a generation. A dependent hash map holds that role's typed cell. Start and retirement update both maps in one transition. Generation allocation uses a monotonically increasing natural number. The directory carries a proof that every live generation precedes the next allocation. A live PID also carries its runtime's process-local scope.

Each cell owns its mailbox, pending ticket serials, next serial, monitor keys, supervision flag and state. Retiring it removes all those resources together. A held result outside the cell can outlive it. Completion checks the captured PID before consulting the current ticket set. A stale completion therefore returns the same scheduler world. A live but missing ticket reports spent. Full preserves both mailbox and ticket. Successful admission consumes the ticket and enqueues the typed event. [Freshness, consumption and isolation theorems](../RollCall/Proofs.lean)

## Native execution

The live owner alternates opportunities for one caller, one due timer and one actor turn. With no ready actors it waits on ingress or the earliest timer through the standard library. A runtime without work parks its owner. Individual idle actors occupy no thread. Supervision installs one replacement for a designated failed child. Stop discards queued work and monitor notifications travel through a separate control path. A managed service adds a fixed pool of dedicated blocking workers. The TCP pump captures the connection's PID and retains a decoded frame while admission is full. [Live owner and workers](../RollCall/Runtime.lean) · [TCP adapter](../RollCall/TCP.lean)

The scheduler owner must return from each pure handler and observer before it can dispatch again. Ingress, worker backlog, outstanding tickets and timers can grow with offered load. Timeouts do not cancel an IO operation already in progress. The application is responsible for admission limits outside the mailbox, adapter cancellation where needed and externally visible idempotency. [Execution assumptions](../book/guarantees.md)

## Verification

The live recorder captures typed input and receipt pairs in commit order, including actual dispatch identities. Feeding those frames back to the same transitions checks the receipts and reconstructs the world and outputs. [Transition frames](../RollCall/Recording.lean)

The simulator holds environment-owned jobs and virtual timers separately from the pure world. It can deliver an old result after restart, step a queued old envelope, or let a timeout beat a validation. JSON histories capture the actual inputs used by the peer scenario. The same trace reducer accepts user-defined action types and only keeps changes accepted by its replay oracle. The live loopback test compares application-visible submissions, dispatches and monitor notifications with the pure reference, then checks completion outcomes and state. [Simulation](../RollCall/Simulation.lean) · [Trace driver](../Examples/Trace.lean) · [Loopback](../Examples/Loopback.lean)
