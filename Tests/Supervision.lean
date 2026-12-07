import RollCall.Runtime
import Examples.Supervision

namespace Tests.Supervision
open RollCall
open Examples.Supervision (policy tree)

private inductive Event where
  | watch (target : Nat) (pid : Pid target)
  | marker
  | observed (generation : Nat) (reason : ExitReason)

private abbrev protocol : Protocol Nat where
  State _ := List (Option (Nat × ExitReason))
  Event _ := Event
  Job _ := Empty

private def program : Program protocol := fun _ => Behavior.on [] fun
  | .watch _ target => do
    -- Idempotent while active: the first callback wins.
    Turn.monitor target 0 fun d => .observed d.pid.generation d.reason
    Turn.monitor target 0 fun _ => .marker
  | .marker => modify (· ++ [none])
  | .observed g reason => modify (· ++ [some (g, reason)])



private def expect (ok : Bool) (message : String) : IO Unit :=
  unless ok do throw (IO.userError message)

private def requirePid (r : Nat) (p : Option (Pid r)) : IO (Pid r) :=
  match p with
  | some pid => pure pid
  | none => throw (IO.userError s!"no live actor for role {r}")

private def retired (outs : List (Output protocol)) : List Nat :=
  outs.filterMap fun | .retired a => some a.role | _ => none

private def generations (w : World program) (roles : List Nat) : List (Option Nat) :=
  roles.map fun r => (w.lookup r).map (·.generation)

private def validateForest : IO Unit := do
  let w : World program := {}
  let root : ChildSpec Nat := ⟨1, none, some (policy .oneForAll)⟩
  let leaf : ChildSpec Nat := ⟨2, some 1, none⟩
  let zeroWindow : ChildSpec Nat := ⟨1, none, some ⟨.oneForOne, 1, 0⟩⟩
  for invalid in [[], [leaf], [⟨1, none, none⟩], [zeroWindow], [root, leaf, leaf],
      [root, leaf, ⟨3, some 2, none⟩], [root, ⟨3, none, some (policy .oneForOne)⟩, leaf]] do
    let (next, ok) := w.startForest invalid
    expect (!ok && next.directory.next == 0 && next.forest.members.isEmpty) "partial invalid forest"
  let (busy, _) := w.spawn 13
  let (next, ok) := busy.startForest tree
  expect (!ok && next.directory.next == busy.directory.next && (next.lookup 10).isNone)
    "overlapping forest was partially installed"

private def cascade : IO Unit := do
  let (s, ok) := ({} : Simulation program).startForest tree
  let initial := s.world
  expect ok "valid forest rejected"
  let again := s.startForest tree
  expect (!again.2 && again.1.world.directory.next == initial.directory.next) "live forest replaced"
  let peer ← requirePid 13 (initial.lookup 13)
  let (s, outputs) := (s.advance 10).crash peer
  expect (retired outputs == [14, 13]) "restForOne stopped the wrong suffix or order"
  expect (generations s.world [13,14] == [some 9,some 10]) "restart order"
  expect (generations s.world [10,11,12,15,20] == generations initial [10,11,12,15,20]) "sibling changed"
  let (stale, outs) := (s.advance 1000).crash peer
  expect (outs.isEmpty && stale.world.forest.clock == 10 && stale.world.directory.next == 11) "stale failure"
  let peer ← requirePid 13 (s.world.lookup 13)
  let (s, outputs) := (s.advance 1).crash peer
  expect (retired outputs == [14,13,12,11]) "nested escalation ordering"
  expect (generations s.world [11,12,13,14] == [some 11,some 12,some 13,some 14]) "subtree restart ordering"
  let peer ← requirePid 13 (s.world.lookup 13)
  let (s, outputs) := (s.advance 1).crash peer
  expect (retired outputs == [14,13]) "child supervisor did not receive a fresh budget"
  let peer ← requirePid 13 (s.world.lookup 13)
  let (s, outputs) := (s.advance 1).crash peer
  expect (retired outputs == [15,14,13,12,11,10]) "root intensity failed to stop its tree"
  expect ((generations s.world [10,11,12,13,14,15]).all Option.isNone) "dead tree recovered"
  expect (generations s.world [20,21,22] == generations initial [20,21,22]) "escalation crossed roots"
  let sibling ← requirePid 22 (s.world.lookup 22)
  let (s, outputs) := (s.advance 1).crash sibling
  expect (retired outputs == [22,21]) "oneForAll did not include earlier sibling"
  let sibling ← requirePid 22 (s.world.lookup 22)
  let (s, _) := (s.advance 100).crash sibling
  expect ((s.world.lookup 21).isSome && (s.world.lookup 22).isSome) "expired budget blocked restart"
  let root ← requirePid 20 (s.world.lookup 20)
  let (w, outputs) := s.world.stop root
  expect (retired outputs == [22,21,20]) "explicit stop must retire descendants before supervisor"
  expect ((w.spawn 21).2.isNone && (w.startForest tree).2) "static names and forest reinstallation"

