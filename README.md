# Roll Call

Roll Call is a local actor runtime for Lean. A protocol author writes a pure function that handles one event and describes what to do next. The same function runs behind a TCP connection, in a simulator where you choose which event happens next, and in a Lean theorem about every reachable actor state. The project uses Lean 4.36.0 and its standard library.

## Why an actor needs more than a name

A peer asks a worker to validate request 7, then disconnects. Its supervisor starts a replacement under the same name. The replacement also issues request 7. When the old worker finishes, its result has the right Lean type, peer name, and request number. Delivering it to the current peer would advance the wrong cursor.

Roll Call gives each running actor an *incarnation*, identified by a typed process ID (PID). A job captures its owner's PID when the actor issues it. One scheduler owner orders retirement, restart, and completion, so the identity check and mailbox admission happen in the same transition. Lean proves that releasing the old ticket leaves the entire scheduler world unchanged. That includes the replacement's pending ticket, which it still needs to make progress. [Architecture](docs/architecture.md) · [Theorem and assumptions](book/guarantees.md)

With [Elan](https://lean-lang.org/install/) installed, try the race from the checkout:

```sh
lake exe demo reconnect
```

The trace ends with these observations:

```text
release 0/0 RollCall.Delivery.stale
release 1/0 RollCall.Delivery.admitted
dispatch 0/1 Examples.Peer.Event.validated { number := 0, request := 7 } 80
replacement cursor=80 commits=1 pendingTickets=0
```

In the release lines, `0/0` and `1/0` are generation and ticket serial. Each incarnation issued its first job. Run `lake exe demo loopback` to drive the same race over two TCP connections and replay the recorded scheduler decisions. [Reconnect walkthrough](book/reconnect.md) · [Loopback test](Examples/Loopback.lean)

## Write a handler and prove its bound

A room with three seats can receive reservations from several clients. Give the room ownership of its occupancy count. Each turn handles one event, so the capacity check and the update see the same count.

<!-- source: Examples/Seats.lean#model -->
```lean
inductive Event where
  | reserve | release  -- Each constructor is a complete message for the room.
  deriving Repr

abbrev protocol : Protocol Nat := ⟨fun _ => Nat, fun _ => Event, fun _ => Empty⟩

def rooms : Program protocol := fun r => Behavior.on (r := r) 0 fun event => do
  -- Both branches update the count for room r in a single turn.
  match event with
  | .reserve => modify fun occupied => min 3 (occupied + 1)
  | .release => modify fun occupied => occupied - 1  -- On Nat, 0 - 1 is 0.
```

Here the role type is `Nat`, so each room number gets its own state. Its mailbox accepts `Event`, and `Empty` means it has no external jobs. In `lake exe demo seats`, four reservation messages enter the mailbox and the room finishes with three occupied seats. To prove the capacity bound for *any* schedule, the author shows that the initial count fits and each event preserves the bound. `World.actor_invariant` carries that proof to every live room. [Complete example and proof](Examples/Seats.lean) · [Your first actor](book/first-actor.md)

## What crosses a restart?

A *watch* lets a caller wait for the retirement of one particular incarnation. This example starts with a supervised room. It waits for the old room's retirement notice, then uses both addresses.

<!-- source: Examples/Watch.lean#retire -->
```lean
def watchRestart (rt : Runtime Seats.rooms) (room : Pid (12 : Nat)) : IO (Delivery × Delivery) := do
  -- Register while this PID is live so retirement can resolve the returned task.
  let some down ← rt.watch room | throw (IO.userError "room already closed")
  let some fresh ← rt.crash room | throw (IO.userError "room had no supervisor")
  -- The task can already be resolved by the time we wait on it.
  let some notice ← IO.wait down | throw (IO.userError "runtime closed")
  unless notice.pid.generation == room.generation do throw (IO.userError "wrong retirement")
  -- Send the same event to both generations. The PID is the only difference.
  return (← rt.send room .reserve, ← rt.send fresh .reserve)
```

Run `lake exe demo watch`. The old address returns `stale`. The new one returns `admitted`, which means the reservation entered the mailbox. A client that needs the business outcome can send a typed reply address with its request. The fan-in example uses `Turn.ask` to capture the coordinator's PID and `Turn.tell` to return each finished value. [Watch example](Examples/Watch.lean) · [Typed conversations](book/conversations.md)

## Try a different ordering

| Command after `lake exe demo` | Question the example answers |
|---|---|
| `worker-pool README.md lean-toolchain` | How can four workers inspect files while one collector handles errors, repeated paths, and shutdown? |
| `worker-pool-full` | What happens when three files compete for two slots? The caller sees the third path refused, waits for space, then retries it. |
| `pipeline` | How can two worker actors feed one sink? Lean checks the type at each stage and proves swapping the two answers preserves the sum. |
| `retry` | Can a retried credit change the balance twice? The handler records operation IDs and preserves the whole account on a duplicate. |
| `permit` | Can a delayed unlock release the same client's newer grant? The release must match both the client and grant number. |
| `fan-in` | What if the second job finishes first? Two workers return 9 then 4 to a coordinator with a different mailbox type. |
| `deadline` | What if a request times out but the actor stays alive? The old result can still enter its mailbox. An application attempt number keeps it from completing the retry. |
| `backpressure` | Who owns a result when its destination is full? The worker can retry the same ticket. Successful admission consumes it, and an immediate duplicate reports `spent`. |
| `explore 42 7 64 /tmp/rc.json` followed by `replay /tmp/rc.json` | Can another run reproduce the ordering? Replay reads the recorded inputs, including the target generations, independently of how the generator now selects them. |

Each [worked example](Examples/README.md) explains the code beside the declarations that Lake compiles. If you're learning Lean, start by [evaluating a single turn](book/read-lean.md), then [pause with one reservation in the mailbox](book/mailbox.md). The [book](book/SUMMARY.md) follows that room into its first proof before introducing workers, retries, and live connections.

## Does each actor get a thread?

One dedicated scheduler thread per runtime runs turns for many actors. A ready actor handles one message and goes to the back of the queue if it has more work. Each turn runs to completion. Roll Call borrows one-for-one restart and monitors from Erlang/OTP. It has no BEAM-style reduction budget or preemption within a handler. A managed service adds a fixed number of dedicated worker threads for external jobs. [Actors, threads, and OTP](book/execution.md) · [Architecture and runtime priorities](docs/architecture.md#where-to-improve-the-runtime)

To bound outstanding adapter work across a service, pass `(admission := .bounded limit onFull)` to `Service.start`. One slot follows each admitted job through the queue, execution, and delivery to its actor's mailbox. Lean proves that a dispatch reserves exactly one slot per published job and that every scheduler history stays within the configured limit. The file scanner uses a limit of four by default. [Worker pool walkthrough](book/worker-pool.md) · [Bounded work admission](docs/architecture.md#bounded-work-admission)

## Build and verify

```sh
lake build
lake test
lake exe mutations
```

The build checks theorem dependencies. The test suite runs native concurrency and TCP cases, replays recorded histories, and checks the documentation excerpts against compiled source. The mutation runner builds two deliberately incorrect schedulers in temporary directories. It checks that their proofs fail, finds a trace that distinguishes each error, and replays that trace on the clean executable.

The proofs cover the pure scheduler. The live tests check how the owner, sockets, timers, and adapters implement those decisions. Run `lake exe baseline` on Linux to measure the cost of a long turn under load. Run `mdbook build` with mdBook 0.5.4 for a searchable offline book in `target/book/`. [Guarantees and execution assumptions](book/guarantees.md) · [Recorded scheduling baseline](docs/baseline.md)

## Use Roll Call in a Lake project

Use the same Lean toolchain and add the following requirement to `lakefile.toml`. Set `rev` to the commit you reviewed, then `import RollCall` from your Lean code.

```toml
[[require]]
name = "rollcall"
git = "https://github.com/Roasbeef/rollcall.git"
rev = "<commit>"
```
