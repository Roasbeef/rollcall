# Runtime design

This is the founding design. The [implemented architecture](architecture.md) and [guarantee table](../book/guarantees.md) describe the current release, including runtime address scopes and preservation of outstanding tickets.

Roll Call targets long-lived protocol processes such as a peer connection, payment attempt, or channel session. Each instance owns its state and handles one event at a time. The first version runs locally on stock Lean 4. Process identity, failure, and observable effects are part of the specification from the start.

## The programming model

A behavior supplies an initial state and a pure function with this shape:

```lean
structure Behavior (State Event Command : Type) where
  init : State
  step : State → Event → State × List Command
```

An actor waiting on a header check stores an explicit pending request in its state. Its command asks a worker to validate the batch and carries the reply address and request ID. The worker returns a typed event. A timeout can arrive first. The handler can therefore be evaluated with ordinary state and event values, including cases that are awkward to arrange over a socket.

The interpreter publishes the next state and ordered commands at the end of a turn. Only then can the shell begin those commands. Command order specifies submission order. External operations may complete in a different order. Time, randomness, and external results that influence the behavior enter through events or recorded input values.

## A name, an incarnation, and a request

A stable name identifies a role, such as a specific remote peer. A typed PID identifies one live incarnation of a role. Use an immutable role key with a message family indexed by role and a monotonically fresh incarnation token. A pure reference implementation can allocate tokens from a runtime-wide natural number counter. The first version scopes PIDs to one runtime lifetime.

A name lookup snapshots the current PID. A command expecting a reply captures that PID when issued. A late callback, timer, or monitor notification retains its original address through queueing and delivery. A restart can reuse the same role and request number. A request ID distinguishes overlapping attempts *within* an incarnation.

## Runtime transitions

| Operation | Specified outcome |
|---|---|
| Spawn or supervised restart | Allocate a fresh PID, install the initial state and an empty mailbox, and bind the role to it. Begin with one-for-one restart for a designated child. |
| Send | Check that the destination incarnation is live and the mailbox has room. Return an explicit admitted, stale, or full outcome. An admitted message carries its destination PID. |
| Dispatch | Claim one turn for that incarnation, consume its oldest admitted event, and publish its next state and commands. Concurrent sends have a recorded admission order. |
| Stop | At a turn boundary retire the PID and its queued work, clear its name binding if still owned, and notify registered monitors once for that incarnation. Already submitted external work may finish later. |
| Complete an effect or fire a timer | Attempt delivery to the captured PID. A stale delivery can add a trace entry, but cannot enqueue on the replacement, invoke its behavior, or produce application commands. |

Make lifecycle events reliable inside the scheduler, independently of capacity in a user mailbox. In the first implementation, a single runtime owner can serialize dispatch, stop, registration, and completion admission. This also resolves the race between checking a PID and looking up its mailbox. A future parallel implementation must preserve that property, including when an old envelope has already entered a shared queue.

## Two interpreters

**Deterministic simulation.** Represent the registry, mailboxes, pending effects, virtual time and supervisor state as data. Enumerate enabled events in a stable order. A seeded driver chooses events and fault outcomes, and records the actual choices, input values, and target incarnations. Replay consumes the recorded choices and reports the first disabled event. Generate protocol data and schedules independently. Shrink a failing history only when replay still reaches the same failure.

**Live execution.** Use the same behavior and, initially, the same admission and lifecycle transitions behind a single ready queue. A ready actor runs a bounded number of messages per turn. Idle actors hold state without occupying a worker. Use Lean async facilities for sockets and timers. Send a validation result back to the scheduler as ordinary data. Blocking adapters and expensive validation may use a bounded worker pool. Supply a controllable validation adapter in integration tests.

A turn budget provides scheduling opportunities between messages. One expensive pure handler can still monopolize a worker. Measure heartbeat latency during mailbox floods and during one expensive handler separately. Transparent yielding within arbitrary native Lean computation is a later runtime experiment. Its semantic constraint is that a paused turn retains exclusive ownership and exposes effects only upon completion.

## What to prove

The first theorem concerns one enabled delivery of a completion to a retired PID after its replacement has started. Project the replacement's state and mailbox before and after the transition and show equality. Also show that the transition emits no application commands. Allow the environment to consume the pending completion and the trace to record its disposition. State the theorem over reachable worlds and establish the fresh-incarnation invariant used by the proof.

This is a safety claim. It allows both a stale drop and forward progress by the replacement on a subsequent valid event. Test both outcomes. The theorem covers the pure transition model. Live trace conformance, adapter tests and latency measurements provide separate evidence about the executable runtime. External work may have effects of its own even when its reply is stale.

## Prior art

The archived Lanes actor runtime is a reference for typed messages, executable semantics, bounded scheduling, and refinement proofs. Roll Call adds incarnation-scoped addressing and makes supervised protocol processes the application abstraction. Compare the current Lanes generic DST and shrinking code before adding a testing dependency. Keep the core build independent of any HTTP or database stack.

- [Archived Lanes actor implementation](https://github.com/tacitresearch/lanes/tree/dfcdc56442246d8ef9bfa84f5691538cb624842f)
- [Lanes extraction rationale](https://github.com/tacitresearch/lanes/issues/701)
- [Generic DST in Lanes](https://github.com/tacitresearch/lanes/blob/604c470dbc15f037409dbf45385e969dc65b01d5/Lanes/Check/Dst.lean)
- [Lean tasks and threads](https://lean-lang.org/doc/reference/latest/IO/Tasks-and-Threads/) and [asynchronous programming](https://lean-lang.org/doc/reference/latest/IO/Async/)
