# Wiki log

## [2026-12-06] ingest | Initial runtime design and handoff

Seeded pages on [actor identity](identity.md), [verification](verification.md), and [runtime choices](runtime.md) from the [source register](../raw/README.md). Recorded stale-reply isolation as a proposed theorem and scheduler fairness as an open measurement question. [Index](index.md)

## [2026-12-06] query | Executable scheduler and reconnect proof

Updated [identity](identity.md), [runtime](runtime.md), and [verification](verification.md) with executable evidence. The stale theorem now covers the whole scheduler world, including pending tickets. Added the [book](../book/index.md), [native trace](../Examples/Loopback.lean), and [scheduling baseline](../docs/baseline.md) as entry points.

## [2026-12-06] query | Verification and architecture walkthrough

The [README](../README.md) connects the reconnect trace to the room invariant and a runnable retirement watch. The [architecture](../docs/architecture.md) follows admission, dispatch, ticket completion, and native replay. The [test driver](../Tests/Main.lean) and [mutation runner](../Tests/Mutations.lean) run through Lake.

## [2026-12-06] query | OTP, workers, and scheduling

Documented the single owner, message-sized turns, dedicated adapter workers, and supervision scope in [runtime choices](runtime.md). The [worked examples](../Examples/README.md) and [runtime proposals](../docs/architecture.md#where-to-improve-the-runtime) connect those choices to observable workloads and proof obligations.

## [2026-12-06] query | Service-wide bounded work admission

Recorded the reservation lifetime and behavior at capacity in [runtime choices](runtime.md). The [scheduler proof](../RollCall/Proofs.lean) bounds outstanding jobs across a history. The [file pool](../book/worker-pool.md) shows refusal and retry, and the [runtime tests](../Tests/WorkAdmission.lean) cover a saturated restart and shutdown.

## [2026-12-06] ingest | Learning Lean through a running actor

The [book](../book/index.md) follows one room from a handler expression through a [paused mailbox](../book/mailbox.md) to its [occupancy proof](../book/proofs.md). Later, the [deadline exercise](../book/deadlines.md) runs the same request in two delivery orders. Both exercises appear in compiled Lean examples. The [source register](../raw/README.md) records the technical-writing guide used for the revision.

## [2026-12-07] ingest | Runtime backpressure and recovery

Recorded how an admitted worker returns to a full mailbox, how a refusal becomes a pure actor event, and how retirement signals workers. Linked the executable search and shared-reservation proof to the verification guide. The [architecture](../docs/architecture.md), [native tests](../Tests/Main.lean), and [kernel audit](../Tests/Axioms.lean) track the implementation.
