import RollCall.Simulation

/-! Four failures of a decoder, with millisecond times selected by a virtual driver. -/
namespace Examples.Supervision
open RollCall

-- ANCHOR: forest
def policy (strategy : RestartStrategy) : RestartPolicy := ⟨strategy, 1, 100⟩

def tree : List (ChildSpec Nat) := [
  ⟨10, none, some (policy .oneForOne)⟩,
  ⟨11, some 10, some (policy .restForOne)⟩,
  ⟨12, some 11, none⟩, ⟨13, some 11, none⟩, ⟨14, some 11, none⟩,
  ⟨15, some 10, none⟩,
  ⟨20, none, some (policy .oneForAll)⟩,
  ⟨21, some 20, none⟩, ⟨22, some 20, none⟩]
-- ANCHOR_END: forest

private abbrev protocol : Protocol Nat := ⟨fun _ => Unit, fun _ => Empty, fun _ => Empty⟩

private def program : Program protocol := fun _ => ⟨(), fun _ event => nomatch event⟩

def run : IO Unit := do
  let (initial, ok) := ({} : Simulation program).startForest tree
  unless ok do throw (IO.userError "invalid supervision tree")
  let mut sim := initial
  for delay in [10, 1, 1, 1] do
    let some decoder := sim.world.lookup 13 | throw (IO.userError "decoder already down")
    let (next, outputs) := (sim.advance delay).crash decoder
    let retired := outputs.filterMap fun
      | .retired addr => some addr.role
      | _ => none
    let restarted := retired.reverse.filterMap fun role =>
      (next.world.lookup role).map fun pid => s!"{role}/{pid.generation}"
    IO.println s!"{next.now} ms  retired {retired}  started {restarted}"
    sim := next
  let some sibling := sim.world.lookup 20 | throw (IO.userError "independent root lost")
  IO.println s!"independent root 20 retained generation {sibling.generation}"

end Examples.Supervision
