# Local scheduling baseline

Run `lake exe baseline` with the pinned native compiler on Linux. The load actor stays runnable while a heartbeat producer keeps one request outstanding. Each workload below used one owner, zero adapter workers, mailbox capacity 128, Lean 4.36.0, and 200 heartbeats. The benchmark checks that 64 shorter turns compute the same arithmetic result as one heavy turn.

## Observing from a separate task

In the December 7 runtime review, the native benchmark measured from immediately before the send through the observer receiving the committed dispatch. The sample includes time waiting for the observer. The process also parked 2,000 actors, increasing its measured RSS from 67,488 to 69,572 kB.

| Load | Messages circulating | Arithmetic iterations per turn | Elapsed for 200 | p50 | p99 |
|---|---:|---:|---:|---:|---:|
| Mailbox flood | 128 | 0 | 11 ms | 39 µs | 318 µs |
| CPU-heavy turn | 1 | 640,000 | 334 ms | 1,519 µs | 3,629 µs |
| Chunked turn | 1 | 10,000 | 15 ms | 57 µs | 179 µs |

The same observer saw a 3.63 ms p99 behind the long turn and 0.18 ms with smaller turns. This workload measures heartbeat delay under continuous load. Completion time for a fixed amount of application work would need a separate measurement.

## Earlier owner-thread measurement

The original benchmark timestamped dispatch on the owner itself. The x86-64 Cloud executor reported an AMD EPYC 9V74 and Linux 6.18.64.

| Load | Messages circulating | Arithmetic iterations per turn | Elapsed for 200 | p50 | p99 |
|---|---:|---:|---:|---:|---:|
| Mailbox flood | 128 | 0 | 2 ms | 7 µs | 25 µs |
| CPU-heavy turn | 1 | 640,000 | 303 ms | 1,460 µs | 1,848 µs |
| Chunked turn | 1 | 10,000 | 10 ms | 26 µs | 185 µs |

Process RSS rose from 65,816 to 69,924 kB after parking 2,000 actors. The difference includes the allocator, directories and process state. The benchmark checks that 64 chunks produce the same arithmetic result as one heavy turn. In this sample the shorter turn reduced the delay seen by a competing heartbeat. Wall time for the sample measures heartbeat collection under continuous load. It does not measure the time to finish a fixed workload.

These are single-run observations. Repeat on the intended host with representative handlers and offered traffic. [Benchmark source](../Examples/Benchmark.lean) · [Scheduling tutorial](../book/scheduling.md)
