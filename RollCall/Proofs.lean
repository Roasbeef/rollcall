import RollCall.World

namespace RollCall.World
variable {R : Type} [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R]
variable {p : Protocol R} {prog : Program p} {w : World prog} {r : R}

omit [LawfulBEq R] [LawfulHashable R] in
/-- Every live address predates the next allocation, including in worlds with intervening spawns. -/
theorem live_lt_next {pid : Pid r} (live : w.lookup r = some pid) :
    pid.generation < w.directory.next := by
  unfold lookup at live
  cases h : w.directory.entries[r]? with
  | none => simp [h] at live
  | some n =>
    simp [h] at live
    subst pid
    exact w.directory.bounded r n h

/-- A supervised crash installs the allocation-counter PID. -/
theorem crash_rebinds {pid : Pid r} {c : Cell prog r}
    (live : w.inspect pid = some c) (supervised : c.supervised = true) :
    (w.crash pid).1.lookup r = some ⟨w.directory.next, w.scope⟩ := by
  simp [crash, stop, live, supervised, spawn, lookup, Directory.retire, Directory.bind]

theorem restart_fresh {pid : Pid r} {c : Cell prog r} (registered : w.lookup r = some pid)
    (live : w.inspect pid = some c) (supervised : c.supervised = true) :
    (w.crash pid).1.lookup r ≠ some pid := by
  rw [crash_rebinds live supervised]
  intro h
  have eq := congrArg Pid.generation (Option.some.inj h)
  have lt := live_lt_next registered
  exact (Nat.ne_of_lt lt) eq.symm

omit [LawfulHashable R] in
/-- Equality of the entire world protects every replacement-owned resource. Completion has
no application output channel. The adapter may separately record the returned disposition. -/
theorem stale_complete (ticket : Ticket r) (event : p.Event r)
    (retired : w.lookup r ≠ some ticket.owner) :
    w.complete ticket event = (w, .stale) := by
  simp [complete, inspect, retired]

theorem stale_after_restart {ticket : Ticket r} {c : Cell prog r}
    (registered : w.lookup r = some ticket.owner) (live : w.inspect ticket.owner = some c)
    (supervised : c.supervised = true) (event : p.Event r) :
    let replacement := (w.crash ticket.owner).1
    replacement.complete ticket event = (replacement, .stale) :=
  stale_complete _ _ (restart_fresh registered live supervised)

omit [LawfulHashable R] in
/-- A protocol author proves two local obligations. Every state visible in the scheduler inherits I. -/
theorem actor_invariant {pid : Pid r} {c : Cell prog r} (_live : w.inspect pid = some c)
    {I : p.State r → Prop} (init : I (prog r).init)
    (step : ∀ s e, I s → I ((prog r).step s e).1) : I c.state :=
  c.reachable.invariant init step

omit [LawfulHashable R] in
/-- After an admitted completion, immediately resubmitting that ticket reports spent,
even with a different payload or a now-full mailbox. -/
theorem complete_once {w next : World prog} {r : R} {t : Ticket r} {e : p.Event r}
    (admitted : w.complete t e = (next, .admitted)) (again : p.Event r) :
    next.complete t again = (next, .spent) := by
  cases hi : w.inspect t.owner with
  | none => simp [complete, hi] at admitted
  | some c =>
    by_cases live : w.lookup r = some t.owner
    · by_cases pending : c.pending.contains t.serial
      · by_cases room : c.size < w.capacity
        · simp [complete, hi, pending, room] at admitted
          subst next
          simp [complete, live]
        · simp [complete, hi, pending, room] at admitted
      · simp [complete, hi, pending] at admitted
    · simp [inspect, live] at hi

omit [LawfulHashable R] in
/-- Backpressure preserves the mailbox and the capability to retry the very same ticket. -/
theorem complete_full {t : Ticket r} {c : Cell prog r} (e : p.Event r)
    (live : w.inspect t.owner = some c) (pending : c.pending.contains t.serial)
    (full : w.capacity ≤ c.size) : w.complete t e = (w, .full) := by
  simp [complete, live, pending, Nat.not_lt.mpr full]
end RollCall.World
