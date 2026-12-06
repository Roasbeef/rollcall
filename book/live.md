# Run over TCP

```sh
lake exe demo loopback
```

The demo opens a server on an ephemeral loopback port and connects a real client. One byte carries a batch height. Reading exactly one byte makes the frame independent of how TCP segments the stream. A general protocol should supply its own decoder and retain incomplete frames across reads.

Follow `Examples/Loopback.lean` from `connect` to `run`. Each accepted connection gets an immutable PID. `TCP.runConnection` decodes one event at a time and sends it to that PID. If the actor's mailbox fills, the pump retains the decoded event and retries. This pauses subsequent reads on the connection. EOF or a decoder exception fails the captured incarnation. Supervision can then install a fresh one.

## Reproduce the reconnect

1. Capture A's validation ticket before shutting down the first client's write side.
2. Wait for the server-side pump to observe EOF and finish supervision. Connect again using B's PID and send the second batch.
3. Wait until B's distinct ticket exists. Release A's ticket and compare the entire application view of B. Release B's ticket and wait for the validated event to dispatch.
4. Compare the ordered dispatch, job, and monitor observations with the pure trace. Check separately that the old release returned `stale`, the new one returned `admitted`, and B advanced once.

The barriers establish the order. The test suite has an outer deadline to turn a missing notification into a failed run. The six matching observations exercise a particular live execution. The test also replays the complete native scheduler recording from an empty world and compares the resulting state and outputs. The [proof chapter](proofs.md) explains the larger set of pure worlds covered by the kernel.

## Connect a real adapter

Use `Runtime.start` when your host already manages IO or needs to hold tickets, as this demo does. Its observer receives committed `Output.job` values in submission order. Enqueue each job on the host's executor and return promptly. Calling the same runtime synchronously inside that observer would wait on the scheduler that is executing the observer.

Use `Service.start` for a blocking validation function. Supply the job runner and a pure function mapping an IO exception to a typed failure event. A fixed worker pool completes tickets through the scheduler. It computes a result once and retains it across mailbox pressure. The [file-scanning worker pool](worker-pool.md) shows the complete setup, including the caller that waits for the final dispatch.

Use `try … finally` to close the runtime or service. Close rejects new calls, joins the owner, and resolves outstanding watch tasks. Future timers and queued actor messages may be abandoned. Supervision handles an explicit crash or a reported transport failure. A fatal process failure ends the local runtime. Service shutdown also joins the workers. A blocking adapter has to return for that join to finish. Use a protocol acknowledgment before shutdown when completed application work matters to the caller.

**Try it.** Send two one-byte frames without closing the socket in between. Observe how both target the same PID. Then close and reconnect. The first validation may still finish, but its ticket cannot address the new generation.
