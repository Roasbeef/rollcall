# Read the runnable examples

Open an example in a Lean editor and start at the first `/-!` block for the problem it solves. Inside the code, `--` comments explain individual steps as you follow a message or work through a proof. Lake compiles the same files you run from the command line. Start in the repository root.

| Open this file | Follow this question | Run it |
|---|---|---|
| [Seats.lean](Seats.lean) | How can four clients reserve three seats? Follow the count through one turn, then prove the bound. | `lake exe demo seats` |
| [WorkerPool.lean](WorkerPool.lean) | How do four workers report successes and failures to a single collector? | `lake exe demo worker-pool README.md lean-toolchain` |
| [WorkerPool.lean](WorkerPool.lean) | How do two slots handle three files? See the refused path and its result after retry. | `lake exe demo worker-pool-full` |
| [FanIn.lean](FanIn.lean) | How can the second answer arrive first? Follow a typed reply address there and back. | `lake exe demo fan-in` |
| [Pipeline.lean](Pipeline.lean) | How can two stages send results to one sink in either order? | `lake exe demo pipeline` |
| [Retry.lean](Retry.lean) | Why does a late retry leave an account balance unchanged? | `lake exe demo retry` |
| [Permit.lean](Permit.lean) | How can the same client safely acquire, release, and reacquire? | `lake exe demo permit` |
| [Watch.lean](Watch.lean) | What can an old client address after its room restarts? | `lake exe demo watch` |
| [Peer.lean](Peer.lean) | Which attempt does a late validation belong to? Follow request 7 through the handler. | `lake exe demo deadline` |
| [Trace.lean](Trace.lean) | Which scheduling decisions must a trace save? Step through a reconnect. | `lake exe demo record-reconnect /tmp/rc.json` |
| [Races.lean](Races.lean) | Who retains a result when the mailbox fills, the deadline passes, or the peer restarts? | `lake exe demo backpressure` (also try `deadline` and `reconnect`) |
| [Loopback.lean](Loopback.lean) | How can two real sockets reproduce the same order as the simulator? | `lake exe demo loopback` |
| [Benchmark.lean](Benchmark.lean) | How long does a heartbeat wait behind a CPU-heavy turn? | `lake exe baseline` on Linux |
| [TraceCLI.lean](TraceCLI.lean) | How do you save, replay, and shorten a failing trace? | `lake exe demo replay /tmp/rc.json` after recording it |
| [Supervision.lean](Supervision.lean) | Why do siblings restart together, and when do they stop? | `lake exe demo supervision` |
| [Exploration.lean](Exploration.lean) | Which short history strands a caller? Replay it and prove a shared admission bound. | `lake exe demo search` |
| [CommandLimit.lean](CommandLimit.lean) | Can half of a three-command batch escape when the turn quota is two? | `lake exe demo command-limit` |
| [Composed.lean](Composed.lean) | How does a room keep its invariant beside a calculation that yields? | `lake exe demo composed` |
| [Cancellation.lean](Cancellation.lean) | When does a retired client’s worker stop scanning pages? | `lake exe demo cancellation` |
| [Delivery.lean](Delivery.lean) | Can a receiver see 3, 1, 2 while preserving order within each producer route? | `lake exe demo delivery` |
| [ScopedCall.lean](ScopedCall.lean) | Can a late reply complete a replacement call in the same incarnation? | `lake exe demo scoped-call` |
| [Main.lean](Main.lean) | How does Lake route a command to the right demo? | `lake exe demo seats` |

For guided exercises and expected results, open [The Roll Call Book](../book/SUMMARY.md).
