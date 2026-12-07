import RollCall.Recording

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
  exact crashAt_rebinds_one w pid w.forest.clock live supervised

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
    · by_cases eligible : (!c.pending.contains t.serial || (w.workLimit.isSome && c.jobSerials.contains t.serial)) = true
      · simp [complete, hi, eligible] at admitted
      · by_cases room : c.size < w.capacity
        · simp [complete, hi, eligible, room] at admitted
          subst next
          simp [complete, live]
        · simp [complete, hi, eligible, room] at admitted
    · simp [inspect, live] at hi

omit [LawfulHashable R] in
/-- Backpressure preserves the mailbox and the capability to retry the very same ticket. -/
theorem complete_full {t : Ticket r} {c : Cell prog r} (e : p.Event r)
    (live : w.inspect t.owner = some c) (pending : c.pending.contains t.serial)
    (raw : (w.workLimit.isSome && c.jobSerials.contains t.serial) = false)
    (full : w.capacity ≤ c.size) : w.complete t e = (w, .full) := by
  simp [complete, live, pending, raw, Nat.not_lt.mpr full]

omit [LawfulHashable R] in
/-- Publishing a job to a bounded service consumes exactly one slot and stays within the limit. -/
theorem admitJob_count {n : Nat} (work : WorkAdmission R (some n)) (c : Cell prog r)
    (pid : Pid r) (job : p.Job r)
    (published : (admitJob work c pid job).2.2 matches .job ..) :
    let next := (admitJob work c pid job).1
    next.held.size = work.held.size + 1 ∧ next.held.size ≤ n := by
  cases h : work.reserve (Ticket.workKey (⟨pid, c.nextTicket⟩ : Ticket r)) with
  | none => simp [admitJob, h] at published
  | some next =>
    by_cases full : n ≤ c.jobSerials.size + c.replyPositions.size
    · simp [admitJob, h, full] at published
    · simpa [admitJob, h, full] using WorkAdmission.reserve_count h

omit [LawfulHashable R] in
/-- A saturated request produces only the refusal. The cell keeps its original serial and tickets. -/
theorem admitJob_full {n : Nat} (work : WorkAdmission R (some n)) (c : Cell prog r)
    (pid : Pid r) (job : p.Job r) (full : n ≤ work.held.size) :
    admitJob work c pid job = (work, c, .jobFull r pid job) := by
  simp [admitJob, WorkAdmission.reserve_full _ _ full]

omit [LawfulHashable R] in
/-- Worker completion has a terminal receipt under every mailbox load. -/
theorem finishJob_ne_full (t : Ticket r) (e : p.Event r) : (w.finishJob t e).2 ≠ .full := by
  unfold finishJob
  split
  · simp
  · split <;> simp

omit [LawfulHashable R] in
/-- An issued job at a live PID enters the FIFO even when external ingress is full. -/
theorem finishJob_admitted (t : Ticket r) (e : p.Event r) (c : Cell prog r)
    (live : w.inspect t.owner = some c) (pending : c.pending.contains t.serial)
    (reserved : c.jobSerials.contains t.serial) : (w.finishJob t e).2 = .admitted := by
  simp [finishJob, live, pending, reserved]

omit [LawfulHashable R] in
/-- Presenting a timer, call, or unknown ticket to the worker API preserves every actor's
cell, including pending replies and the timer cap. The worker ledger settles only this key. -/
theorem finishJob_wrong_kind (t : Ticket r) (e : p.Event r) (c : Cell prog r)
    (live : w.inspect t.owner = some c) (other : c.jobSerials.contains t.serial = false) :
    w.finishJob t e = ({ w with work := w.work.release t.workKey }, .spent) := by
  simp [finishJob, live, other]

omit [LawfulHashable R] in
/-- A bounded job's result must enter through the worker settlement that returns its credit. -/
theorem complete_reserved_job (t : Ticket r) (e : p.Event r) (c : Cell prog r)
    (live : w.inspect t.owner = some c) (bounded : w.workLimit.isSome)
    (job : c.jobSerials.contains t.serial) : w.complete t e = (w, .spent) := by
  simp [complete, live, bounded, job]

omit [LawfulHashable R] in
/-- A worker cannot abandon a live actor's result slot, even with the exact issued ticket. -/
theorem abandonJob_live (t : Ticket r) (live : w.lookup r = some t.owner) :
    w.abandonJob t = (w, false) := by
  simp [abandonJob, live]

end RollCall.World

namespace RollCall.Input
open World
variable {R : Type} [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R]
variable {p : Protocol R} {prog : Program p}

