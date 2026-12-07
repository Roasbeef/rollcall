import Examples.Composed

namespace Tests.Composition
open RollCall Examples.Composed

-- These handlers use both branches of the role space. Compare the emitted commands themselves
-- so a change that drops a ticket serial, rewrites a generation, or swaps command order fails.
private abbrev probe : Protocol Bool := ⟨fun _ => Unit, fun _ => Nat, fun _ => Unit⟩

private def fingerprint {r : R} (ref : CallRef r) : Nat :=
  ref.ticket.owner.scope * 1000 + ref.ticket.owner.generation * 100 + ref.ticket.serial

private def downCode {r : R} (down : ActorDown r) : Nat :=
  down.pid.scope * 100 + down.pid.generation + (if down.reason = .intensity then 50 else 0)

private def probes : Program probe := fun _ => ⟨(), fun _ _ => ((), [
  .monitor (target := false) ⟨2, 7⟩ 1 downCode,
  .call (to := false) 3 ⟨4, 8⟩ fingerprint 10 99,
  .reply (to := true) ⟨⟨⟨5, 9⟩, 11⟩⟩ 77,
  .tellChecked (to := false) ⟨6, 10⟩ 55 (fun receipt => if receipt = .full then 44 else 33)
])⟩

example : ((Program.compose probes probes) (.inr true)).step () 0 = ((), [
    .monitor (target := .inr false) ⟨2, 7⟩ 1 downCode,
    .call (to := .inr false) 3 ⟨4, 8⟩ fingerprint 10 99,
    .reply (to := .inr true) ⟨⟨⟨5, 9⟩, 11⟩⟩ 77,
    .tellChecked (to := .inr false) ⟨6, 10⟩ 55 (fun receipt => if receipt = .full then 44 else 33)
  ]) := rfl

/-- Interleave a poll and a crash between slices. A replacement restarts at the seed. -/
private def restart : Except String Unit := do
  let program := Chunking.program (· + 1) (0 : Nat) 5 ⟨2, by decide⟩
  let (w, some a) := ({} : World program).spawn () true | throw "spawn failed"
  let (w, _) := w.send a (.resume a)
  let (w, _) := w.send a .poll
  let (w, _) := w.dispatch
  let some before := w.inspect a | throw "actor missing"
  unless before.state.value == 2 && before.state.remaining == 3 && before.state.result?.isNone do
    throw "first slice failed"
  let (w, _) := w.dispatch  -- Poll was ahead of the continuation.
  let some after := w.inspect a | throw "actor missing after poll"
  unless after.state.value == 2 && after.state.remaining == 3 do throw "poll changed cursor"
  let (w, _) := w.crash a
  let some b := w.lookup () | throw "replacement missing"
  let (w, delivery) := w.send a (.resume a)
  unless delivery == .stale do throw "old continuation reached replacement"
  let (w, _) := w.dispatch  -- A ready token for the retired actor may still be queued.
  let some fresh := w.inspect b | throw "missing replacement cell"
  unless fresh.state.value == 0 && fresh.state.remaining == 5 do throw "replacement reused cursor"
  let (w, _) := w.send b (.resume b)
  let done := w.dispatch.1.dispatch.1.dispatch.1
  let some final := done.inspect b | throw "replacement retired"
  unless final.state.result? == some 5 do throw "last partial slice calculated wrong answer"

def run : IO Unit := do
  IO.ofExcept restart
  discard Examples.Composed.run
  IO.println "PASS composed room and worker, 64 slices, interleaved poll, and fresh restart"

end Tests.Composition
