# Connect a pipeline with fan-out and fan-in

The room kept a number from one message to the next. Use that same idea for a running total, but give the arithmetic to other actors. We want the sum of the squares of 2 and 3. One actor sends out the two inputs. Two worker actors square a number each. Both send their answers to the actor that owns the total, called the *sink*.

Run `lake exe demo pipeline`. The line `sum of squares 13` tells you that the sink received 4 and 9. The total alone cannot tell you which answer arrived first.

```text
                  left worker:  2 × 2 = 4
                /                         \
source (2, 3)                               sink: add each answer
                \                         /
                  right worker: 3 × 3 = 9
```

The split is *fan-out*. The two paths back to one sink form *fan-in*. This arrangement also lets the type of data change along the way. A worker receives a number paired with a forwarding address. The sink receives the resulting number.

## Follow the number 2

The caller starts the sink before it starts sending numbers. Spawning the sink gives the caller a PID it can put in the first message. The source receives that address along with the two workers' addresses. It now has everything it needs to send 2 on its way.

Watch the message get smaller. On its first trip it carries both 2 and the sink's address, so the worker can compute a result *and* return it. On its second trip the worker already has the destination. The only value the sink needs in its mailbox is 4.

<!-- source: Examples/Pipeline.lean#stages -->
```lean
def stages : Program protocol
  | .source => Behavior.on () fun start => do
    -- Give both lanes the same sink address so their results meet in one mailbox.
    Turn.tell start.left ⟨2, start.sink⟩
    Turn.tell start.right ⟨3, start.sink⟩
  | .worker _ => Behavior.on () fun item =>
    -- This PID accepts a Nat, so send the square without the routing fields.
    Turn.tell item.sink (item.value * item.value)
  | .sink => Behavior.on 0 fun value =>
    modify fun total => total + value
```

The source receives three live process IDs (PIDs) when the caller starts the pipeline. `start.left` identifies one worker lane. The protocol therefore requires an `Item` at that destination. The brackets `⟨2, start.sink⟩` construct the item from its two fields. At the next stage, `item.sink` identifies a role whose mailbox accepts a natural number.

Try sending `item` to `item.sink` in the worker branch. Lean reports that the sink expects a `Nat`. The destination type caught a wiring mistake before any actors started. Restore the square before running the demo.

## Decide which order matters

In your `Playground.lean`, add `import Examples.Pipeline` beside the other import at the top. Try these two expressions at the end of the file.

```lean
#eval Examples.Pipeline.twoAnswers 10 4 9
#eval Examples.Pipeline.twoAnswers 10 9 4
```

Each expression runs the same sink handler twice. The first turn's state becomes the second turn's starting total. Both print `23`. The compiled `swap_answers` theorem says the same for any starting total and any two answers. It evaluates two calls to the actual sink handler. Changing that handler to overwrite the total breaks the theorem.

Order independence covers exchanging the two arrivals. Dropping or duplicating an answer changes the sum. This example sends one item per lane and gives the sink two mailbox slots, enough for both answers even if neither has dispatched. The caller waits for two dispatches before reading the total. If an actor's send is refused, the observer passes that error to the waiting caller.

A streaming source would need feedback before it could safely reuse those two slots. A retrying source also needs a way to identify duplicates. [Retry and permit examples](coordination.md)

## Choose where parallelism helps

All four actors share one scheduler owner. Their turns run one at a time, and each worker squares its number during one turn. The separate roles let the compiler check the boundaries. For transforms that wait on a socket or take substantial CPU time, a worker actor can submit a job to a service. That lets other turns proceed while the adapter handles the work. [Build a worker pool](worker-pool.md)

**Try it.** Run `lake exe demo fan-in` next. Its coordinator keeps a list of replies, so reversing two different arrivals *does* change its state. The command forces the order to 9 then 4. Compare that list with the pipeline's sum and decide which representation you would use for a display that must preserve input order.

Follow the addresses from startup through the sink in the [complete Lean source](https://github.com/Roasbeef/rollcall/blob/main/Examples/Pipeline.lean).
