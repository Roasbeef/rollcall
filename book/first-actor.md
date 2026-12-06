# Your first actor

A room has three seats. Several clients may reserve a seat at once. Reading a shared counter, checking its limit, and writing it back as three separate operations would let two clients claim the last seat. Give the room sole ownership of the counter. A handler sees one state and decides its successor in a single turn.

Create `Room.lean` beside `lakefile.toml`, add `import RollCall` and `open RollCall`, then paste the following declaration. The complete example is in `Examples/Seats.lean`.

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

The role is a `Nat`, so room 12 and room 13 have separate state. Every room in this program uses `Nat` for its state, `Event` for its mailbox, and `Empty` for external jobs. A handler can call `get`, `set`, or `modify` to construct the next state. The resulting function is pure. Try evaluating the boundary case in your file.

```lean
#eval ((rooms 12).step 3 .reserve).1
```

Run `lake env lean Room.lean`. Lean prints `3`. Now trace two requests for the last seat. When room 12 holds two, the first reservation takes the count to three. The next handler starts from three because the runtime committed the first turn before starting the second. Changing the order may change which client got there first, but either order yields three.

The counter records occupancy, so it cannot identify which client reserved a seat. If the caller needs a reservation confirmation, add a reply address to the event and send a distinct accepted or refused reply from the handler. The admission result alone cannot answer that business question. First, send the original events through a real mailbox.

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

`spawn` returns a typed PID or `none` if the name is occupied. An `admitted` reply means the input entered the mailbox. The actor decides the business outcome when it handles the event. Four admitted reservations can therefore leave three seats occupied. In this single-client example the owner runs one turn between calls. For an application that needs confirmation of a particular reservation, have the room send an explicit reply, as in [Typed conversations](conversations.md).

**Try it.** Add five releases and read the state again. Natural-number subtraction stops at zero. Then change the room capacity to four and run the [proof chapter](proofs.md) against your change. The failed theorem will identify the contract your edit changed.
