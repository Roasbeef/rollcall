import RollCall.Proofs
import Examples.Pipeline
import Examples.Permit
import Examples.Retry
import Lean.Elab.Command
import Lean.Util.CollectAxioms

open Lean in
run_cmd do
  let allowed := #[``propext, ``Classical.choice, ``Quot.sound]
  for decl in #[``RollCall.World.live_lt_next, ``RollCall.World.crash_rebinds,
      ``RollCall.World.restart_fresh, ``RollCall.World.stale_complete,
      ``RollCall.World.stale_after_restart, ``RollCall.World.actor_invariant,
      ``RollCall.World.complete_once, ``RollCall.World.complete_full,
      ``Examples.Pipeline.swap_answers, ``Examples.Retry.duplicate, ``Examples.Retry.retains,
      ``Examples.Retry.fresh, ``Examples.Permit.busy, ``Examples.Permit.other_client, ``Examples.Permit.old_release,
      ``Examples.Permit.matching_release] do
    let axioms ← collectAxioms decl
    let unexpected := axioms.filter (!allowed.contains ·)
    unless unexpected.isEmpty do
      throwError "{decl} depends on unapproved axioms {unexpected}"
    logInfo m!"{decl} depends on {axioms}"
