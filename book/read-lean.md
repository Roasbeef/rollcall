# Read a turn in Lean

A room has two occupied seats and receives one reservation. You can ask Lean what happens next without starting a thread. That makes a handler a good place to learn the language. You can inspect a value, test a prediction, and only then run the same code in a mailbox.

## Set up a place to experiment

Run `lake build` from the checkout. Create a file named `Playground.lean` beside `lakefile.toml` with the following contents.

```lean
import Examples.Seats
open Examples.Seats

#check Event.reserve
#check rooms 12
#eval ((rooms 12).step 2 .reserve).1
```

Run `lake env lean Playground.lean`. The two lines at the top make the room example available. `import Examples.Seats` loads the file where the room is defined. `open Examples.Seats` lets you write `rooms` for the longer name `Examples.Seats.rooms`. A line beginning with `#check` asks Lean for the type of an expression. A line beginning with `#eval` computes its value.

The first check reports that `Event.reserve` has type `Event`. The second reports a behavior for room 12. The last prints `3`. In a Lean editor you can also put the cursor on each command and read the output in the information view.

## Read the expression from the inside out

Lean uses spaces for function application. `rooms 12` selects the behavior for room 12. Its `step` function takes two arguments, the old occupancy and an event. In `.step 2 .reserve`, Lean already knows which event type the function expects. It can expand the leading dot in `.reserve` to the constructor `Event.reserve`.

The numbers in `((rooms 12).step 2 .reserve).1` play three different parts. Room **12** identifies which handler to use. The **2** is the occupancy you supply to that handler. The **1** after the final dot selects part of the result. Change 12 to 13 and the answer stays 3 because both rooms use the same rule. Change the occupancy from 2 to 0 and the answer becomes 1.

One step produces a **pair**. The first component is the new occupancy. The second is a list of commands for the scheduler, such as requests to send work to another actor. A room changes only its occupancy, so this list is empty. Replace the last line of the file with `#eval ((rooms 12).step 2 .reserve).2.length`. The result is `0`.

## Turn a prediction into a check

What happens when a full room receives another reservation? What happens when an empty room receives a release? Append these checks to your file and run it again.

<!-- source: Examples/Seats.lean#predictions -->
```lean
#guard ((rooms 12).step 2 .reserve).1 == 3
#guard ((rooms 12).step 3 .reserve).1 == 3  -- A full room stays full.
#guard ((rooms 12).step 0 .release).1 == 0
```

A passing `#guard` produces no output. Change the second expected value to `4` and rerun the file. Lean reports a failed guard at that line. Change it back once you have inspected the failure. These three checks cover three specific inputs. The [proof chapter](proofs.md) shows how to cover every count and event.

## Move from a value to an action

Append `#check run` to the file. The type ends in `IO Nat`. The type `Nat` describes a natural number such as 3. The type `IO Nat` describes an input/output action that will produce a natural number when run. This particular action starts a runtime, sends messages, and reads state. In a `do` block, `let n ← run` performs the action and binds its result to `n`. In contrast, `let n := 3` names a value you already have.

You can now read the two halves of [Your first actor](first-actor.md). Start with the function that computes the next count. Then follow the caller that supplies its events.
