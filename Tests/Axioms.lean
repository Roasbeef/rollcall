import RollCall.Proofs
import Examples.Composed
import Examples.Exploration
import Examples.Pipeline
import Examples.Permit
import Examples.Retry
import Lean.Elab.Command
import Lean.Util.CollectAxioms

open Lean in
run_cmd do
  let allowed := #[``propext, ``Classical.choice, ``Quot.sound]
  for decl in #[
      ``RollCall.World.live_lt_next, ``RollCall.World.crash_rebinds, ``RollCall.World.restart_fresh,
      ``RollCall.World.stale_complete, ``RollCall.World.stale_after_restart,
      ``RollCall.World.actor_invariant, ``RollCall.World.complete_once,
      ``RollCall.World.complete_full, ``RollCall.World.admitJob_count,
      ``RollCall.World.admitJob_return_reserved, ``RollCall.World.eager_refines,
      ``RollCall.World.deliver_fifo, ``RollCall.World.admitJob_full,
      ``RollCall.World.finishJob_ne_full, ``RollCall.World.finishJob_admitted,
      ``RollCall.World.finishJob_return_bound, ``RollCall.World.finishJob_wrong_kind,
      ``RollCall.World.complete_reserved_job, ``RollCall.Input.history_invariant,
      ``RollCall.Input.projected_invariant, ``Examples.Exploration.producers_exclusive,
      ``RollCall.Program.frame_left, ``RollCall.Program.frame_right,
      ``RollCall.Chunking.program_refines, ``RollCall.Chunking.step_refines,
      ``RollCall.Chunking.Cursor.advance_answer, ``RollCall.Chunking.Cursor.advance_decreases,
      ``RollCall.Chunking.Cursor.advance_stutters, ``RollCall.Chunking.Cursor.advance_commits,
      ``Examples.Composed.room_bound, ``Examples.Composed.calculation_answer,
      ``RollCall.TimerBook.arm_bound, ``RollCall.TimerBook.erase_absent,
      ``RollCall.World.cancelTimer_blocks_delivery, ``RollCall.World.admitTimer_replaces,
      ``RollCall.World.crashAt_lookup_outside, ``RollCall.World.crashAt_stale,
      ``RollCall.World.startForest_invalid, ``RollCall.RestartBudget.within_limit,
      ``RollCall.RestartBudget.exhausted_by_burst, ``RollCall.World.crashAt_exhausted_retires,
      ``RollCall.World.crashAt_restarts_fresh, ``RollCall.Supervision.Forest.root_budget_exhausts,
      ``RollCall.World.stop_retires_subtree, ``RollCall.Supervision.restForOne_suffix,
      ``RollCall.World.watchActor_duplicate, ``RollCall.World.watchActor_unavailable,
      ``RollCall.World.abandonJob_live, ``RollCall.World.reject_oversized_turn,
      ``RollCall.World.emitTurn_committed_within, ``RollCall.World.consumeOnly_state,
      ``RollCall.World.eager_batch_refines, ``RollCall.World.emitEnvelope_bound,
      ``RollCall.World.stop_clears_monitors, ``RollCall.TimerBook.replace_fits,
      ``RollCall.WorkAdmission.reserve_available, ``RollCall.WorkAdmission.reserve_count,
      ``RollCall.WorkAdmission.release_count, ``RollCall.Input.holds_between_dispatches,
      ``RollCall.Input.work_bound_after, ``RollCall.World.dispatch_job_count,
      ``RollCall.World.dispatch_jobs_le, ``Examples.Pipeline.swap_answers,
      ``Examples.Retry.duplicate, ``Examples.Retry.retains, ``Examples.Retry.fresh,
      ``Examples.Permit.busy, ``Examples.Permit.other_client, ``Examples.Permit.old_release,
      ``Examples.Permit.matching_release] do
    let axioms ← collectAxioms decl
    let unexpected := axioms.filter (!allowed.contains ·)
    unless unexpected.isEmpty do
      throwError "{decl} depends on unapproved axioms {unexpected}"
    logInfo m!"{decl} depends on {axioms}"
