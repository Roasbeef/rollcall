# Recover a group of actors

Suppose a connection owns a reader, a decoder and a writer. The decoder keeps sequence numbers that the writer trusts. Restarting the decoder while preserving the writer's old sequence number can commit a message in the wrong session. Place the three actors under a supervisor, declare their dependency order, and use `restForOne`. A decoder crash then retires the writer and decoder together. A reader crash retires all three.

## Declare who depends on whom

Run `lake exe demo supervision` to print the teardown order and replacement generations for four decoder crashes. The example numbers the session supervisor 11, the reader 12, the decoder 13 and the writer 14. Role 10 is the outer supervisor. Its other child, 15, remains available while a session recovers. Role 20 supervises a separate tree.

<!-- source: Examples/Supervision.lean#forest -->
```lean
def policy (strategy : RestartStrategy) : RestartPolicy := ⟨strategy, 1, 100⟩

def tree : List (ChildSpec Nat) := [
  ⟨10, none, some (policy .oneForOne)⟩,
  ⟨11, some 10, some (policy .restForOne)⟩,
  ⟨12, some 11, none⟩, ⟨13, some 11, none⟩, ⟨14, some 11, none⟩,
  ⟨15, some 10, none⟩,
  ⟨20, none, some (policy .oneForAll)⟩,
  ⟨21, some 20, none⟩, ⟨22, some 20, none⟩]
```

Each entry gives a role, an optional parent, and an optional policy for its children. Declare parents first and keep each subtree contiguous. `rt.startForest tree` validates all entries and installs them in declaration order, in a single scheduler transition. It returns `false` on duplicate names, invalid parents, zero-length restart windows, or conflicts with live actors. A forest owns its names even while members are down. You can install another forest after all members have stopped.

| Parent strategy | Children selected when one fails |
| --- | --- |
| `oneForOne` | The failed child |
| `oneForAll` | Every direct child |
| `restForOne` | The failed child and every child declared after it |

Selecting a supervisor includes its descendants. Shutdown runs in reverse declaration order. After the last retirement, startup runs forward with fresh PIDs, initial state, empty mailboxes and new per-incarnation capabilities. The scheduler exposes no intermediate world between these phases. An explicit `rt.stop pid` retires that subtree. A future recovery that selects the subtree can start it again.

## Exhaust a restart budget

`⟨strategy, 1, 100⟩` allows one restart decision per supervisor within a rolling 100 milliseconds. Each failure below targets the *current* decoder PID. You can reproduce the schedule using `Simulation.advance` and `Simulation.crash`.

| Time | What the scheduler does |
| --- | --- |
| 10 ms | Session supervisor 11 retires 14 then 13 and starts 13 then 14. |
| 11 ms | Supervisor 11 has spent its budget. Supervisor 10 spends its own allowance to restart the subtree rooted at 11. The new session supervisor starts with an empty history. |
| 12 ms | The replacement session supervisor spends its allowance to restart 13 and 14. |
| 13 ms | Both supervisors have spent their allowances. The scheduler retires 15, 14, 13, 12, 11 and 10. The tree rooted at 20 continues running. |

A decision at time `t` expires at exactly `t + windowMs`. The native owner samples a monotonic clock at the crash boundary and records the timestamp in `Input.crashAt`. Replay uses that input. A stale PID cannot spend a replacement's budget. A crash of a root has no parent to authorize a restart and retires the root's tree.

## Observe a specific incarnation

An actor can translate retirement into its own protocol. For example, an actor that previously received the decoder's typed PID can emit this command in its turn.

```lean
Turn.monitor decoder 0 fun down => .observed down.pid.generation down.reason
```

The key distinguishes subscriptions from the same watcher to the same target. Re-registering that triple while it is active keeps the first callback. When the target retires, the scheduler consumes the subscription and appends the resulting event behind any earlier mail in the watcher's FIFO. Monitor events are admitted even when ordinary mailbox capacity is full. A watcher that is itself retired loses its subscriptions and mailbox. Its replacement starts with neither.

The failed target reports `crashed`, an explicitly stopped target reports `stopped`, and other members selected for shutdown report `shutdown` or `intensity` when a root exhausts its budget. Registering against a stale PID immediately enqueues `unavailable` without retaining a subscription. Use a fresh lookup to monitor a replacement.

## Connect the schedule to the proofs

`RestartBudget.exhausted_by_burst` proves that a full history of still-live restart decisions denies the next reservation. When a direct child's root supervisor denies the reservation, `Supervision.Forest.root_budget_exhausts` proves the planner selects that root's entire subtree for retirement.

Three world theorems describe the bindings after a managed crash. For each role selected by the planner, `World.crashAt_restarts_fresh` gives a new generation at least as high as the allocator before the crash, and `World.crashAt_exhausted_retires` gives an empty binding when recovery is denied. For every role outside the decision, `World.crashAt_lookup_outside` preserves its exact binding. An explicit stop has a separate guarantee in `World.stop_retires_subtree`. It unbinds every role named in the subtree. The executable scenarios check reverse teardown order and forward startup order for the illustrated forest.

Run `lake test` to exercise the schedule, mailbox ordering and native replay. [Executable scenarios](../Tests/Supervision.lean) · [Supervision decisions](../RollCall/Supervision.lean) · [World transitions and proofs](../RollCall/World.lean)
