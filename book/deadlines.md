# Deadlines and bounded mailboxes

In the reconnect, the old ticket belonged to a different actor. Now keep the connection open. Request 7 takes too long, so the caller tries again while the original worker is still running. Both results have the right address. Which result may advance the cursor?

The peer gives each attempt a number. It puts that number in the validation job and in a timer message. Run the first demo for a late answer to an expired attempt. Run the second for an answer that is ready while the mailbox is full.

```sh
lake exe demo deadline
lake exe demo backpressure
```

## The timeout wins

The peer submits a validation with `Turn.request` and arms a timer with `Turn.after`. Both outputs capture its PID. At virtual time 5 the timer fires, the actor handles the timeout, and a new batch reuses request number 7. The original validation is still valid work for this incarnation and may enter its mailbox. The handler compares its application attempt number with the pending attempt. Only the new attempt advances the cursor.

Follow the numbers in the output for request 7. Every row refers to the same PID.

| Event handled by the peer | Attempt the peer is waiting for afterwards | Cursor |
|---|---|---:|
| Batch at height 40 | 0 | 0 |
| Timeout for attempt 0 | None | 0 |
| New batch at height 80 | 1 | 0 |
| Validation for attempt 0, height 40 | 1 | 0 |
| Validation for attempt 1, height 80 | None | 80 |

The old result in the fourth row got an `admitted` receipt. Its job had ticket serial 0, the timer used serial 1, and the retry's job used serial 2. Serial 0 was still pending when that first job finished, so its result could enter the live mailbox. Inside the handler, attempt 0 no longer matched the stored attempt 1. That check left the cursor alone. A timer ends the peer's wait for an attempt. The worker can still finish later.

## The mailbox fills

In the second demo request 7 already has a worker. While that worker computes height 40, requests 8 and 9 occupy the two places in the peer's mailbox. The box contains *events waiting for a turn*. The finished height is still with the worker outside it. The first release reports `full`. The ticket stays pending and the adapter retains the result. After dispatch makes room, retrying the same result reports `admitted`. Releasing the consumed ticket again reports `spent`.

You can work out who owns the result after each step. At `full`, the actor has a pending serial and the worker still has the computed height. After `admitted`, the serial is gone and the mailbox holds the validation event. Only after dispatch can the cursor change. Repeating expensive validation on `full` wastes work and could read a different input. Retry the computed event with its original ticket.

The peer demo uses `Simulation.releaseRaw`, which models a host retaining its computed result on `full`. A managed worker reports through `World.finishJob`. Its result enters a live issuer's FIFO through reserved return admission even when ordinary sends would be full. Actors can use `Turn.tellChecked` to receive a typed admission receipt for a message.

For an actor-to-actor request with one acceptable answer, use `Turn.call` and its deadline. A replacement call spends the old reference even if the old answer is already travelling back. Run `lake exe demo scoped-call` to see this ordering without an application attempt counter. [Calls and timers](calls-and-timers.md)

## Change only the order of delivery

Can both messages enter the mailbox on time and still yield different results? Create `Deadline.lean` with `import Examples.Trace` and `open Examples.Trace` on separate lines, then add the block below. Here the mailbox has space for two events. The prefix `start` opens a peer, sends request 7, dispatches it, and advances the simulated clock by five milliseconds. Advancing the clock makes the timer due. The driver still controls when to deliver its event.

<!-- source: Examples/Races.lean#deadlineCursor -->
```lean
def deadlineCursor (order : List Action) : Except String Nat := do
  let start : List Action := [.spawn, .batch 0 7 40 (some 5), .turn, .tick 5]
  -- Both results are ready. Admit them in the supplied order, then handle both.
  let m ← timeline (start ++ order ++ [.turn, .turn])
  let some pid := m.sim.world.lookup 0 | throw "peer is absent"
  let some cell := m.sim.world.inspect pid | throw "peer retired"
  return cell.state.cursor

#guard (deadlineCursor [.release 0 0, .fire 0]).toOption == some 40
#guard (deadlineCursor [.fire 0, .release 0 0]).toOption == some 0
```

Run `lake env lean Deadline.lean`. Both guards pass. To print either result, replace its `#guard` line with `#eval deadlineCursor [.release 0 0, .fire 0]` or `#eval deadlineCursor [.fire 0, .release 0 0]`. The two numbers in `release 0 0` select generation 0's job with serial 0. In `fire 0`, the 0 selects the first timer in the simulator's timer list.

Both schedules reach time 5. In the first, the mailbox receives the validation first, so the handler records height 40 and clears the pending attempt. The timeout then has nothing to expire. In the second, the timeout clears the attempt before the validation runs, so the cursor stays at zero. Saving the order of those two inputs is enough to reproduce the difference. [Record, replay, and shrink](replay.md)
