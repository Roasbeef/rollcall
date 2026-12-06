# Effects, replay, and proofs

The proposed behavior has one decision point: `step : State → Event → State × List Command`. Commands describe effects for the interpreter. A test can inspect a command before anything is sent or a timer is armed. In particular, a handler can preserve every state field and still make an error by issuing a cancellation. [Programming model](../docs/design.md#the-programming-model)

| Evidence | First target |
|---|---|
| Property test | Generate reused request IDs, old and current PIDs, and timeout or success events. Inspect both the state and the commands. |
| Deterministic simulation | Choose when a held validation result arrives relative to stop and restart. Record the chosen events and payloads so a failure replays even when the generator changes. |
| Lean theorem | Show that delivering a retired PID’s completion preserves the replacement’s state and mailbox and emits no application commands. Establish the fresh-incarnation premise for reachable worlds. |
| Live conformance test | Drive reconnect over loopback TCP with acknowledgment barriers, release the two results separately, and check the same observable outcomes. |

These are planned checks. The kernel theorem concerns the model. The live test exercises the ownership and ordering decisions in the IO shell. The first useful mutation is to route an old completion by name and see the recorded trace fail. [Implementation sequence](../NEXT.md#build-order) · [Identity example](identity.md)
