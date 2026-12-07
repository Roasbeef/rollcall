# Guarantees and assumptions

Suppose you want to rely on a stale result leaving the replacement peer alone. Find `World.stale_after_restart` below. Its statement concerns the pure function that attempts to deliver the old ticket after a supervised restart. The kernel checks the argument for every input that meets the theorem's hypotheses. To see how a socket disconnect reaches that function in a running program, follow the [loopback test](live.md).

If you want to rely on a heartbeat arriving within a millisecond, the evidence is different. A benchmark can tell you which delays occurred in one run. A bound for future runs would also need limits on handler time, incoming work, and pauses by the host. Read each claim together with the assumptions in its row.

| Claim | Evidence | Assumptions and extent |
|---|---|---|
| A live generation is below the next allocation | `World.live_lt_next` | The directory carries the allocation bound as a proof field. |
| A supervised crash installs a fresh PID | `World.crash_rebinds`, `World.restart_fresh` | The supplied PID is registered and its live cell is supervised. |
| Calling `World.complete` for a retired PID preserves the entire scheduler world | `World.stale_complete`, `World.stale_after_restart` | Includes pending tickets, mailbox, registry and ready queue. A bounded worker also releases its own reservation through `World.finishJob`. |
| A bounded job has a reserved reply position, and moving its reply into the FIFO stays within the actor’s return-space limit | `World.admitJob_return_reserved`, `World.finishJob_return_bound` | A registered, live owner and a pending reserved serial. Observing the result also requires the owner to schedule the receiver. |
| An immediate duplicate of an admitted result is spent | `World.complete_once` | Applies with an arbitrary second payload and the post-admission world. |
| A full ordinary mailbox preserves a live pending raw ticket and the whole world | `World.complete_full` | The caller retains the external result. Retry requires a future opportunity for admission. |
| A bounded service stays within its configured outstanding job limit after any scheduler history | `Input.work_bound_after`, `World.dispatch_job_count`, `World.dispatch_jobs_le` | Each dispatched job output adds one reservation. The native service queues only those outputs. |
| Refusal allocates no ticket. Between turns a reservation persists until a matching worker result or abandonment of the retired job | `World.admitJob_full`, `Input.holds_between_dispatches`, `WorkAdmission.release_count` | Restart, mailbox pressure, and completions for other tickets preserve the reservation. |
| A committed handler stays within the command limit | `World.reject_oversized_turn`, `World.emitTurn_committed_within` | An oversized turn consumes its input, preserves the previous application state and reports `turnRejected`. |
| A replacement timer fits at capacity, and cancellation wins against subsequent delivery | `TimerBook.replace_fits`, `TimerBook.arm_bound`, `World.cancelTimer_blocks_delivery` | For a key already present, replacement releases its slot. After successful cancellation every immediate reply or timeout for that ticket is spent. |
| Delivery selects the oldest envelope on the chosen route | `World.deliver_fifo`, `World.eager_refines` | Other routes may overtake it. The eager refinement theorem states its empty-transport and capacity assumptions. |
| Recovery leaves roles outside the affected subtree or sibling set bound to the same PID | `World.crashAt_lookup_outside` | For a managed child, use the roles selected by the forest's recovery decision. |
| A property relating multiple actors is preserved over a permitted scheduler history | `Input.history_invariant`, `Input.projected_invariant` | The client supplies an initial state, an environment input contract and a preservation proof for that contract. |
| An actor-state invariant holds wherever that actor is live | `World.actor_invariant` | The protocol author proves initialization and preservation by every handler event. `Examples.Seats.never_overbooked` is a complete client proof. |
| Swapping two answers preserves the sink total | `Examples.Pipeline.swap_answers` | Two sink turns on arbitrary numbers and an arbitrary starting total. Delivery and eventual completion are separate obligations. |
| An account applies a fresh credit and preserves the entire state on a retry | `Examples.Retry.fresh`, `duplicate`, `retains` | One account retains its list of applied operation IDs. |
| An occupied permit rejects a contender and an old release cannot free a newer grant | `Examples.Permit.busy`, `old_release`, `matching_release` | One local authority during one actor lifetime. The matching release advances the grant number. |
| The loopback reconnect follows the reference trace | `lake exe demo loopback` | One barrier-controlled native TCP schedule with two sockets and a held adapter. |
| The regression suite distinguishes both deliberately incorrect schedulers | `lake exe mutations` | Source mutations in temporary checkouts. The Lean runner checks proof rejection, trace failure, and clean replay. |
| Heartbeat latency under load | `lake exe baseline` | Linux process, offered load and build printed or documented with the measurement. |

## What the live host supplies

The owner serializes world updates and submits committed outputs in order. Callers and workers communicate with it through standard-library channels. Typed addresses survive queueing. The IO layer allocates distinct runtime scopes within the process and reads a monotonic clock. These are implementation obligations checked with integration tests. A machine-checked refinement of arbitrary native IO traces remains open.

Ordinary sends compete for a bounded mailbox. Managed results and system notifications can still enter its FIFO when ordinary sends report full. A bounded service limits outstanding jobs and reserves a return position for each accepted job. Its workers can acknowledge cancellation, and a retired actor's external IO can still finish or have effects.

Ingress capacity, the per-actor timer limit, the per-turn command limit, and the optional in-flight envelope limit cover different resources. A handler constructs its command list before the scheduler checks its length. The asynchronous observer queue and application buffers can grow when consumers fall behind. The unlimited work policy also admits jobs beyond the worker count.

Immediate ticket consumption applies to local mailbox admission. Exactly-once external IO across a crash would require an external protocol such as idempotency keys or a durable outbox. The local runtime has no persistence, distributed addressing, or preemption within a pure handler. Eventual service also depends on finite turns and scheduling opportunities.

## Recheck a claim

```sh
lake build
lake env lean Tests/Axioms.lean
lake test
lake exe mutations
```

The [scheduler proofs](https://github.com/Roasbeef/rollcall/blob/main/RollCall/Proofs.lean) cover restart and completion. The admission proofs also use declarations in `RollCall/World.lean` and `RollCall/WorkAdmission.lean`. The integration tests exercise runtime scope, monitor shutdown, duplicate completion, bounded admission, a real timer, concurrent producers, held work, and actual loopback sockets. A generated schedule can add evidence for an unanticipated ordering. A universal safety claim belongs in a theorem with its assumptions visible.
