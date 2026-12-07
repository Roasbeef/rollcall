# Pause between sending and handling

Room 12 has three seats. Give its mailbox space for just one message. Two clients send reservations before the room handles either one. The first send succeeds and the second reports `full`. How many seats are occupied when the second client gets that answer?

The answer is zero. The first reservation is still waiting in the mailbox. In the live demo the scheduler can handle it before you get a chance to inspect the room. To stop at that exact moment, use a `World`. A world is a Lean value containing the rooms, their mailboxes, and the queue of actors ready to run. You can choose when to call `dispatch` to run a turn.

## Predict two numbers

Write down a pair for each step, with the number of **occupied seats first** and the number of **waiting messages second**. The room starts at `(0, 0)`.

| Operation | What changes? | Occupied, waiting |
|---|---|---|
| Send the first reservation | The scheduler adds the message to the empty mailbox. | `(0, 1)` |
| Send the second reservation | The mailbox already holds its one message. The caller gets `full`. | `(0, 1)` |
| Dispatch once | The scheduler removes the first message and runs the room's handler. | `(1, 0)` |

The second client can now send again. If it does, the pair becomes `(1, 1)`. Dispatch that message and the pair becomes `(2, 0)`. The caller has to make that second attempt. A refused message takes up no space in the mailbox.

## Run those steps yourself

Append the block to the `Room.lean` file from [Your first actor](first-actor.md). Run `lake env lean Room.lean`. The last line checks the two snapshots against your prediction. Append `#eval mailboxWalk` to print them.

<!-- source: Examples/Seats.lean#mailboxWalk -->
```lean
def mailboxWalk : Option (List (Nat × Nat)) := do
  let empty : World rooms := { capacity := 1 }  -- One waiting message per room.
  let (opened, address) := empty.spawn 12
  let room ← address  -- Stop with none if room 12 could not be opened.
  let (queued, first) := opened.send room .reserve
  guard (first == .admitted)
  let before ← queued.inspect room
  let (busy, second) := queued.send room .reserve
  guard (second == .full)  -- The first message is still waiting.
  let (handled, _) := busy.dispatch
  let after ← handled.inspect room
  return [(before.state, before.size), (after.state, after.size)]

#guard mailboxWalk == some [(0, 1), (1, 0)]
```

Follow the names on the left of `:=`. Each operation takes the preceding world and returns a new one. For example, `opened.send` returns both the world containing the queued message and the receipt for the send. If you pass `opened` to the *second* send too, you start again with an empty mailbox.

The `do` block here returns an `Option`. It produces `some` snapshots when all the steps succeed. The line `let room ← address` takes the PID out of `some room`. If the address is `none`, the whole block returns `none`. Similarly, `guard` continues when its condition holds. A false guard returns `none`, so the final `#guard` makes a bad prediction visible when Lean checks the file.

**Change the experiment.** Replace `capacity := 1` with `capacity := 2`. The second send now succeeds, so the check for `.full` fails. Change it to `.admitted`. The first snapshot is still `(0, 1)`, because you took it before the second send. After one dispatch, the second snapshot is now `(1, 1)`. Update the expected pair and run the file again.

You picked every operation in that experiment. Another caller could send a release between the two reservations. The [room proof](proofs.md) takes the next step by showing why the occupancy bound holds for either event, however it reached the mailbox.
