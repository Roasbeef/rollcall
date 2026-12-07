# Implementation handoff

Start with [the runtime design](docs/design.md). The original implementation sequence below is preserved for context. The local runtime now executes the supervised peer race, replays it, and checks the isolation theorem. See the [current architecture](docs/architecture.md), [book](book/index.md), and [verification commands](README.md#build-and-verify). Stock Lean 4 and a local runtime are the intended starting point.

## Acceptance trace

Use a small synthetic protocol with a sync cursor. The validation adapter accepts a request and lets the driver release its completion on demand.

1. Start a supervisor and spawn peer A under name P. Give A a header batch for request 7. Capture validation ticket tA addressed to A.
2. Stop A while validation is in flight. Observe one down notification for A. Restart the child as B under P. Assert that name lookup returns B and that A and B have different PIDs.
3. Give B a batch using **the same request number 7**, and hold its validation ticket tB. Snapshot B's state, mailbox, and emitted commands.
4. Release tA with a successful validation result. Observe a stale delivery. B's state and mailbox equal the snapshot, B still has request 7 pending, and this delivery emits no application commands.
5. Release tB. B advances its cursor exactly once. This positive control catches an implementation that silently discards all completions.

Run that trace in the pure interpreter. Then exercise the same behavior using loopback TCP, a reconnect, and explicit adapter barriers. Use a deadline to bound a failing test. Drive the ordering with acknowledgments from spawn, stop, and ticket capture, so the test remains meaningful on a slow machine.

## Build order

1. **Model and example.** Initialize a Lake project, pin the Lean toolchain, and expose a `RollCall` namespace. Implement typed PIDs, the name registry and incarnation allocator, one mailbox per live PID, and the pure transition returning state and commands. Write the peer example and the fixed acceptance trace. A small closed protocol family is sufficient for the first demonstrator.
2. **Lifecycle and proof.** Implement one-for-one restart and a monitor that observes the old PID. Serialize stop and completion admission through the same reference transition. Prove incarnation freshness across restart and stale-reply isolation for the replacement. Check the emitted command list as well as state and mailbox. Compile the proofs and inspect theorem dependencies with `#print axioms`.
3. **Generative tests and replay.** Generate batches, reused request IDs, timeout events, restart points and completion orders. Expose both seed-driven execution and replay from a serialized trace. Cover completion before stop, between stop and restart, and after restart. Intentionally route a completion through the current name binding in a temporary mutation. The regression suite should detect it, and its minimized trace should replay after restoring the correct implementation as a passing regression.
4. **Live shell.** Use a serialized scheduler owner for the first cut, bounded admission with explicit feedback, and a small asynchronous socket adapter. Ensure the callback captures the issuing PID. Run the loopback test and compare the application-visible events with the reference semantics. Keep scheduler choices and blocking IO out of the pure behavior.
5. **Scheduling baseline.** Record worker configuration, queue capacities, run length and offered load. Measure resident memory for parked peers and heartbeat p50/p99 under a mailbox flood and a CPU-heavy turn. Compare bounded chunks with an unsplit turn under the same workload. Use these results to decide whether deeper scheduler work is justified.

## Current status

All five initial milestones have runnable entry points. Build with `lake build`, check the model and live TCP trace with `lake test`, audit theorem dependencies with `lake env lean Tests/Axioms.lean`, check the deliberate regressions with `lake exe mutations`, and measure scheduling with `lake exe baseline`.

Static supervision forests now support one-for-one, one-for-all, rest-for-one and restart budgets. Actors can monitor another incarnation and issue typed timed calls. The pure transport exposes delivery order for bounded exploration. Distributed PIDs, durable mailboxes and preemption within a native handler remain separate design questions. A future parallel scheduler also needs a refinement argument for its ordering of live transitions. [Proof boundary](book/guarantees.md)

Run the [scoped call](Examples/ScopedCall.lean) with `lake exe demo scoped-call` to hold a reply in transit across a retry. For the assumptions behind composing actors and yielding between pure computation slices, read [Composition](book/composition.md).

The [file pool](Examples/WorkerPool.lean) exercises service-wide bounded work admission. Run `lake exe demo worker-pool-full` to see saturation and retry. Next, measure how the limit affects competing producers and throughput. The [runtime roadmap](docs/architecture.md#where-to-improve-the-runtime) also covers long turns in the [heartbeat benchmark](Examples/Benchmark.lean) and the [reconnect regression](Examples/Trace.lean) a parallel scheduler would have to preserve.
