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
      -- Roll Call supplies the coordinator's PID as self for each outgoing request.
      for value in [2, 3] do Turn.ask worker fun self => .square self value
    | .answer value => modify (· ++ [value])
  | true => Behavior.on () fun e => do
    match e with
    | .square replyTo value => Turn.request ⟨replyTo, value⟩
    -- The adapter has returned to the worker. Forward its answer to the waiting coordinator.
    | .finished replyTo value => Turn.tell replyTo (.answer value)
```

Read the three boundaries in order. `Turn.ask` builds a message with the issuing PID captured as `self`. The destination's role determines the message type. `Turn.request` submits work to the adapter and captures the worker's own incarnation for the return trip. `Turn.tell` sends the finished value to the original coordinator. If the coordinator has restarted, that last send reports `stale` to the commit observer.

A handler declares commands in order. The scheduler submits them in that order. A service with two adapter workers can complete them in either order. If an application needs input order, put a sequence number in each request and collect answers by that number. A role's event type is a good place to require this information.

## Why does the demonstration always print 9 first?

Sending 2 first controls the order of requests at the worker actor. It gives no guarantee about which adapter call finishes first. The demo explicitly holds the job for 2 on a promise. When the coordinator handles `.answer 9`, its observer resolves that promise. Only then can the held job return 4. Moving that signal to job submission would allow either answer to reach the coordinator first.

There are two kinds of worker here. The worker *actor* owns a mailbox and handles one event at a time. The two adapter workers run concurrently and send results back to that mailbox. The [file pool](worker-pool.md) uses a collector with four adapter workers. The [pipeline](pipeline.md) uses two worker actors and does its small transforms within their turns.

**Try it.** Swap `.answer value` for `.finished replyTo value` in the last line and compile. Lean expects a coordinator event at that PID. Restore the original line and change the coordinator to sum answers. Its result should be 13 for either arrival order. Keep two workers for this demo because its barrier deliberately holds one worker while the other runs.
