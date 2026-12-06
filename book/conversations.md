# Typed conversations

A coordinator needs the squares of 2 and 3. It can submit both requests in one turn. Each answer carries the address to which it belongs, so the worker can send it back even when the responses arrive in reverse order.

```sh
lake exe demo fan-in
```

The result is `completion order [9, 4]`. The example holds the first worker on a promise until the coordinator actually receives 9. The ordering is reproducible on a single-core machine.

Open `Examples/FanIn.lean`. Its role is a Boolean so the whole example fits on one page. The coordinator has role `false` and receives `Gather` messages. The worker has role `true` and receives `Work` messages. The same pattern works with a role such as a peer key or a room number.

<!-- source: Examples/FanIn.lean#conversation -->
```lean
def program : Program protocol
  | false => Behavior.on [] fun e => do
    match e with
    | .start worker =>
      for value in [2, 3] do Turn.ask worker fun self => .square self value
    | .answer value => modify (· ++ [value])
  | true => Behavior.on () fun e => do
    match e with
    | .square replyTo value => Turn.request ⟨replyTo, value⟩
    | .finished replyTo value => Turn.tell replyTo (.answer value)
```

Read the three boundaries in order. `Turn.ask` builds a message with the issuing PID captured as `self`. The destination's role determines the message type. `Turn.request` submits work to the adapter and captures the worker's own incarnation for the return trip. `Turn.tell` sends the finished value to the original coordinator. If the coordinator has restarted, that last send reports `stale` to the commit observer.

A handler declares commands in order. The scheduler submits them in that order. A service with two adapter workers can complete them in either order. If an application needs input order, put a sequence number in each request and collect answers by that number. A role's event type is a good place to require this information.

**Try it.** Swap `.answer value` for `.finished replyTo value` in the last line and compile. Lean expects a coordinator event at that PID. Restore the original line and change the coordinator to sum answers. Its result should be 13 for either arrival order. Keep two workers for this demo because its barrier deliberately holds one worker while the other runs.
