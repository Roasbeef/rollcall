# Deadlines and bounded mailboxes

A timeout is an event. If a validation and a timeout are both ready, the actor needs a rule for whichever event it sees second. A separate problem arises when no event can enter because the mailbox is full. Work through both before adding retries to an adapter.

```sh
lake exe demo deadline
lake exe demo backpressure
```

## The timeout wins

The peer submits a validation with `Turn.request` and arms a timer with `Turn.after`. Both outputs capture its PID. At virtual time 5 the timer fires, the actor handles the timeout, and a new batch reuses request number 7. The original validation is still valid work for this incarnation and may enter its mailbox. The handler compares its application attempt number with the pending attempt. Only the new attempt advances the cursor.

Three identifiers serve different purposes. The PID identifies the actor lifetime. The ticket identifies one scheduler submission within that lifetime. The application attempt groups a job and a timer into one decision. A timeout ends the application's wait. External IO may still finish and require cleanup of its own.

## The mailbox fills

The second demo fills a capacity-two mailbox before validation completes. The first release reports `full`. The ticket stays pending and the adapter retains the result. After dispatch makes room, retrying the same result reports `admitted`. Releasing the consumed ticket again reports `spent`.

You can work out who owns the result after each step. At `full`, the actor has a pending serial and the worker still has the computed height. After `admitted`, the serial is gone and the mailbox holds the validation event. Only after dispatch can the cursor change. Repeating expensive validation on `full` wastes work and could read a different input. Retry the computed event with its original ticket.

A raw adapter owns the retry after `full`. The managed service retries an already-computed result. Its worker stays occupied until admission, retirement, or shutdown. A fire-and-forget actor-to-actor tell reports its admission through `Output.sent`. Design an acknowledgment, retry policy, or application-level limit if a particular message must reach its destination.

**Try it.** Set a timer to fire at exactly the validation deadline in the simulator. Run one schedule that releases validation before firing and another in the opposite order. Dispatch the two admitted events in FIFO order each time. The first matching terminal event clears the pending attempt.
