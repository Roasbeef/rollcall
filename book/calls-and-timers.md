# A reply that loses the race

A PID identifies a live incarnation. A single incarnation can issue the same query twice. If the first query times out and its reply arrives during the retry, the worker has the right PID and the wrong attempt. Give the worker a `CallRef` when the caller needs at most one result before a deadline.

## Ask a worker with a deadline

The caller chooses a slot key. In the example the worker accepts a request carrying a typed reference back to the caller. Its reply enters the caller's mailbox through ticketed admission.

<!-- source: Examples/ScopedCall.lean#scoped-call -->
```lean
def startQuery (worker : Pid true) (ms : Nat) : Turn protocol false Unit :=
  Turn.call 7 worker .request ms .timeout

def reportAnswer (ref : CallRef false) (value : Nat) : Turn protocol true Unit :=
  Turn.reply ref (.answer value)
```

Run the [two-role example](https://github.com/Roasbeef/rollcall/blob/main/Examples/ScopedCall.lean) with `lake exe demo scoped-call`. The driver holds reply 7 in transit, lets the caller retry, then delivers both results from the worker. The first returns `spent`, the second returns `admitted`, and the caller records only 42. At turn commit the caller reserves a timer slot, issues a fresh serial, arms the deadline, and submits the request in order. The caller's PID and ticket serial together identify this attempt. Applications can still use `Turn.ask` when several replies are meaningful or the application manages its own correlation.

The first **admitted** reply or timeout consumes the ticket. A full mailbox keeps the ticket live, so another eligible delivery can still win. A non-admitted actor send has its disposition exposed by the scheduler. The bounded actor queue does not promise eventual admission of a reply. A timed call whose request is refused can still time out. At the IO boundary `rt.reply ref event` returns the actual delivery disposition.

## Replace or cancel

Arm a keyed timer with `Turn.afterKey key milliseconds event`. Reusing the key replaces the previous timer, including a call deadline installed under that key. Replacement allocates a new serial. A reply can already be in transit when the replacement commits. The scheduler checks its ticket on arrival. In the example a late reply to the first request returns `spent` even though the same caller PID handles the second request.

`Turn.cancelTimer key` cancels the current occupant. For an asynchronous cancellation that must name a specific attempt, keep its reference and use `rt.cancelCall ref`. An already replaced or consumed reference returns `absent`. A retired caller returns `stale`. Cancellation before admission prevents delivery, while an event admitted first stays in FIFO order. The receiver's external work may still complete.

## Bound the agenda

`Runtime.start` and `Service.start` accept `timerLimit`, a per-incarnation maximum. It counts plain `Turn.after` timers, keyed timers, and pending call deadlines. Replacing a key uses its existing slot. A new timer at capacity emits `Output.timerFull`, leaves the serial allocator unchanged, and suppresses the outgoing request for a timed call. At zero capacity every new timer is refused. The observer can record refusals for the host. Size the limit for the protocol's maximum live deadlines when timeouts drive recovery.

Simulation keeps its alarms synchronized with timer ownership after dispatch. Use `Simulation.withWorld` when applying a pure lifecycle operation to a simulation. The live owner also discards alarms once the scheduler has consumed, cancelled, replaced, or retired their tickets. The kernel checks that replacement fits at capacity in `TimerBook.replace_fits`, the bound in `TimerBook.arm_bound`, the superseded ticket in `World.admitTimer_replaces`, and the cancellation race in `World.cancelTimer_blocks_delivery`.
