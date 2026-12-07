# Run a long calculation beside a room

Someone tries to reserve the last seat in room 12. The owner thread has already started another actor's 640,000-step calculation. How soon can it handle the reservation? A handler keeps the thread until it returns. If it returns after 10,000 steps and sends itself a message to resume, the scheduler has 63 opportunities to run the room before the calculation finishes.

You can use the room handler from the first chapter alongside this calculation. The two handlers take different events, keep different state, and run on the same owner. Run the example from the repository root.

```sh
lake exe demo composed
```

The example sends four reservations to a three-seat room. It waits for the calculation to finish, compares its answer with one uninterrupted calculation, and reads the room's occupancy. It prints `(10195634935454852097, 3)`. The first number is the calculation's answer and the second is the number of occupied seats. [The original room](first-actor.md)

## Put both programs in one runtime

Lean's `Sum L R` is a choice between a value of type `L` and a value of type `R`. The tags `.inl` and `.inr` record that choice. Our program uses `.inl 12` for the room numbered 12. It uses `.inr ()` for the calculator. Its role type is `Unit`, which has one value, `()`.

<!-- source: Examples/Composed.lean#components -->
```lean
def mix (x : UInt64) : UInt64 := x * 6364136223846793005 + 1442695040888963407

def rounds : Nat := 640000
-- The proof next to the slice size rules out a zero-work continuation.
def sliceSize : {n : Nat // 0 < n} := ⟨10000, by decide⟩

abbrev worker := Chunking.program mix 1 rounds sliceSize
abbrev system := Program.compose Seats.rooms worker
```

Each iteration applies `mix` to the previous value, starting at 1. The value has type `UInt64`, so multiplication and addition wrap at 64 bits. The last argument, `sliceSize`, pairs the number of iterations with a proof that it is positive. Lean checks `0 < 10000` when it compiles `by decide`. A zero budget would let a worker keep sending itself more work without completing a single iteration. The budget counts calls to `mix`. If an application supplies a slow step, the owner waits for that step to return.

`Program.compose` chooses the handler from the role tag. A send to the room still takes a `Seats.Event`. The calculator's resume event carries its address from the point of view of its own program. The host first spawns the calculator under the right tag, then uses `task.ofInr` to supply that inner address. When the calculator sends to itself, the composed handler puts the right tag back. Both conversions preserve the address's runtime scope and generation.

## Decide what to save between turns

For a smaller example, start at zero and add one five times. Give the actor two iterations per turn. Between turns it saves a *cursor* with two fields, the value computed so far and the number of steps left. Predict the last row before you read it.

| Turn | Value | Remaining | Result observed through `result?` |
| --- | ---: | ---: | --- |
| Spawn | 0 | 5 | `none` |
| Resume | 2 | 3 | `none` |
| Poll | 2 | 3 | `none` |
| Resume | 4 | 1 | `none` |
| Resume | 5 | 0 | `some 5` |

The first resume consumes two steps and emits the next resume. A poll already in the mailbox can run first. The poll leaves both fields alone. On the last resume the handler sees only one step left, so it spends one step and emits no further commands.

`Cursor.answer` asks what value the uncompleted steps would produce. In the second row, three more applications of “add one” to 2 produce 5. Computing this value at every turn would repeat most of the calculation. The proof uses it to describe a cursor. The handler only does the work for the current slice.

The theorem `Cursor.advance_answer` states that every slice preserves this answer. A caller using `result?` sees `none` before and after a partial slice. A step with the same public observation on both sides is called a *stuttering step*. The theorem `Cursor.advance_stutters` covers these steps, and `Cursor.advance_commits` gives the original answer at the last step. The theorem `Chunking.step_refines` ties those results to every turn of the actual handler during one incarnation. A caller that inspects the raw cursor can also observe the intermediate values.

## Which proofs survive composition?

The room proof assumes that the room started empty and that each event passed through its handler. Both facts still hold if the calculator runs 20 turns between two reservations. Each committed cell carries a proof called `LocalReachable` that its state came from a sequence of its handler's turns.

`Program.frame_left` takes the composed room's history and recovers a history of the original room handler. The example uses that theorem and the original `Seats.step_bound` to prove its three-seat limit. Its companion `Program.frame_right` transfers the proof that the calculator's answer equals 640,000 uninterrupted iterations. Both proofs cover any ordering of the two actors' turns. Shared scheduling can still affect how long someone waits for a seat.

## Interrupt the calculation

Suppose the calculator crashes after its first slice. A supervisor can start a replacement at the seed. The old resume still addresses the previous generation, so delivering it cannot advance the replacement. A caller can look up the new address and send a fresh resume. The replacement reaches the same final value when it completes. It repeats the work from the retired actor.

Each delivered resume with a positive budget reduces the remaining work of an unfinished calculation. To reach the last row, the actor must stay live long enough and the scheduler must admit and dispatch enough resumes. A resume sent to a full mailbox can be refused. In that case the cursor still represents the right answer, and another resume addressed to that incarnation can continue the work.

**Try it.** In the small example, change the slice size from two to three. After the first resume, predict the new cursor and how many more turns the actor needs. Change the expected cursor in the restart test and run `lake test` to check your prediction. For the real calculation, use the benchmark to measure how other actors fare as you change the slice size. [Scheduling latency](scheduling.md) · [Example and proofs](https://github.com/Roasbeef/rollcall/blob/main/Examples/Composed.lean)
