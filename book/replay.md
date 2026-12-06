# Record, replay, and shrink

A seed selects choices from a particular generator. Changing how you enumerate choices can change the meaning of a seed. A stored history records the actions themselves, including inputs, generations, and ticket serials.

```sh
lake exe demo explore 42 7 64 /tmp/rollcall-trace.json
lake exe demo replay /tmp/rollcall-trace.json
lake exe demo record-reconnect /tmp/rollcall-reconnect.json
lake exe demo replay /tmp/rollcall-reconnect.json
```

The first two numbers select scheduling and protocol data independently. The third caps the number of choices. Replay of the first file ends with `replayed 64 choices`. Open the JSON. The sequence can include a stop, a stale release, a virtual clock advance, or a dispatch that removes an old ready token. When an action becomes impossible, replay reports the zero-based step and the reason.

The library accepts your own action type. Define the initial state, a stable list of enabled actions for each state, and an application function returning `Except String State`. `generate` retains the choice that caused a failure. `replay` only needs the initial state, application function and saved choices. Derive `Lean.ToJson` and `Lean.FromJson` on actions to use the built-in codec. Keep any new input that can influence a handler in the recorded action.

## Replay a live run

Both `Runtime.start` and `Service.start` take an optional `record` callback. It receives a typed `Frame` on the owner for each scheduler transition. Record into an array for a bounded test. Each frame contains the actual input plus its receipt, including admitted, full or stale sends and the generation that dispatched. Timer firings are recorded as ticketed completions. Pure inspection calls leave the world unchanged and have no frame.

Call `replayFrames` with an empty world carrying the original runtime scope, mailbox capacity, and `workLimit` (`some n` for bounded admission). A bounded service records `Input.finishJob` for its worker results. Replay can therefore distinguish the worker returning a reservation from a plain completion or timer firing. It reconstructs pool refusals when replaying dispatch. The TCP test compares the replayed state and outputs with the live observations, then alters a receipt and requires rejection at frame zero. The peer demo's JSON files encode its protocol-specific exploration choices.

## Make a failing history small

```sh
lake exe mutations
```

This builds disposable copies of the scheduler with each deliberate error. One routes a stale ticket through the current name. The other drops it with the correct disposition but erases a ticket in the replacement. For each, Lean rejects the proof. The script then builds a trace runner independently of that rejected proof, shrinks the history while preserving the particular violation, and replays the minimized JSON on the clean executable.

The first error needs five choices in the supplied history. The cleanup error needs seven because the replacement must issue a ticket for the mistake to become visible. Shrinking stops when no single deletion preserves that violation. A shorter globally minimal history might exist.

**Try it.** Replay a file with its initial spawn removed. A disabled input has a different failure reason from a stale-isolation violation. See how `demo minimize INPUT OUTPUT` uses the reason when deciding whether it may delete a choice.
