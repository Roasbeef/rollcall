# Prove an application invariant

The seats demo ended at three after four reservations. To conclude that a live room can *never* hold four, you need a proof covering every event and every interleaving with other actors.

Start with the room in [Your first actor](first-actor.md). Its initial occupancy is zero. For a reservation, `min 3 (s + 1)` is at most three for any `s`. For a release, subtraction can only decrease `s`. These are the only two cases the room author needs to discharge.

<!-- source: Examples/Seats.lean#invariant -->
```lean
theorem step_bound (r s : Nat) (e : Event) (h : s ≤ 3) :
    ((rooms r).step s e).1 ≤ 3 := by
  -- Split the goal by event. Each branch now has a concrete expression for the new count.
  cases e with
  | reserve => exact Nat.min_le_left _ _
  -- Subtraction gives s - 1 ≤ s. The hypothesis h supplies s ≤ 3.
  | release => exact Nat.le_trans (Nat.sub_le ..) h

theorem never_overbooked (w : World rooms) {r : Nat} (pid : Pid r)
    (c : Cell rooms r) (live : w.inspect pid = some c) : c.state ≤ 3 :=
  -- Start the proof at occupancy zero, then reuse step_bound for every subsequent turn.
  World.actor_invariant live (by change 0 ≤ 3; decide) (step_bound r)
```

Lean checks this chapter when you run `lake build Examples.Seats`. `World.actor_invariant` lifts the local proof to a cell visible in a scheduler world. The runtime stores a proof of local reachability alongside each state. Spawn constructs the initial case. Dispatch constructs a new proof from the exact handler and event that produced the new state. Lean erases those proofs from the native executable.

## Read a proof at the point where it could fail

Place the cursor on the `release` branch in a Lean editor. You have an old count `s` and a hypothesis `h : s ≤ 3`. The new count is `s - 1`. The library fact `Nat.sub_le` establishes that the new count is at most `s`. Transitivity (`Nat.le_trans`) joins those facts to reach the goal. No assumptions about the previous sender or the next event appear in this argument.

The two branches need different evidence. For a reservation, the clamp at three alone suffices, even for an unexpectedly large input state. For a release, the old bound matters. This difference helps when you design a new invariant. State what must hold at the start, and ask what each event needs to preserve it. The [credit and permit proofs](coordination.md) apply the same question to identities carried across turns.

## A theorem about the scheduler itself

The reconnect theorem has a different shape. Given a registered PID, its live cell, and supervision enabled, crash installs a fresh generation. Delivering a ticket addressed to the old incarnation then returns exactly the replacement world paired with `stale`. Equality covers the mailbox, ready queue, outstanding tickets, and registry. The completion transition has no channel for emitting application commands. The simulator can consume the corresponding held adapter result and log its disposition.

```sh
lake env lean Tests/Axioms.lean
```

Inspect the dependency lists after changing a theorem. The checked declarations currently use `propext`, `Classical.choice`, and `Quot.sound`. CI rejects a new dependency outside that list, including `sorryAx`. For the statement and assumptions of each theorem, see [Guarantees and assumptions](guarantees.md).

**Try it.** In your copy of the first chapter, replace `min 3 (occupied + 1)` with `occupied + 1`. The reservation branch of `step_bound` now fails. The counterexample is the previously legal state 3 followed by one reservation. Restore the clamp and recompile.
