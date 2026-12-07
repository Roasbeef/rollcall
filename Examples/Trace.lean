import Examples.Peer

/-!
# Make a race reproducible

To reproduce a late validation, give the driver control over when the worker
returns. Run `lake exe demo record-reconnect /tmp/reconnect.json`, then
`lake exe demo replay /tmp/reconnect.json`. The file records the actions
below. Replay needs no socket, worker thread or wall clock.
-/

namespace Examples.Trace
open RollCall Peer

/-- Each choice records its target and payload. A replay does not invoke a random generator. -/
inductive Action where
  | spawn
  | watch (generation watcher : Nat)
  | batch (generation request height : Nat) (deadline : Option Nat)
  | stop (generation : Nat)
  | crash (generation : Nat)
  | turn
  | release (generation serial : Nat)
  | tick (ms : Nat)  -- Move the virtual clock. A separate fire action delivers a due timer.
  | fire (index : Nat)
  deriving Lean.ToJson, Lean.FromJson, Repr, Inhabited, DecidableEq

/-!
## Give each action a starting point

The simulator starts with an empty world and room for two events per mailbox.
The model also keeps the observations a reader will see on replay.
`apply` takes that model and one action. Its result, `Except String Model`,
either explains why the action failed or contains the next model.
-/

structure Model where
  sim : Simulation peers := { world := { capacity := 2 } }
  log : List String := []

private def requireOk (cond : Bool) (reason : String) : Except String Unit :=
  unless cond do throw reason

def apply (m : Model) (action : Action) : Except String Model := do
  let s := m.sim
  let w := s.world
  -- Rebuild the recorded generation's address in this simulation's scope, zero.
  let pid := fun n => (⟨n, 0⟩ : Pid (0 : Nat))
  match action with
  | .spawn =>
    let (next, added) := w.spawn 0 true
    requireOk added.isSome "role is occupied"
    return { m with sim := s.withWorld next }
  | .watch gen watcher =>
    let (next, ok) := w.monitor (pid gen) watcher
    requireOk ok "monitor target is retired"
    return { m with sim := s.withWorld next }
  | .batch gen req height deadline =>
    let (next, d) := w.send (pid gen) (.batch req height deadline)
    requireOk (d == .admitted) s!"batch admission {reprStr d}"
    return { m with sim := s.withWorld next }
  | .stop gen =>
    requireOk ((w.inspect (pid gen)).isSome) "stop target is retired"
    let (next, out) := w.stop (pid gen)
    return { m with sim := s.withWorld next, log := m.log ++ out.map observe }
  | .crash gen =>
    requireOk ((w.inspect (pid gen)).isSome) "crash target is retired"
    let (next, out) := w.crash (pid gen)
    return { m with sim := s.withWorld next, log := m.log ++ out.map observe }
  | .turn =>
    requireOk (!w.ready.isEmpty) "ready queue is empty"
    -- Run one ready turn and keep any worker jobs or timers it created.
    let (sim, out) := s.dispatch
    return { sim, log := m.log ++ out.map observe }
  | .release gen seq =>
    -- Find the actual job, including the application attempt that left with it.
    let some j := s.jobs.find? (fun j => j.role == 0 && j.ticket.owner.generation == gen &&
      j.ticket.serial == seq) | throw "ticket is absent"
    -- Snapshot the actor currently bound to the role before releasing the held job.
    let before := (w.lookup 0).bind (view w)
    let (sim, d) ← s.releaseRaw (r := 0) ⟨pid gen, seq⟩ (.validated j.job.attempt j.job.height)
    if (w.lookup 0).map Pid.generation != some gen then
      -- A stale receipt is only half the check. The live peer must keep its own ticket.
      requireOk (d == .stale) "violation: old completion admitted"
      requireOk (((sim.world.lookup 0).bind (view sim.world)) == before)
        "violation: stale cleanup changed replacement"
    return { sim, log := m.log ++ [s!"release {gen}/{seq} {reprStr d}"] }
  | .tick ms => return { m with sim := s.advance ms }
  | .fire index =>
    let (sim, d) ← s.fire index
    return { sim, log := m.log ++ [s!"fire {index} {reprStr d}"] }

/-!
## Read the ten actions as a timeline

Generation 0 and its replacement both use request 7 and ticket serial 0.
A `.turn` takes one ready token and can run one handler. A `.release` tries
to put a result in its owner's mailbox. The final turn is what lets the new
peer handle its own result and advance to 80.
-/

def reconnect : List Action := [
  -- A issues serial 0 for height 40. The crash replaces A while that job is still held.
  .spawn, .watch 0 41, .batch 0 7 40 none, .turn, .crash 0,
  -- B issues its own serial 0 for height 80. Deliver A's result first, then B's.
  .batch 1 7 80 none, .turn, .release 0 0, .release 1 0, .turn]

def timeline (history : List Action) : Except String Model := replay {} apply history

/-!
## Generate another ordering

Build the list of actions enabled *now*. A free role can spawn. An occupied
one can crash. A held job stays eligible for release even after a crash.
The data seed supplies values for batch contents. A separate scheduling seed
selects from the list. `fuel` caps the number of actions so every exploration
finishes. The selected actions can be saved even if the generator later changes.
-/

def choices (dataSeed : Nat) (m : Model) : List Action := Id.run do
  let s := m.sim
  let releases := s.jobs.map fun j => Action.release j.ticket.owner.generation j.ticket.serial
  -- Jobs can outlive an empty role, so a release is still a legal choice here.
  let some pid := s.world.lookup 0 | return .spawn :: releases
  let g := pid.generation
  let c := s.world.inspect pid
  let data := (randNat (mkStdGen (dataSeed + (c.map (·.nextTicket)).getD 0 + g)) 0 65535).1
  let mut actions := [.stop g, .crash g, .watch g 41, .tick (data % 5 + 1)]
  if c.any (·.size < s.world.capacity) then
    actions := actions ++ [.batch g (data % 2) (data % 1000) (some (data % 8))]
  -- Listing the same turn twice weights the random choice toward dispatch.
  if !s.world.ready.isEmpty then actions := actions ++ [.turn, .turn]
  actions := actions ++ releases
  for i in [:s.timers.length] do
    if (s.timers[i]?).any (·.due ≤ s.now) then actions := actions ++ [.fire i]
  return actions

def sample (scheduleSeed dataSeed fuel : Nat) : Exploration Action :=
  generate {} (choices dataSeed) apply scheduleSeed fuel

end Examples.Trace
