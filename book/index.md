# The Roll Call Book

A room has one seat left. Two clients both read “one seat available” before either client records a reservation. Both could walk away with a confirmation. Even if both write the same final count, someone has promised a seat twice.

Give the room its own count and have the clients send it requests. The room handles one request at a time. When the second request reaches the handler, the count already includes the first reservation. A program that owns its state and handles messages this way is an **actor**. Our first room counts occupied seats. Later, a second actor gives us somewhere to send a reply.

You can start here if you know how to call a function and run a command in a terminal. The first exercise uses Lean to evaluate one reservation. You will use the same room to inspect a message waiting for a turn and to prove that every turn leaves at most three seats occupied.

## Which seat did we promise?

Imagine writing the room with a mutex in Rust. Each client takes the lock to read the count, lets it go while arranging payment, then takes it again to confirm the seat. Every access to memory is synchronized. Two clients can still pay for the same seat. To prevent that, you need to decide which single operation claims a seat and what cancellation can undo.

In the first chapters you will run a turn by hand, inspect its mailbox, and prove that the room's count stays within capacity. That proof takes two facts about your handler. The scheduler supplies the reasoning about all the times it might run. Later you will follow work that escapes a single turn. A worker might finish after a reconnect. A caller might spend its last mailbox slot before its reply arrives. You will choose one troublesome ordering, see it fail, then learn when a small search or a proof across several actors can answer the larger question. [First proof](proofs.md) · [Search a protocol](exploration.md)

If you use a coding assistant to draft a proof, try changing the handler after Lean accepts it. Remove the capacity check and build again. The failed obligation tells you exactly which claim the new handler can no longer support. Reading that claim is useful even when someone else wrote the proof.

The native boundary matters here. A filesystem read, socket, or thread can behave in ways a pure Lean function cannot observe by itself. The live chapters record what the owner accepted, feed those decisions back through the executable model, and compare the outcome. That distinction tells you where a kernel-checked theorem ends and where an integration test earns its keep. [Run over TCP](live.md)

## Set up

Install the Lean toolchain manager, Elan, following the [Lean installation guide](https://lean-lang.org/install/). Lake is Lean's build tool. From the project directory it uses the compiler named in `lean-toolchain`. If you need a checkout, run `git clone https://github.com/Roasbeef/rollcall.git` and `cd rollcall` first.

```sh
lake env lean --version
lake build
lake exe demo seats
lake test
```

The first command prints the compiler version, currently 4.36.0. The build checks the library and examples. The seats demo then prints `occupied 3/3` after sending four reservations. Where did the fourth one go? You can answer that by watching the room before and after a turn. The tests open an ephemeral TCP port on loopback. On a machine with restricted socket access, grant local loopback access to the test process.

## Choose a path

Start by evaluating a reservation in [Read a turn in Lean](read-lean.md). The first chapters use the same room throughout. Each chapter names the file to edit and the result you can check. After the room proof, follow a message to a second actor in the [pipeline](pipeline.md).

If you're building a service, start with [Build a file-scanning worker pool](worker-pool.md). You'll connect a pure collector to blocking filesystem calls, see when it is safe to close the service, and use the same distinction between submission and completion in a [pipeline](pipeline.md).

If you already write concurrent systems, try the [retry and permit examples](coordination.md). Each one pairs a familiar race with a theorem you can deliberately break. A network connection adds a harder case. A worker can finish after the actor that requested it has disconnected. Follow that one result through a [supervised restart](reconnect.md), then reproduce the disconnect [on a real socket](live.md).

For the runtime itself, [Actors, threads, and OTP](execution.md) explains which parts execute in parallel. The [guarantee table](guarantees.md) identifies the pure safety theorems, native integration tests, and scheduling measurements.

The book is readable as Markdown. To build a searchable offline edition, install mdBook 0.5.4 and run `mdbook build` at the repository root. Open `target/book/index.html`.
