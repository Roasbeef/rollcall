# Make retries and delayed unlocks harmless

Suppose a client sends “credit my account five points” and the reply never arrives. From the client's side, two stories look the same. The request might still be waiting, or the account might already have added the five points. If the client tries again, the account can receive two separate messages for one purchase.

The file scanner intentionally looked up a repeated path twice. For the account, repeating the work would change the balance twice. Give each purchase a number and reuse that number whenever the client retries it. The account now has enough information in its own mailbox to distinguish a retry from a second purchase for the same amount.

## Credit an account once per operation ID

Run `lake exe demo retry`. The account handles three messages in this order.

| Message | Recorded IDs after dispatch | Balance |
|---|---|---:|
| Credit 5 for operation 7 | `[7]` | 5 |
| Credit 3 for operation 8 | `[8, 7]` | 8 |
| Retry the credit for operation 7 | `[8, 7]` | 8 |

Use an ID supplied by the client, stable across its retries. A runtime job ticket identifies one submission. Two separate submissions can have different tickets and still describe the same purchase.

The handler stores the applied ID and increments the balance in the same turn. The theorem starts from any account that already contains the ID. Its conclusion compares the entire state before and after delivery.

<!-- source: Examples/Retry.lean#duplicate -->
```lean
theorem duplicate (s : Account) (c : Credit) (seen : c.id ∈ s.applied) :
    ((ledger ()).step s c).1 = s := by
  -- Unfold the turn until the goal refers to the same post function we just defined.
  change post s c = s
  simp [post, seen]  -- The membership test succeeds by the hypothesis seen.
```

Read `seen : c.id ∈ s.applied` as “the account already contains this credit's ID.” Like `h : s ≤ 3` in the room proof, it names the fact the argument depends on. Here the goal is an equality. Even the list of IDs must be the same after the retry. The `change` tactic exposes the call to `post`, the function the handler uses to update the account. Then `simp [post, seen]` expands that function and uses `seen` to take the branch that returns the original account.

Two companion proofs cover what can happen between the original credit and its retry. `retains` shows that an intervening credit cannot erase an ID. `fresh` shows that a new credit records the ID **and** adds its points. An implementation that ignored all messages would fail the second check.

The applied IDs occupy memory for as long as retries must be recognized. This example keeps them for one actor lifetime. For a persistent account, commit the deduplication record and the balance together in durable storage. Otherwise a crash between those writes can still lose or duplicate a credit.

## Tie an unlock to a particular grant

Run `lake exe demo permit`. Client 7 acquires grant 0. Client 8 tries to acquire the occupied permit. Client 7 releases it, reacquires grant 1, and sends another release for grant 0. Which grant is still held?

Client 7 owns the permit both times. Checking only the client's identity would accept its old release and free the new grant while the client still believed it held the permit. Put a grant number in the release as well. The pair `(7, 0)` can now release the first grant and cannot release the second, `(7, 1)`.

The permit state has two constructors, `free next` and `held client grant`. A state with two holders cannot be expressed by that type. A client can still send a plausible but outdated message. The release handler compares both the client and the grant. The following theorem covers that error for *any* two distinct grant numbers.

<!-- source: Examples/Permit.lean#oldGrant -->
```lean
theorem old_release (owner current old : Nat) (different : old ≠ current) :
    ((permit ()).step (.held owner current) (.release owner old)).1 = .held owner current := by
  -- Expose the state transition. The underscore keeps the goal's original right-hand side.
  change next (.held owner current) (.release owner old) = _
  simp [next, different]
```

The demo ends in `held 7 1`. If you remove the grant comparison from the handler, the duplicate release frees grant 1, and Lean rejects `old_release`. If you make the handler ignore every release, Lean rejects `matching_release`. Run `lake build Examples.Permit` after each edit and restore the original comparison when you finish.

## What would a distributed lock need?

The local permit has one authority and one sequence of turns. Two runtimes can each construct `free 0` and both grant ownership. Even one runtime can restart its permit actor at zero. A delayed client with an old token then has a number the new actor might reuse.

A distributed design needs an authority that agrees on grant order across failures. A common design uses a replicated consensus log to grant a monotonically increasing *fencing token*. The protected resource must check that token when applying a write and reject tokens older than the highest one it has accepted. A timeout alone cannot stop a paused client from waking up and writing after its lease expires.

For example, Alice receives token 21, pauses, and loses the lease. Bob receives token 22 and writes to storage. If storage has retained 22, it can reject Alice's later write carrying 21. The local theorem above concerns a release at the permit actor. A proof of this storage protocol would also need the authority's durable token order and the storage-side check. [Guarantees and assumptions](guarantees.md)

A worker result can go astray in much the same way as a delayed release. What happens when the client keeps its name but a new actor now occupies it? [A peer dies during validation](reconnect.md)

Both source files include the complete handlers, their proofs, and the schedules used by the demos. [Credit example](https://github.com/Roasbeef/rollcall/blob/main/Examples/Retry.lean) · [Permit example](https://github.com/Roasbeef/rollcall/blob/main/Examples/Permit.lean)
