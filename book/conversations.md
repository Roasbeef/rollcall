# Typed conversations

The pipeline's sink added 4 and 9. Suppose the caller wants to display each result as soon as it comes back. Now the order matters. Give a *coordinator* actor a list, initially empty, and append each answer as it arrives. The coordinator can request both squares in one turn and handle the answers in later turns.

```sh
lake exe demo fan-in
```

The result is `completion order [9, 4]`. A promise is a value one task can wait for and another can supply. The example uses one to hold the job for 2 until the coordinator handles 9. The ordering is reproducible on a single-core machine.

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

## Who receives the square of 3?

Follow the second trip through the loop. The coordinator calls `Turn.ask` with the worker's address. The expression `fun self => .square self value` builds a message. Roll Call supplies the coordinator's current address as `self`. With `value` set to 3, the message asks the worker to square 3 and includes the address for the answer. The coordinator finishes its turn and can handle other messages.

The worker actor receives that request and issues an external job. An *adapter* is the function that performs a job outside the actor's turn. Roll Call gives the job a **ticket** containing the issuing actor's address and a number identifying this submission. Here the issuing actor is the worker. When the adapter finishes, the ticket directs `.finished replyTo 9` back to the worker's mailbox.

There is still one send left. The worker takes `replyTo` from the message and calls `Turn.tell replyTo (.answer 9)`. That address points to the coordinator. When the coordinator dispatches the answer, the list changes from `[]` to `[9]`. A restart can invalidate an address between these steps. A send to the old coordinator then reports `stale` to the runtime's observer, the callback that receives the outcomes of committed turns.

A handler declares commands in order. The scheduler submits them in that order. A service with two adapter workers can complete them in either order. If an application needs input order, put a sequence number in each request and collect answers by that number. A role's event type is a good place to require this information.

## Why does the demonstration always print 9 first?

Sending 2 first controls the order of requests at the worker actor. It gives no guarantee about which adapter call finishes first. The demo explicitly holds the job for 2 on a promise. When the coordinator handles `.answer 9`, its observer resolves that promise. Only then can the held job return 4. Moving that signal to job submission would allow either answer to reach the coordinator first.

There are two kinds of worker here. The worker *actor* owns a mailbox and handles one event at a time. The two adapter workers run concurrently and send results back to that mailbox. The [file pool](worker-pool.md) uses a collector with four adapter workers. The [pipeline](pipeline.md) uses two worker actors and does its small transforms within their turns.

**Try it.** Add `import Examples.FanIn` at the top of `Playground.lean`. Append `#eval ((Examples.FanIn.program false).step [9] (.answer 4)).1`. Lean prints `[9, 4]`. Swap the values so the state is `[4]` and the event is `.answer 9`. Both runs contain the same squares, but the lists preserve different arrival orders.

The demo needs two adapter workers because the job for 2 waits for the job for 3. A file scanner can run into a different limit even with four workers available. What happens if a turn requests more files than the service can accept? [Build a file-scanning worker pool](worker-pool.md)
