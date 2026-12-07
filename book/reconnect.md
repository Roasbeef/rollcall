# A peer dies during validation

A peer sends a batch numbered 7. A worker starts checking whether the peer can advance to height 40. Before the worker returns, the connection closes. The replacement peer sends its own batch, also numbered 7, this time for height 80. The worker for the first batch has a perfectly good answer to a question the replacement never asked.

Call the original actor A and its replacement B. Both have role 0, the name callers use to find the current peer. Each also has a process ID for its particular lifetime. The runtime assigns a fresh **generation** when it starts B. Run the example with A's result deliberately held until B has issued its own job.

```sh
lake exe demo reconnect
```

Look for the two lines beginning with `job`. The first prints `job 0/0/0 request=7`. Read the three numbers as role 0, generation 0, ticket serial 0. The second prints `job 0/1/0 request=7`. B also starts its ticket sequence at zero. The generation is the one number that changed.

Now read the last four observations. A `release` line prints only the generation and serial. A `dispatch` line prints the role and generation.

```text
release 0/0 RollCall.Delivery.stale
release 1/0 RollCall.Delivery.admitted
dispatch 0/1 Examples.Peer.Event.validated { number := 0, request := 7 } 80
replacement cursor=80 commits=1 pendingTickets=0
```

The first number on each release is the issuing generation. The second is its ticket serial. Both peers issued their first job, so both serials are zero. Their application request numbers also match. Only the captured PID distinguishes the two callbacks.

| When | Actor A | Replacement B | Adapter |
|---|---|---|---|
| First batch | Waiting for request 7 | | Holds A's ticket |
| Disconnect | Retired | Starts with empty state | Still holds A's ticket |
| Second batch | | Waiting for its own request 7 | Holds A's and B's tickets |
| Release A | | State, mailbox and pending ticket preserved | Observes stale |
| Release B and dispatch | | Cursor advances to 80 once | Observes admitted |

## Why checking the receipt alone would miss a bug

The first release returns `stale`. Suppose cleanup then erased “ticket 0 for role 0.” B would lose its own ticket. A test that stopped after checking the stale receipt would pass, and B's valid result would later be refused. The demo snapshots B before releasing A, compares B after the release, then lets B's worker finish. The final cursor of 80 and commit count of one check the part that dropping *both* replies would get wrong.

Lean also checks what happens for arbitrary generations. For a registered, supervised actor, `World.restart_fresh` proves that the replacement has a different PID. `World.stale_after_restart` then proves that calling `World.complete` with the old ticket returns the replacement world paired with `.stale`. Equality of the world includes B's mailbox and pending ticket. A bounded service separately returns the old worker's own slot when that worker finishes. [Guarantees and assumptions](guarantees.md)

## Follow one actor's lifetime

Use `rt.spawn role true` for a one-for-one supervised child. `rt.crash pid` retires the child and installs a replacement in the same serialized operation. `rt.stop pid` retires it permanently. Name lookup snapshots the current PID. Pass that PID across asynchronous boundaries. Looking the name up again inside a callback changes the owner of a reply.

A caller can subscribe using `rt.watch pid`. Registration returns `none` if the PID has already retired. A registered task resolves with the old PID when the incarnation stops, even when its mailbox is full. Closing the runtime resolves unfinished watches with `none`.

**Try it.** In `Examples/Trace.lean`, move the release of A between an explicit stop and a separate spawn. Then move it before the stop, leave its admitted event queued, and restart. In the second case the ready queue can still reference A. Dispatch checks the destination again before touching the mailbox. The three schedules run in `Tests/Main.lean`.

Now keep the *same* actor alive and let its deadline expire. Its generation will still match. What can distinguish two uses of request 7 then? [Deadlines and bounded mailboxes](deadlines.md)
