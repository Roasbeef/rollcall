# Record, replay, and shrink

Suppose a test fails only when A's validation finishes after B starts. Running the test again might give the worker a different amount of time. Record when A crashed, when B issued its job, and which ticket returned first. The simulator can make each of those choices explicitly. No one has to disconnect a socket at precisely the right moment.

## Replay a schedule you already understand

```sh
lake exe demo record-reconnect /tmp/rollcall-reconnect.json
lake exe demo replay /tmp/rollcall-reconnect.json
```

The first command writes the ten actions from the reconnect example. Open the JSON file and read its last three entries. They release generation 0's serial 0, release generation 1's serial 0, then run one turn. The first release produces `stale`. The second admits B's result, and the turn runs B's handler. The replay ends with `replayed 10 choices`.

Try removing the final `"turn"` from a copy of the file, together with the comma before it, and replay that copy. Both releases still appear in the output. The dispatch of the validated event disappears. You reproduced the moment between admission and handling that you inspected in the room's mailbox.

## Explore a schedule you did not choose by hand

```sh
lake exe demo explore 42 7 64 /tmp/rollcall-trace.json
lake exe demo replay /tmp/rollcall-trace.json
```

A seed is a number that lets the generator repeat its choices. Here 42 selects scheduling choices, and 7 selects data for messages. The last argument before the path, 64, caps the number of choices. Replay of this file ends with `replayed 64 choices`.

Open the JSON. The sequence can include a stop, a stale release, a virtual clock advance, or a dispatch that removes an old ready token. When an action becomes impossible, replay reports the zero-based step and the reason.

Two versions of a generator might list the available choices in different orders. The same seed could then pick a different action. Keeping the actual actions in the file lets you replay the original sequence after such a change.

For a systematic search over finite schedules, the bounded explorer enumerates enabled actions and can return a replayable counterexample. [Exploration and starvation](exploration.md)

The library accepts your own action type. Define the initial state, a stable list of enabled actions for each state, and an application function returning `Except String State`. `generate` retains the choice that caused a failure. `replay` only needs the initial state, application function and saved choices. Derive `Lean.ToJson` and `Lean.FromJson` on actions to use the built-in codec. Keep any new input that can influence a handler in the recorded action.

## Replay a live run

In the simulator you supplied the order of events. With live workers the order is something you discover. A *frame* records the input the scheduler processed and the receipt it returned. For example, a send frame contains the target, the message, and whether the mailbox admitted it. Replaying the input lets you check the receipt against a fresh world.

Both `Runtime.start` and `Service.start` take an optional `record` callback. The owner enqueues callbacks in commit order. A separate observer task runs them. From a separate caller, use `rt.flushObservers` before taking a snapshot of your frame array. In the loopback test it appends each one to an array. The native owner records the turn and then the delivery of its in-flight envelopes. A turn receipt identifies the dispatched generation. Timer firings appear as ticketed completions. Inspecting an actor's state leaves the world unchanged and adds no frame.

Call `replayFrames` with the same initial world, including runtime scope, mailbox, timer, transit and command limits, work policy, and refusal event builder. A managed service records `Input.finishJob` for a worker result and `Input.abandonJob` for a retired job it discards. Replay can therefore distinguish the worker returning a reservation from a plain completion or timer firing. It reconstructs pool refusals when replaying dispatch. The TCP test compares the replayed state and outputs with the live observations, then alters a receipt and requires rejection at frame zero. The peer demo's JSON files encode its protocol-specific exploration choices.

## Make a failing history small

```sh
lake exe mutations
```

This builds disposable copies of the scheduler with each deliberate error. One routes a stale ticket through the current name. The other drops it with the correct disposition but erases a ticket in the replacement. For each, Lean rejects the proof. The Lean mutation runner then builds a trace runner independently of that rejected proof, shrinks the history while preserving the particular violation, and replays the minimized JSON on the clean executable.

The first error needs five choices in the supplied history. The cleanup error needs seven because the replacement must issue a ticket for the mistake to become visible. Shrinking stops when no single deletion preserves that violation. A shorter globally minimal history might exist.

**Try it.** Replay a file with its initial spawn removed. A disabled input has a different failure reason from a stale-isolation violation. See how `demo minimize INPUT OUTPUT` uses the reason when deciding whether it may delete a choice.
