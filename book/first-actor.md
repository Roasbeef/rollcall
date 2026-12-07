# Your first actor

A room has three seats. Several clients may reserve a seat at once. Reading a shared counter, checking its limit, and writing it back as three separate operations would let two clients claim the last seat. Give the room sole ownership of the counter.

Each client puts a request into the room's **mailbox**, the queue of messages waiting for that room. The scheduler takes one message out and runs the room's handler to completion. That execution of the handler is a **turn**.

Start a new file called `Room.lean` beside `lakefile.toml`. Leave `Playground.lean` from the previous exercise available for comparison. Put `import RollCall` and `open RollCall` on separate lines in the new file. Add the following definitions below them. The complete example is in `Examples/Seats.lean`.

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

Read the declarations in order. `inductive Event` gives a name to the two messages a room accepts. The lines beginning with `|` list the choices. `deriving Repr` lets Lean print a message when you evaluate it.

The protocol specifies which types go together. Its role is a `Nat` because the caller identifies a room by number. The three fields inside `⟨…⟩` say that each room holds a count (`Nat`), accepts a reservation or release (`Event`), and has no external job it can request (`Empty`). Each `fun _ =>` ignores the room number because those types are the same for every room.

The last declaration supplies the behavior for room `r`. `Behavior.on` starts the count at zero. When a message arrives, `match event with` selects the branch for that message. In the reservation branch, `modify` applies a function to the current count and stores the result. The function adds one, then uses `min` to keep the smaller of three and that new value. Try the boundary case in your file.

```lean
#eval ((rooms 12).step 3 .reserve).1
```

Run `lake env lean Room.lean`. Lean prints `3`. Now trace two requests for the last seat. When room 12 holds two, the first reservation takes the count to three. The next handler starts from three because the runtime committed the first turn before starting the second. Either arrival order yields three. The room stores only the count, so the state cannot identify the client who got there first.

To see what a caller can learn from a send, run the original events through a real mailbox.

<!-- source: Examples/Seats.lean#run -->
```lean
def run : IO Nat := do
  let rt ← Runtime.start rooms
  try
    let some room ← rt.spawn 12 | throw (IO.userError "room already open")
    for _ in [:4] do  -- Send once more than the room can accommodate.
      unless (← rt.send room .reserve) == .admitted do throw (IO.userError "reservation refused")
    -- A send receipt describes mailbox admission. Read the room to learn its occupancy.
    let some occupied ← rt.state room | throw (IO.userError "room closed")
    return occupied
  finally rt.close
```

Add the `run` definition above to `Room.lean`. Append `#eval run` and run `lake env lean Room.lean` again. The first `3` comes from the expression you evaluated by hand. The second comes from a live room that handled four messages.

Follow the first call in the `try` block. `rt.spawn 12` starts room 12 and returns its process ID (PID), the address of this particular running room. The return type is an `Option`. The pattern `some room` binds that address to the name `room`. The alternative after `|` handles `none`, which means someone already opened room 12. The `finally` block closes the runtime when the caller returns or raises an error.

An `admitted` reply means the input entered the mailbox. The actor decides the business outcome when it handles the event. Four admitted reservations can therefore leave three seats occupied. In this single-client example the owner runs one turn between calls. For an application that needs confirmation of a particular reservation, have the room send an explicit reply, as in [Typed conversations](conversations.md).

**Try it.** Send five releases after the four reservations, before `rt.state`. Predict the result of `#eval run`. The fifth release leaves zero seats occupied because natural-number subtraction stops at zero. Remove the extra sends to return to the original example.

What would you find in the room immediately after a successful send, before its handler gets a turn? [Pause between sending and handling](mailbox.md) lets you inspect both moments.
