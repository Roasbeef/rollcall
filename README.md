# Roll Call

Roll Call is a local actor runtime for Lean 4.36.0. Write a pure handler, run it under a deterministic scheduler or over real sockets, and prove invariants about the same transitions. The library uses Lean's standard library and has no external Lake dependencies.

The reconnect demo exercises the problem that motivated the design. A peer requests validation, disconnects, and restarts under the same name. Both incarnations use request 7. The kernel checks that releasing the old result preserves the replacement's entire scheduler world, including its still-pending work. The loopback test checks that the replacement can process its own reply and advance exactly once.

## Start here

```sh
lake build
lake exe demo reconnect
lake test
```

Install [Elan](https://lean-lang.org/install/) to let Lake select the pinned compiler. Begin with [Your first actor](book/first-actor.md) or read [The Roll Call Book](book/index.md) from the beginning. The [public API reference](book/api.md) covers typed sends and replies, worker jobs, timers, supervision and monitors. The [architecture](docs/architecture.md) and [guarantee table](book/guarantees.md) identify the model, theorems and live assumptions.

## Run a demo

| Command after `lake exe demo` | What to observe |
|---|---|
| `seats` | Four reservation events fit three seats. The same program has a checked capacity invariant. |
| `fan-in` | Two worker jobs return in a barrier-controlled order, 9 then 4. The coordinator and worker have different mailbox types. |
| `reconnect` | A retired ticket drops and a replacement's ticket advances its cursor exactly once. |
| `loopback` | Two real TCP connections exercise the same supervised race and match the pure trace. |
| `deadline` | A request times out and its number is reused within the same incarnation. An application attempt number separates the results. |
| `backpressure` | A full mailbox preserves a held result. Retry succeeds and an immediate duplicate is spent. |
| `explore 42 7 64 /tmp/rc.json` followed by `replay /tmp/rc.json` | Generate choices and replay the recorded inputs independently of the generator. |

## Verify and measure

```sh
python3 scripts/check.py
python3 scripts/mutations.py
lake exe baseline
mdbook build
```

The first command builds, runs the bounded-time native suite, checks the declared theorem dependencies and verifies tutorial excerpts. The mutation run uses temporary copies of the scheduler. The Linux baseline measures parked actors and heartbeat latency under three loads. mdBook 0.5.4 builds a searchable offline edition in `target/book/`. See the [scheduling baseline](docs/baseline.md) for a recorded run and its configuration.

## Use it from another Lake project

Use the same Lean toolchain and add a Git requirement for `rollcall` to `lakefile.toml`. Set `rev` to the exact commit you reviewed.

```toml
[[require]]
name = "rollcall"
git = "https://github.com/Roasbeef/rollcall.git"
rev = "<commit>"
```

Then `import RollCall`. A process can host multiple runtimes. Each allocates its own address scope. PIDs belong to the running process and its runtime lifetime.
