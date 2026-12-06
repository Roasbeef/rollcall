# Local scheduling baseline

Run `lake exe baseline` with the pinned Lean 4.36.0 native compiler on Linux. This sample used an x86-64 Cloud executor reporting an AMD EPYC 9V74 and Linux 6.18.64. It used one owner, zero adapter workers, mailbox capacity 128 and 200 heartbeat samples per workload. The load actor stays runnable. The heartbeat producer keeps one request outstanding and timestamps submission through observed dispatch with the monotonic clock.

| Load | Messages circulating | Arithmetic iterations per turn | Elapsed for 200 | p50 | p99 |
|---|---:|---:|---:|---:|---:|
| Mailbox flood | 128 | 0 | 2 ms | 7 µs | 25 µs |
| CPU-heavy turn | 1 | 640,000 | 303 ms | 1,460 µs | 1,848 µs |
| Chunked turn | 1 | 10,000 | 10 ms | 26 µs | 185 µs |

Process RSS rose from 65,816 to 69,924 kB after parking 2,000 actors. The difference includes the allocator, directories and process state. The benchmark checks that 64 chunks produce the same arithmetic result as one heavy turn. In this sample the shorter turn reduced the delay seen by a competing heartbeat. Wall time for the sample measures heartbeat collection under continuous load. It does not measure the time to finish a fixed workload.

These are single-run observations. Repeat on the intended host with representative handlers and offered traffic. [Benchmark source](../Examples/Benchmark.lean) · [Scheduling tutorial](../book/scheduling.md)