/-- All scheduler inputs preserve the limit the service was started with. -/
theorem workLimit_apply (w : World prog) (i : Input p) :
    (i.apply w).1.workLimit = w.workLimit := by
  have spawn_limit (v : World prog) (r : R) (supervised : Bool) :
      (v.spawn r supervised).1.workLimit = v.workLimit := by unfold World.spawn; split <;> rfl
  have complete_limit {r : R} (t : Ticket r) (e : p.Event r) :
      (w.complete t e).1.workLimit = w.workLimit := by
    unfold World.complete
    repeat' first | rfl | split
  cases i with
  | abandonJob t => simp only [apply, World.abandonJob]; split <;> rfl
  | spawn r s => exact spawn_limit _ r s
  | send pid e => exact workLimit_send _ pid e
  | cancelTimer t => exact cancelTimer_workLimit _ _
  | complete t e => exact complete_limit t e
  | finishJob t e =>
    simp only [apply, World.finishJob]
    split <;> first | rfl | split <;> rfl
  | monitor pid watcher => simp only [apply, World.monitor]; split <;> rfl
  | startForest specs => exact (World.startForest_work w specs).1
  | stop pid => exact (World.stop_work w pid).1
  | crash pid => exact (World.crashAt_work w pid w.forest.clock).1
  | crashAt pid now => exact (World.crashAt_work w pid now).1
  | dispatch => exact workLimit_dispatch _
  | emitTurn => exact workLimit_emitTurn _
  | deliver a b => exact (work_deliver w a b).1

/-- Between turns, a held reservation survives every input except settlement of its own
worker ticket, by completion or by abandonment after retirement. -/
theorem holds_between_dispatches (w : World prog) {n : Nat} (bounded : w.workLimit = some n)
    (i : Input p) (between : i ≠ .dispatch ∧ i ≠ .emitTurn) (key : WorkKey R) :
    (i.apply w).1.holdsWork key ↔ w.holdsWork key ∧
      match i with
      | .abandonJob t => t.workKey ≠ key ∨ w.lookup _ = some t.owner
      | .finishJob t _ => t.workKey ≠ key
      | _ => True := by
  have spawn_held (v : World prog) (r : R) (s : Bool) :
      (v.spawn r s).1.holdsWork key = v.holdsWork key := by
    unfold World.spawn
    split <;> rfl
  have complete_held {r : R} (t : Ticket r) (e : p.Event r) :
      (w.complete t e).1.holdsWork key = w.holdsWork key := by
    unfold World.complete
    repeat' first | rfl | split
  cases i with
  | abandonJob t =>
    by_cases live : w.lookup _ = some t.owner
    · simp [apply, World.abandonJob, live]
    · have erase {limit : Option Nat} (s : WorkAdmission R limit) (h : limit = some n) :
          key ∈ (s.release t.workKey).held ↔ t.workKey ≠ key ∧ key ∈ s.held := by
        subst limit
        simp [WorkAdmission.release]
      have settled : w.abandonJob t = ({ w with work := w.work.release t.workKey }, true) := by
        simp [World.abandonJob, live]
      have keyEq := congrArg (fun (res : World prog × Bool) => res.1.holdsWork key) settled
      simp only [apply, live, or_false]
      rw [keyEq]
      exact (erase w.work bounded).trans and_comm
  | spawn r s => simp [apply, spawn_held]
  | startForest specs => simp [apply, holdsWork, (World.startForest_work w specs).2]
  | stop pid => simp [apply, holdsWork, (World.stop_work w pid).2]
  | crash pid => simp [apply, World.crash, holdsWork, (World.crashAt_work w pid w.forest.clock).2]
  | crashAt pid now => simp [apply, holdsWork, (World.crashAt_work w pid now).2]
  | send pid e =>
    simp only [apply, and_true, World.send]
    repeat' first | rfl | split
  | cancelTimer t => simp [apply, cancelTimer_holds]
  | complete t e => simp [apply, complete_held]
  | monitor pid watcher =>
    simp only [apply, and_true, World.monitor]
    split <;> rfl
  | dispatch => exact (between.1 rfl).elim
  | emitTurn => exact (between.2 rfl).elim
  | deliver a b => simp only [apply, World.holdsWork, (work_deliver w a b).2, and_true]
  | finishJob t e =>
    have erase {limit : Option Nat} (s : WorkAdmission R limit) (h : limit = some n) :
        key ∈ (s.release t.workKey).held ↔ t.workKey ≠ key ∧ key ∈ s.held := by
      subst limit
      simp [WorkAdmission.release]
    simp only [apply, World.finishJob]
    split <;> first | exact (erase w.work bounded).trans and_comm | split <;> exact (erase w.work bounded).trans and_comm

/-- After any sequence of scheduler inputs the outstanding jobs fit the original limit,
including across dispatch, mailbox backpressure, shutdown of an actor and supervised restart. -/
theorem work_bound_after (inputs : List (Input p)) (w : World prog) {limit : Nat}
    (configured : w.workLimit = some limit) :
    (inputs.foldl (fun v i => (i.apply v).1) w).outstanding ≤ limit := by
  induction inputs generalizing w with
  | nil => exact w.work.bounded limit configured
  | cons i rest ih => exact ih _ ((workLimit_apply w i).trans configured)

end RollCall.Input
