import RollCall.Proofs
import Lean.Elab.Command
import Lean.Util.CollectAxioms

open Lean in
run_cmd do
  let allowed := #[``propext, ``Classical.choice, ``Quot.sound]
  for decl in #[``RollCall.World.live_lt_next, ``RollCall.World.crash_rebinds,
      ``RollCall.World.restart_fresh, ``RollCall.World.stale_complete,
      ``RollCall.World.stale_after_restart, ``RollCall.World.actor_invariant,
      ``RollCall.World.complete_once, ``RollCall.World.complete_full] do
    let axioms ← collectAxioms decl
    let unexpected := axioms.filter (!allowed.contains ·)
    unless unexpected.isEmpty do
      throwError "{decl} depends on unapproved axioms {unexpected}"
    logInfo m!"{decl} depends on {axioms}"
