# Run over TCP

In the simulator you chose the moment when A crashed. On a real connection the server has to learn that the client has gone away. The following demo opens two connections on the same machine, one for A and one for B. It uses TCP (Transmission Control Protocol), which carries an ordered stream of bytes. The two clients send one byte each, first 40 and then 80, so you can follow the same heights through the live run.

```sh
lake exe demo loopback
```

The server listens on the loopback address, `127.0.0.1`, and lets the operating system pick an available port. When the first client sends 40, the server reads the byte and constructs the event `.batch 7 40`. Reading one byte is sufficient because this demo encodes an entire height in a byte. A protocol with longer messages needs a decoder that can retain a partial message until more bytes arrive.

Follow `Examples/Loopback.lean` from `connect` to `run`. Each accepted connection gets an immutable PID. `TCP.runConnection` decodes one event at a time and sends it to that PID. This loop is called the connection pump. If the actor's mailbox fills, the pump retains the decoded event and retries before reading another byte.

When the client closes its write side, the server eventually reads end-of-file (EOF). The pump reports a crash for the PID it received at connection setup. A decoder exception takes the same path. Because this actor was started with supervision enabled, the runtime installs a replacement.

## Reproduce the reconnect

1. Capture A's validation ticket before shutting down the first client's write side.
2. Wait for the server-side pump to observe EOF and finish supervision. Connect again using B's PID and send the second batch.
3. Wait until B's distinct ticket exists. Release A's ticket and compare the entire application view of B. Release B's ticket and wait for the validated event to dispatch.
4. Compare the ordered dispatch, job, and monitor observations with the pure trace. Check separately that the old release returned `stale`, the new one returned `admitted`, and B advanced once.

The test never has to guess how long a disconnect takes. After closing the first client's write side, it waits for A's pump to finish. That wait establishes that the crash has been processed before the test looks up B. Once B has issued its own ticket, releasing A's result tests whether B keeps that ticket.

The matching observations include both batch turns, both job submissions, A's retirement and monitor notification, and the turn that handled B's result. The test also replays the complete native scheduler recording from an empty world and compares the resulting state and outputs. The [reconnect chapter](reconnect.md) explains the theorem for every supervised replacement meeting its hypotheses.

## Connect a real adapter

Use `Runtime.start` when your host already manages IO or needs to hold tickets, as this demo does. Its observer receives committed `Output.job` values in submission order. Enqueue each job on the host's executor and return promptly. Callbacks run in commit order on a separate observer task and can submit ordinary calls back to the runtime. Supplying either callback starts a dedicated consumer. Its FIFO keeps every selected observation or recording frame, so a callback that falls behind can grow the backlog in memory. Keep callbacks short and sustain the event rate when enabling lossless recording. With both hooks omitted, the runtime skips the consumer and the per-event handoff. From a separate caller, use `rt.flushObservers` to wait for earlier callbacks before reading a live recording.

Use `Service.start` for a blocking validation function. Supply the job runner and a pure function mapping an IO exception to a typed failure event. A fixed worker pool completes tickets through the scheduler. The owner accepts a managed result into its live issuer's FIFO through reserved return admission. Retirement can cancel queued work or produce a stale disposition for a late result. The [file-scanning worker pool](worker-pool.md) shows the complete setup, including the caller that waits for the final dispatch.

Use `try … finally` to close the runtime or service. Close rejects new calls, joins the owner, and resolves outstanding watch tasks. If the application needs to finish specific work, wait for its acknowledgment before closing. Shutdown may abandon future timers and queued messages. A service also signals its cancellation-aware adapters and joins its workers. A running adapter must return for this join to finish. Call `rt.joinObservers` after close to wait for pending user callbacks.

**Try it.** Send two one-byte frames without closing the socket in between. Observe how both target the same PID. Then close and reconnect. The first validation may still finish, but its ticket cannot address the new generation.
