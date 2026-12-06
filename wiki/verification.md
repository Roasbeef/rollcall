# Effects, replay, and proofs

The behavior computes its next state and ordered commands. Dispatch installs the committed cell before submitting these commands. A completion uses a different transition whose result type contains only the new world and admission outcome. [Pure transitions](../RollCall/World.lean)

| Evidence | Implemented check |
|---|---|
| Kernel proof | A stale completion returns the identical world, preserving pending effects as well as state and mailbox. Supervised restart establishes the required mismatch. The module also proves a generic local invariant rule, full retry preservation and immediate duplicate suppression. [Theorems and assumptions](../book/guarantees.md) |
| Recorded exploration | Independent input and scheduling seeds generate histories. The suite encodes and decodes 256 histories of 64 choices and checks observation equality. [Executable suite](../Tests/Main.lean) |
| Mutation | Routing by current name and erasing a current ticket by old serial both break the proof. The reduced failing histories replay against the original executable. [Mutation runner](../Tests/Mutations.lean) |
| Native conformance | Acknowledged ticket capture, socket EOF, supervision and a second real TCP connection reproduce the trace. The suite compares six ordered observations plus release outcomes and final state. [Loopback test](../Examples/Loopback.lean) |

External IO and scheduling remain part of the live trust boundary. The local model and the native host share the admission and lifecycle functions. [Architecture](../docs/architecture.md) · [Execution assumptions](../book/guarantees.md)