private def monitors : IO Unit := do
  let (w, _) := ({ capacity := 1 } : World program).startForest tree
  let target ← requirePid 13 (w.lookup 13)
  let (w, watcher?) := w.spawn 99
  let watcher ← requirePid 99 watcher?
  let (w, _) := w.send watcher (.watch 13 target)
  let (w, _) := w.dispatch
  expect (w.actorMonitors.length == 1) "duplicate monitor registered"
  let (w, _) := w.send watcher .marker
  let (w, _) := w.crashAt target 1
  expect (w.actorMonitors.isEmpty && (w.send watcher .marker).2 == .full) "retirement lost a notification"
  let w := w.dispatch.1.dispatch.1
  expect ((w.inspect watcher).map (·.state) == some [none, some (target.generation, .crashed)])
    "Down did not follow earlier mail exactly once"
  let (w, _) := w.send watcher (.watch 13 target)
  let w := w.dispatch.1.dispatch.1.dispatch.1
  expect ((w.inspect watcher).map (·.state) ==
    some [none, some (target.generation, .crashed), some (target.generation, .unavailable), none])
    "registration on a stale target did not complete immediately"
  let current ← requirePid 13 (w.lookup 13)
  let (w, _) := w.send watcher (.watch 13 current)
  let w := w.dispatch.1
  expect (w.actorMonitors.length == 1) "subscription to replacement PID"
  let (w, _) := w.stop watcher
  let (w, _) := w.spawn 99
  let replacement ← requirePid 99 (w.lookup 99)
  let (w, _) := w.crashAt current 2
  expect (w.actorMonitors.isEmpty && (w.inspect replacement).map (·.size) == some 0)
    "new watcher inherited retired incarnation's monitor"

private def exitReasons : IO Unit := do
  let child : ChildSpec Nat := ⟨2, some 1, none⟩
  let sibling : ChildSpec Nat := ⟨3, some 1, none⟩
  let specs := [⟨1, none, some (policy .oneForAll)⟩, child, sibling]
  let (w, _) := ({} : World program).startForest specs
  let (w, watcher?) := w.spawn 99
  let watcher ← requirePid 99 watcher?
  let failed ← requirePid 2 (w.lookup 2)
  let watched ← requirePid 3 (w.lookup 3)
  let w := (w.send watcher (.watch 3 watched)).1.dispatch.1
  let w := (w.crashAt failed 50).1.dispatch.1
  expect ((w.inspect watcher).map (·.state) == some [some (watched.generation, .shutdown)])
    "sibling in successful oneForAll restart must report shutdown"
  let failed ← requirePid 2 (w.lookup 2)
  let current ← requirePid 3 (w.lookup 3)
  let w := (w.send watcher (.watch 3 current)).1.dispatch.1
  let w := (w.crashAt failed 25).1.dispatch.1
  expect (w.forest.clock == 50 && (w.lookup 1).isNone) "out-of-order time reset the restart window"
  expect ((w.inspect watcher).map (·.state) ==
    some [some (watched.generation, .shutdown), some (current.generation, .intensity)])
    "sibling retired by root budget exhaustion must report intensity"

private def nativeReplay : IO Unit := do
  let frames ← IO.mkRef (#[] : Array (Frame protocol))
  let rt ← Runtime.start program (record := fun f => frames.modify (·.push f))
  try
    expect (← rt.startForest tree) "native forest rejected"
    let target ← requirePid 13 (← rt.lookup 13)
    let watcher ← requirePid 99 (← rt.spawn 99)
    expect ((← rt.send watcher (.watch 13 target)) == .admitted) "native monitor event refused"
    let rebound ← requirePid 13 (← rt.crash target)
    expect (rebound.generation != target.generation) "native actor did not restart"
    let state ← rt.state watcher
    expect (state == some [some (target.generation, .crashed)]) "native actor missed retirement"
    rt.flushObservers
    let history ← frames.get
    expect (history.any (fun f => f.input matches .crashAt ..)) "missing recorded supervision time"
    let (replayed, outputs) ← IO.ofExcept (replayFrames ({scope := target.scope} : World program) history)
    expect (replayed.lookup 13 == some rebound && (replayed.inspect watcher).map (·.state) == state)
      "replayed binding or Down differed from native run"
    expect (retired outputs.toList == [14,13]) "native replay changed teardown order"
  finally rt.close

def run : IO Unit := do
  validateForest
  cascade
  monitors
  exitReasons
  nativeReplay

end Tests.Supervision
