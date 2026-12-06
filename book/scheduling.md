# Measure scheduling latency

An idle actor owns state and a mailbox. The process has one scheduler owner for the runtime. When a mailbox becomes nonempty, the scheduler appends a ready token. It dispatches one message, then appends the token again if that incarnation still has work. A stale ready token costs a scheduling opportunity and invokes no handler.

This gives other ready actors a chance *between* turns. An expensive pure computation still occupies the owner until the handler returns. Offload it to an adapter worker or split it into messages with an explicit intermediate state when latency matters.

```sh
lake exe baseline
```

The Linux benchmark records process RSS before and after parking 2,000 actors. Next a heartbeat measures time from caller submission to dispatch using the monotonic clock. There is one heartbeat in flight. Each workload produces 200 measurements on a continuously runnable load actor. The run prints run length and nearest-rank p50 and p99 in microseconds.

| Workload | Mailbox | Work per load turn |
|---|---|---|
| Flood | 128 circulating messages | Requeue one message |
| CPU-heavy | One circulating message | 640,000 arithmetic iterations |
| Chunked | One circulating message | 10,000 iterations |

The benchmark checks that 64 chunks yield the same accumulator as one heavy computation. The heartbeat slices the same work at different points. Treat each latency measurement as a property of that build, machine, and workload. A fairness or deadline theorem would also need assumptions about handler termination, arrival rate, and host scheduling.

**Try it.** Increase the chunk size fourfold and rerun the benchmark. Record the printed p99 and the number of turns needed for the same computation. The [guarantee table](guarantees.md) separates this measurement from the scheduler's safety properties.
