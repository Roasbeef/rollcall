# Find the schedule that leaves a caller waiting

A caller sends a question and waits for an answer. Its server handles one message at a time and has room for one waiting message. A second producer can send the server a ping. The server has no work to do for that ping, but the ping still needs a place in its mailbox. Can these three participants finish sending everything and still leave the caller waiting?

Run the example from the checkout.

```sh
lake exe demo search
```

```text
caller still waiting after ["ping","turn","turn"]
```

The caller already has a start message in its mailbox when the search begins. In the first step the other producer puts its ping in the server's mailbox. In the second step the caller handles its start message and tries to send the question. The destination is full. This example deliberately gives the caller no recovery action for the refused send. In the third step the server consumes the ping. Both mailboxes are now empty, the caller is still waiting, and the other producer has used its only send.

Move the ping one step later. The caller gets a turn first and puts its question in the server's mailbox. The ping is now the send that fails. When the server handles the question, it sends an answer to the caller. One last turn handles the answer. The tests replay both schedules against the same two actors. [Example](https://github.com/Roasbeef/rollcall/blob/main/Examples/Exploration.lean) · [Tests](https://github.com/Roasbeef/rollcall/blob/main/Tests/Explorer.lean)

## Tell the search what can happen

The scenario holds a `Simulation`, the two actor addresses, and a Boolean recording whether the ping producer has sent its message. From each scenario, `enabled` lists every choice that can still occur. It offers a turn whenever the ready queue has an actor to dispatch and a ping until the other producer has sent one. Its `step` function performs the choice using the real simulator or `World.send`. If `enabled` offers an action that `step` rejects, the search returns an invalid-step witness with the rejected action included.

The distinction between success and deadlock comes from the application. Here `terminal` checks the caller's state. Once it has handled an answer, the scenario can end. If the caller is still waiting and no actions remain, the search reports deadlock. This conclusion depends on the environment you described. A service with an incoming connection or a due timer must make those inputs available to the search if they could let it continue.

For the following experiments, create `Search.lean` beside `lakefile.toml` and run `lake env lean Search.lean`.

```lean
import Examples.Exploration
open RollCall Examples.Exploration

#eval show Except String (SearchOutcome Action) from do
  let start ← initial
  return (model.search start { maxDepth := 6, maxStates := 100 }).outcome
```

`search` examines all schedules of length zero, then length one, then length two. When it reports a failure, the history has the fewest actions needed to reach a failure in that scenario. Lists of enabled choices determine which of two equally short witnesses you receive. Pass that list of actions to `replay` with the same starting state and step function to inspect the final world.

Change `maxDepth` to 2. The explorer stops before the final turn that consumes the ping and reports `.limited .depth`. A state budget also limits the number of nodes the search can retain. `.exhausted` means the search checked the whole reachable graph for the supplied choices and predicate. A limit means it could have found more by continuing. Terminal states and violations exactly at the depth boundary still get checked.

## When two paths meet

Ordinary `search` keeps both histories when they reach the same state. For a finite protocol with many interleavings, checking the same future twice can dominate the run. `searchBy` takes a state key and explores the first state it reaches under each distinct key. Breadth-first order means that state was reached by a shortest path.

Use a key only when states with equal keys have the same observations and the same enabled actions. Each such action must produce the same failure or lead to states that again have equal keys. In this example, two states can have identical actor-local Booleans and different mailbox contents. Using only the Booleans as a key would merge states with different futures. Ready order, held jobs, timers, a message in flight, and the external producer's remaining choices can all affect a simulation. Use the full schedule search when you have no suitable key.

## A busy system can still starve one request

Deadlock has no enabled action. Starvation can persist while the system keeps moving. Suppose a client is waiting in state 1. The scheduler can service it by moving to state 3, or it can handle other traffic by moving to state 2 and back to state 1. The history `1 → 2 → 1` leaves the same client waiting at the same starting state. Repeating those two choices postpones service indefinitely.

`starvationBy` searches for that return to the same state key through one or more steps. Supply a predicate for the request being pending and a predicate identifying a step that makes progress for it. The search can start tracking a cycle at any pending state. Progress or disappearance of the request ends that candidate cycle. The returned `.starvation cycleStart` marks where to split the witness. Replay the prefix once to reach the anchor, then replay the suffix to come back to its key.

The key must preserve the pending and progress observations as well as the scheduler's choices. The resulting cycle witnesses a possible infinite schedule if those choices can keep repeating. If your runtime promises service to a continuously enabled action, a cycle that always skips that action may violate the fairness assumption. Include scheduling restrictions in the model before drawing conclusions about that runtime. [Executable cycle test](https://github.com/Roasbeef/rollcall/blob/main/Tests/Explorer.lean)

## Prove a property that relates two actors

Now consider two actors that submit jobs to a service with one outstanding slot. Both can issue ticket serial zero. Can workers for those two distinct actors both hold a slot at once? The property mentions the service-wide table of reservations and the identities of two producers. Looking at either actor's state alone misses the shared resource.

`Examples.Exploration.producers_exclusive` answers the question for every finite history of scheduler inputs. Start with a service configured for one slot. Every input preserves that configuration. At the end of the history the set of outstanding jobs therefore has size at most one. Each reservation key contains its actor role. The two roles differ, so their keys differ. If the table contained both keys, erasing the first would leave the second in a table whose size is now zero. Lean rules out that possibility. The proof also applies when one of the issuing actors has retired while its worker still runs.

To prove a different global property, write it as a predicate on `World prog`. The predicate can inspect multiple live cells, queued events, in-flight messages, and reserved tickets together. `Input.history_invariant` asks for a proof in the starting world and a proof that an allowed input preserves the predicate when run by `Input.apply`. The conclusion holds after every history satisfying that environment contract. `Input.permitted_all` admits every input. If you assume only a given producer can submit a request, put that assumption in the contract so readers can see the scope of the proof.

For an invariant that depends on a particular observation, `Input.projected_invariant` handles steps that leave the observation equal. You supply the argument for steps that could change it. The one-slot proof uses the configured limit as its observation and discharges all inputs with the scheduler's existing limit-preservation theorem. [History induction](https://github.com/Roasbeef/rollcall/blob/main/RollCall/GlobalInvariant.lean) · [Two-producer proof](https://github.com/Roasbeef/rollcall/blob/main/Examples/Exploration.lean)
