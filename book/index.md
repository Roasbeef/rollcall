# The Roll Call Book

A peer asks a worker to validate a batch of headers. The connection drops. Its supervisor starts a replacement, and the replacement asks for its own validation. Both requests have number 7. A successful reply is waiting. Which peer may advance its cursor?

You will build up to that question by writing an actor, sending typed messages between actors, and watching the race happen over a real connection. Then you will change the order of events in a deterministic simulator and use Lean to prove a property that holds across schedules.

## Set up

Install the Lean toolchain manager, Elan, following the [Lean installation guide](https://lean-lang.org/install/). Clone the project and run these commands from its root. Lake reads the pinned version from `lean-toolchain`. The runtime uses Lean's standard library.

```sh
lake env lean --version
lake build
lake exe demo seats
lake test
```

Expect Lean 4.36.0, followed by `occupied 3/3` from the demo. The tests open an ephemeral TCP port on loopback. On a machine with restricted socket access, grant local loopback access to the test process.

## Choose a path

If you're learning Lean, start with [Read a turn in Lean](read-lean.md). You'll evaluate a reservation in the editor, watch it pass through a real mailbox, and prove that a fourth reservation cannot overbook the room. You can run every example from the checkout.

If you're building a service, start with [Build a file-scanning worker pool](worker-pool.md). You'll connect a pure collector to blocking filesystem calls, see when it is safe to close the service, and use the same distinction between submission and completion in a [pipeline](pipeline.md).

If you already write concurrent systems, try the [retry and permit examples](coordination.md). Each one pairs a familiar race with a theorem you can deliberately break. Then follow a delayed result through a [supervised restart](reconnect.md) and reproduce it [over TCP](live.md).

For the runtime itself, [Actors, threads, and OTP](execution.md) explains which parts execute in parallel. The [guarantee table](guarantees.md) identifies the pure safety theorems, native integration tests, and scheduling measurements.

The book is readable as Markdown. To build a searchable offline edition, install mdBook 0.5.4 and run `mdbook build` at the repository root. Open `target/book/index.html`.
