# Actor identity and supervision

A logical name answers “who handles this role now?” A typed PID answers “which running instance did I address?” A request ID distinguishes concurrent or successive operations within one instance. The runtime captures the PID when an actor issues work, even if the callback fires after the name changes owners. [Runtime design](../docs/design.md)

In the acceptance example A and B both use request 7. A starts validation and dies. Its supervisor starts B under A’s old name, and B submits its own request 7. Looking up the current name in A’s callback would hand the wrong result to B. Comparing request IDs alone would accept it. The admission check must compare the captured incarnation with the live entry at the point where it can commit delivery. [Acceptance trace](../NEXT.md#acceptance-trace)

A stale drop may be visible in a trace. B’s state, mailbox, and application commands are the observations that must be unaffected. B must still process its own completion. This positive control exposes an implementation that discards valid work along with stale replies. See [effects, replay, and proofs](verification.md).

Live addresses also carry a process-local runtime scope. Within that scope the generation allocator is monotone. Each submitted job or timer receives a serial owned by its cell. The stale-completion theorem preserves the whole scheduler world, including the replacement’s pending serials. An ordinary completion facing a full mailbox can retry its ticket. A managed worker has already reserved its return space. A scoped call can cancel its exact ticket while the actor stays live. [Checked properties](../RollCall/Proofs.lean) · [Model and ownership](../docs/architecture.md)
