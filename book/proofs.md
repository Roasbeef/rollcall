# Prove an application invariant

In the [mailbox experiment](mailbox.md), you chose when the room would handle a reservation. You could repeat the experiment with a release or add a second client. Each successful run would still leave a question about the next ordering you hadn't tried. Can *any* ordering leave four occupied seats?

Look for the first turn that could take the room over its limit. The room starts at zero. Immediately before that turn, the room must still have at most three occupied seats. The incoming message must be either a reservation or a release. If neither branch can take a legal count over three, there can be no such first turn. A fact that holds initially and survives each step is called an **invariant**.

## Translate one step into Lean

Keep using your `Room.lean` file. Append the two theorems below and run `lake env lean Room.lean`. The file already supplies the room and its two event constructors. To check the published example separately, run `lake build Examples.Seats`.

Read the first theorem up to `:= by`. The parameters `r` and `s` are any room number and any old count. The parameter `e` is any incoming event. The last parameter, `h : s ≤ 3`, gives a name to a fact we may use. After the colon comes the **goal**, the fact we owe Lean. Here it says that the count returned by one call to `step` is at most three.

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

The commands after `by` are called *tactics*. `cases e` turns one goal about an unknown event into two goals about known events. In the reservation branch the goal becomes `min 3 (s + 1) ≤ 3`. Lean's library already proves that the minimum of two numbers is at most the first. `exact` supplies that proof, and the underscores let Lean infer the arguments from the goal.

## Read a proof at the point where it could fail

Place the cursor on the `release` branch in a Lean editor. You have an old count `s` and a hypothesis `h : s ≤ 3`. The new count is `s - 1`. The library fact `Nat.sub_le` establishes that the new count is at most `s`. Transitivity (`Nat.le_trans`) joins those facts to reach the goal. No assumptions about the previous sender or the next event appear in this argument.

The two branches need different evidence. For a reservation, the clamp at three alone suffices, even for an unexpectedly large input state. For a release, the old bound matters. This difference helps when you design a new invariant. State what must hold at the start, and ask what each event needs to preserve it. The [credit and permit proofs](coordination.md) apply the same question to identities carried across turns.

## Carry the bound across a whole run

Suppose the room handles a reservation, a release, and another reservation. Start with the fact `0 ≤ 3`. Use `step_bound` once for the reservation. Its conclusion is exactly the fact you need as `h` for the release. Repeat for the last reservation. The same reasoning works for a run of any finite length. Between those turns, messages can enter the room's mailbox without changing its occupancy.

Roll Call records how a cell reached its state. Spawning a room supplies the starting case. Each dispatch extends that evidence with the event that ran.

In `never_overbooked`, the hypothesis `live` says that looking up this PID in world `w` returns this particular cell `c`. The library theorem `World.actor_invariant` uses the cell's evidence to apply the argument above. You supply the initial bound, which Lean checks with `decide`, and the one-turn proof, `step_bound r`. The conclusion `c.state ≤ 3` now applies when you inspect any live room. Lean erases the proof from the compiled program.

## Inspect what Lean checked

Lean's kernel checks the proof built by the tactics. If you want to inspect which axioms the project's theorems depend on, run the following command.

```sh
lake env lean Tests/Axioms.lean
```

Inspect the dependency lists after changing a theorem. The project allows the standard axioms `propext`, `Classical.choice`, and `Quot.sound`. For example, writing `sorry` in place of a proof makes that theorem depend on the placeholder axiom `sorryAx`. The project's automated check rejects that dependency. For the statement and assumptions of each theorem, see [Guarantees and assumptions](guarantees.md).

**Try it.** In your copy of the first chapter, replace `min 3 (occupied + 1)` with `occupied + 1`. The reservation branch of `step_bound` now fails. The counterexample is the previously legal state 3 followed by one reservation. Restore the clamp and recompile.

The room can now keep its own count safe. To send a result to a *different* actor, the handler needs an address and the type of message that address accepts. [Connect a pipeline](pipeline.md)
