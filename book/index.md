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

If you know basic Lean structures, pattern matching, and `do` notation, start with [Your first actor](first-actor.md). The proof chapter introduces its two obligations from the same example. For a running service, go directly to [Run over TCP](live.md). If you are evaluating a correctness claim, the [guarantee table](guarantees.md) names the declarations and executable judges.

The book is readable as Markdown. To build a searchable offline edition, install mdBook 0.5.4 and run `mdbook build` at the repository root. Open `target/book/index.html`.
