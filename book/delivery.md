# Choose which producer arrives first

Two producers send updates to a single receiver. The first emits 1 and 2 in one actor turn. The second emits 3 in its own turn. A protocol that assumes the receiver must see `[1, 2, 3]` has made a scheduling assumption. RollCall lets the test choose a different arrival order while preserving each route's FIFO guarantee.

## Emit a checked send

The producer knows what it tried to send. It needs the receiver's admission outcome before it can decide whether to retry or retire the item. Pass an event constructor to `Turn.tellChecked`. Here `.receipt n` captures the item number and waits for one `Delivery` value. The receiver processes its payload in a later turn.

<!-- source: Examples/Delivery.lean#producers -->
```lean
def actors : Program protocol := fun role => Behavior.on (r := role) {} fun e => do
  match e with
  | .produce destination values =>
    for n in values do Turn.tellChecked destination (.item n) (.receipt n)
  | .item n => modify fun s => { s with values := s.values ++ [n] }
  | .receipt n result =>
    modify fun s => { s with receipts := s.receipts ++ [(n, result)] }
```

## Choose a route in the simulation

Call `Simulation.emitTurn` on each producer's turn. The resulting world holds three envelopes. The receiver's mailbox is still empty. Each envelope contains a typed event and captures the sender's and receiver's roles, runtime scopes and generations. Select the second producer first, then select the first producer twice.

<!-- source: Examples/Delivery.lean#selection -->
```lean
  let (s, _) ← s.deliver ⟨1, p.second⟩ sink
  let (s, _) ← s.deliver ⟨0, p.first⟩ sink
  let (s, _) ← s.deliver ⟨0, p.first⟩ sink
```

Run `lake exe demo delivery` and look for `[3, 1, 2]`. Moving the first line below the other two gives `[1, 2, 3]`. Selecting a route a fourth time returns an error because no envelope remains on it. The test also stops and respawns the receiver between emission and delivery. The old envelope yields `.stale`, and the replacement starts with an empty mailbox. [Runnable example](../Examples/Delivery.lean) · [Delivery tests](../Tests/Delivery.lean)

## Read the two outcomes

| Observation | Interpretation |
| --- | --- |
| `.checked source destination .admitted .admitted` | The payload entered the receiver's mailbox and the feedback event entered the sender's mailbox. |
| `.checked source destination .stale .admitted` | The captured destination has retired. The sender receives its typed negative acknowledgement. |
| `.checked source destination .full .admitted` | The transport limit or the destination mailbox refused the payload. The sender receives the refusal. |
| `.checked source destination .admitted .full` | The payload entered the receiver's mailbox. The sender's mailbox was full when RollCall tried to enqueue its receipt. |

Admission means another turn may eventually consume the event. An application that needs confirmation that a write committed can send that confirmation from the receiver's handler. Ordinary `Turn.tell` reports the outcome to the observer as `.sent` and allocates no receipt event.

Configure `transitLimit := some n` to hold at most `n` outstanding actor sends. Offers arriving at the limit are refused immediately. Accepted envelopes release their transit place on delivery, including attempts to retired or full destinations. The native owner eagerly drains queued envelopes in emission order after each turn. It records the emitter turn and the route choices as separate frames. Simulation can delay a route across several turns and replay can reject an impossible route choice.

## What Lean establishes

`World.deliver_fifo` proves that a chosen route admits its oldest envelope, retaining unrelated earlier envelopes and the entire suffix in order. `World.eager_refines` proves that starting with an empty transport and room for an envelope, emission followed by immediate delivery produces exactly the direct admission's world, result and observer output. This one-hop theorem covers checked receipts and correlated replies. For an entire emitted batch, `World.eager_batch_refines` proves that draining the batch in order leaves the same final world and ordered outputs as directly admitting every envelope. `World.emitEnvelope_bound` proves that an offer preserves the configured occupancy bound. The executable test compares a native recording with its pure replay. [Proofs in World.lean](../RollCall/World.lean)
