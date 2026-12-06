# A peer dies during validation

Run the supervised reconnect before reading the implementation.

```sh
lake exe demo reconnect
```

Focus on the last four observations.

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

Use `rt.spawn role true` for a one-for-one supervised child. `rt.crash pid` retires the child and installs a replacement in the same serialized operation. `rt.stop pid` retires it permanently. Name lookup snapshots the current PID. Pass that PID across asynchronous boundaries. Looking the name up again inside a callback changes the owner of a reply.

A caller can subscribe using `rt.watch pid`. Registration returns `none` if the PID has already retired. A registered task resolves with the old PID when the incarnation stops, even when its mailbox is full. Closing the runtime resolves unfinished watches with `none`.

**Try it.** In `Examples/Trace.lean`, move the release of A between an explicit stop and a separate spawn. Then move it before the stop, leave its admitted event queued, and restart. In the second case the ready queue can still reference A. Dispatch checks the destination again before touching the mailbox. The three schedules run in `Tests/Main.lean`.
