# Measure scheduling latency

Suppose a server sends a heartbeat and you use its response to decide whether a peer is still alive. The peer's heartbeat handler has almost nothing to do. It can still answer late if another actor is halfway through a long calculation on the same scheduler thread.

Which delays the heartbeat more, a full mailbox of short messages or a single long turn? The benchmark keeps one actor busy and sends heartbeats to a different actor. Before running it, use the ready queue from [Actors, threads, and OTP](execution.md) to predict where the heartbeat gets a turn.

```sh
lake exe baseline
```

On Linux, the first pair of readings shows resident set size (RSS), the memory the process has in RAM. The benchmark takes the second reading after it starts 2,000 actors and leaves them idle. The difference includes the runtime's tables and the allocator as well as the actor cells.

The next three lines measure delay under load. For each heartbeat, the caller records the time immediately before sending. The observer task records the time when it processes the dispatch output. The sample includes any delay from the committed turn to its observation. Only then does the caller send another. The benchmark collects 200 individual delays for each workload.

| Workload | Mailbox | Work per load turn |
|---|---|---|
| Flood | 128 circulating messages | Requeue one message |
| CPU-heavy | One circulating message | 640,000 arithmetic iterations |
| Chunked | One circulating message | 10,000 iterations |

## Read one result

Sort the 200 delays from shortest to longest. In this benchmark the 100th is the reported p50, or median, and the 198th is the p99, or 99th percentile. A printed p99 of 185 microseconds means that at least 198 of the 200 heartbeats were observed within 185 microseconds of submission. The last two may have waited longer.

In an earlier run that timestamped dispatch on the scheduler owner, p99 was 25 microseconds under the mailbox flood, 1,848 under the heavy turn, and 185 with chunks. The flood left many messages waiting, but the scheduler could run the heartbeat after a short turn. During the heavy turn it had to wait for the calculation to finish. Splitting the calculation gave it more chances to run. Your timings will depend on the machine and its other work. [Recorded run and configuration](https://github.com/Roasbeef/rollcall/blob/main/docs/baseline.md)

The benchmark checks that 64 short chunks produce the same arithmetic result as one heavy turn. The elapsed time printed for a workload covers the collection of 200 heartbeat samples while the load continues. To compare how quickly the two designs finish a given job, you would also have to fix the total amount of work and time it to completion.

**Try it.** Increase the chunk size fourfold and rerun the benchmark. Record the printed p99 and the number of turns needed for the same computation. The [guarantee table](guarantees.md) separates this measurement from the scheduler's safety properties.
