import RollCall.WorkAdmission
import Std.Data.HashMap.Lemmas

namespace RollCall

inductive Delivery where
  | admitted | stale | full | spent
  deriving Repr, DecidableEq, Inhabited

structure Address (R : Type) where
  role : R
  pid : Pid role

structure Down (R : Type) extends Address R where
  watcher : Nat

/-- Committed observations and adapter submissions, in order. -/
inductive Output {R : Type} (p : Protocol R) where
  | dispatched (r : R) (pid : Pid r) (event : p.Event r)
  | job (r : R) (ticket : Ticket r) (work : p.Job r)
  | jobFull (r : R) (owner : Pid r) (work : p.Job r)
  | timer (r : R) (ticket : Ticket r) (ms : Nat) (event : p.Event r)
  | sent (address : Address R) (result : Delivery)
  | down (notice : Down R)

def Output.isJob {p : Protocol R} : Output p → Bool
  | .job .. => true
  | _ => false

structure Cell {p : Protocol R} (prog : Program p) (r : R) where
  state : p.State r
  reachable : LocalReachable (prog r) state
  mailbox : Std.Queue (p.Event r) := ∅
  size : Nat := 0
  nextTicket : Nat := 0
  pending : Std.HashSet Nat := ∅
  watchers : List Nat := []
  supervised : Bool := false

/-- The registry owns generation allocation. Its upper bound is maintained by construction. -/
structure Directory (R : Type) [BEq R] [Hashable R] where
  next : Nat := 0
  entries : Std.HashMap R Nat := ∅
  bounded : ∀ (r : R) (n : Nat), entries[r]? = some n → n < next := by simp

variable {R : Type} [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R]

def Directory.bind (d : Directory R) (r : R) : Directory R where
  next := d.next + 1
  entries := d.entries.insert r d.next
  bounded := by
    intro k n h
    rw [Std.HashMap.getElem?_insert] at h
    split at h
    · cases h; exact Nat.lt_succ_self _
    · exact Nat.lt_trans (d.bounded _ _ h) (Nat.lt_succ_self _)

def Directory.retire (d : Directory R) (r : R) : Directory R where
  next := d.next
  entries := d.entries.erase r
  bounded := by
    intro k n h
    rw [Std.HashMap.getElem?_erase] at h
    split at h
    · contradiction
    · exact d.bounded _ _ h

structure World {R : Type} [BEq R] [Hashable R] {p : Protocol R} (prog : Program p) where
  scope : Nat := 0
  directory : Directory R := {}
  cells : Std.DHashMap R (Cell prog) := ∅
  ready : Std.Queue (Address R) := ∅
  capacity : Nat := 64
  workLimit : Option Nat := none
  work : WorkAdmission R workLimit := {}

namespace World
variable {p : Protocol R} {prog : Program p}

/-- Count tracked slots, including work owned by retired actors. Unlimited services track none. -/
def outstanding (w : World prog) : Nat := w.work.held.size

/-- True when this job's reservation still occupies a service slot. -/
def holdsWork (w : World prog) (key : WorkKey R) : Prop := key ∈ w.work.held

def lookup (w : World prog) (r : R) : Option (Pid r) :=
  (w.directory.entries[r]?).map (fun n => ⟨n, w.scope⟩)

def spawn (w : World prog) (r : R) (supervised := false) : World prog × Option (Pid r) :=
  if (w.lookup r).isSome then (w, none)
  else
    let cell : Cell prog r := { state := (prog r).init, reachable := .initial, supervised }
    ({ w with directory := w.directory.bind r, cells := w.cells.insert r cell },
      some ⟨w.directory.next, w.scope⟩)

def inspect (w : World prog) {r : R} (pid : Pid r) : Option (Cell prog r) :=
  if w.lookup r = some pid then w.cells.get? r else none

private def put (w : World prog) {r : R} (cell : Cell prog r) : World prog :=
  { w with cells := w.cells.insert r cell }

private def enqueue (w : World prog) {r : R} (pid : Pid r) (cell : Cell prog r)
    (e : p.Event r) : World prog :=
  let ready := if cell.size == 0 then w.ready.enqueue ⟨r, pid⟩ else w.ready
  let updated := { cell with mailbox := cell.mailbox.enqueue e, size := cell.size + 1 }
  { w with ready, cells := w.cells.insert r updated }

omit [LawfulHashable R] in
@[simp] private theorem inspect_enqueue {w : World prog} {pid : Pid r} (c : Cell prog r)
    (e : p.Event r) (live : w.lookup r = some pid) :
    (enqueue w pid c e).inspect pid =
      some { c with mailbox := c.mailbox.enqueue e, size := c.size + 1 } := by
  unfold lookup at live
  simp [inspect, enqueue, lookup, live]

def send (w : World prog) {r : R} (pid : Pid r) (e : p.Event r) : World prog × Delivery :=
  match w.inspect pid with
  | none => (w, .stale)
  | some c => if c.size < w.capacity then (enqueue w pid c e, .admitted) else (w, .full)

/-- Full keeps the ticket retryable. A second successful delivery is impossible for this ticket. -/
def complete (w : World prog) {r : R} (t : Ticket r) (e : p.Event r) : World prog × Delivery :=
  match w.inspect t.owner with
  | none => (w, .stale)
  | some c =>
    if !c.pending.contains t.serial then (w, .spent)
    else if c.size < w.capacity then
      (enqueue w t.owner { c with pending := c.pending.erase t.serial } e, .admitted)
    else (w, .full)

/-- Only the managed worker returns its reservation. Retirement alone cannot stop external IO. -/
def finishJob (w : World prog) {r : R} (t : Ticket r) (e : p.Event r) : World prog × Delivery :=
  let (next, d) := w.complete t e
  if d == .full then (next, d)
  else ({ next with work := next.work.release t.workKey }, d)

def monitor (w : World prog) {r : R} (pid : Pid r) (watcher : Nat) : World prog × Bool :=
  match w.inspect pid with
  | none => (w, false)
  | some c => (put w { c with watchers := c.watchers.insert watcher }, true)

/-- Stop at a turn boundary. Queued ready tokens are checked again at dispatch. -/
def stop (w : World prog) {r : R} (pid : Pid r) : World prog × List (Output p) :=
  match w.inspect pid with
  | none => (w, [])
  | some c =>
    ({ w with directory := w.directory.retire r, cells := w.cells.erase r },
     c.watchers.map fun watcher => .down ⟨⟨r, pid⟩, watcher⟩)

/-- Fail a child. Only a designated child restarts, always with a fresh mailbox and state. -/
def crash (w : World prog) {r : R} (pid : Pid r) : World prog × List (Output p) :=
  let supervised := (w.inspect pid).any (·.supervised)
  let (stopped, notices) := w.stop pid
  (if supervised then (stopped.spawn r true).1 else stopped, notices)

private inductive Prepared {R : Type} (p : Protocol R) where
  | deliver {r : R} (dst : Pid r) (event : p.Event r)
  | publish (out : Output p)

private def issue (c : Cell prog r) : Cell prog r :=
  { c with nextTicket := c.nextTicket + 1, pending := c.pending.insert c.nextTicket }

/-- The only transition that publishes a worker job. A refusal allocates no actor ticket. -/
def admitJob {limit : Option Nat} (work : WorkAdmission R limit) (c : Cell prog r)
    (pid : Pid r) (job : p.Job r) : WorkAdmission R limit × Cell prog r × Output p :=
  let t : Ticket r := ⟨pid, c.nextTicket⟩
  match work.reserve t.workKey with
  | some next => (next, issue c, .job r t job)
  | none => (work, c, .jobFull r pid job)

private def prepare {limit : Option Nat} (work : WorkAdmission R limit) (c : Cell prog r)
    (pid : Pid r) (cmd : Command p r) : WorkAdmission R limit × Cell prog r × Prepared p :=
  match cmd with
  | .tell dst e => (work, c, .deliver dst e)
  | .ask dst build => (work, c, .deliver dst (build pid))
  | .request job =>
    let (next, cell, out) := admitJob work c pid job
    (next, cell, .publish out)
  | .after ms e => (work, issue c, .publish (.timer r ⟨pid, c.nextTicket⟩ ms e))

private def submit (w : World prog) (cmd : Prepared p) : World prog × Output p :=
  match cmd with
  | .publish out => (w, out)
  | .deliver dst e => let (next, d) := w.send dst e; (next, .sent ⟨_, dst⟩ d)

private def prepareAll {limit : Option Nat} (pid : Pid r) (work : WorkAdmission R limit)
    (cell : Cell prog r) (rev : List (Prepared p)) :
    List (Command p r) → WorkAdmission R limit × Cell prog r × List (Prepared p)
  | [] => (work, cell, rev.reverse)
  | cmd :: rest =>
    let (next, cell, action) := prepare work cell pid cmd
    prepareAll pid next cell (action :: rev) rest

private def submitAll (w : World prog) (rev : List (Output p)) :
    List (Prepared p) → World prog × List (Output p)
  | [] => (w, rev.reverse)
  | cmd :: rest =>
    let (next, out) := submit w cmd
    submitAll next (out :: rev) rest

/-- Run at most one FIFO message. One ready token per nonempty live mailbox gives round robin. -/
def dispatch (w : World prog) : World prog × List (Output p) := Id.run do
  let some (addr, rest) := w.ready.dequeue? | return (w, [])
  let base := { w with ready := rest }
  let some c := base.inspect addr.pid | return (base, [])
  let some (e, remaining) := c.mailbox.dequeue? | return (base, [])
  let result := (prog addr.role).step c.state e
  let updated := { c with state := result.1, reachable := .turn c.reachable e,
                          mailbox := remaining, size := c.size - 1 }
  let ready := if remaining.isEmpty then rest else rest.enqueue addr
  let (work, cell, cmds) := prepareAll addr.pid base.work updated [] result.2
  let committed := put { base with ready, work } cell
  return submitAll committed [.dispatched addr.role addr.pid e] cmds

omit [LawfulHashable R] in
@[simp] theorem workLimit_send (w : World prog) (pid : Pid r) (e : p.Event r) :
    (w.send pid e).1.workLimit = w.workLimit := by
  unfold send
  split <;> first | rfl | split <;> rfl

private def Prepared.isJob : Prepared p → Bool
  | .publish out => out.isJob
  | .deliver .. => false

omit [LawfulHashable R] in
private theorem prepare_count {n : Nat} (s : WorkAdmission R (some n)) (c : Cell prog r)
    (pid : Pid r) (cmd : Command p r) :
    let (next, _, out) := prepare s c pid cmd
    next.held.size = s.held.size + (if out.isJob then 1 else 0) := by
  cases cmd <;> try rfl
  case request job =>
    cases h : s.reserve (Ticket.workKey (⟨pid, c.nextTicket⟩ : Ticket r)) with
    | none => simp [prepare, admitJob, h, Prepared.isJob, Output.isJob]
    | some next => simpa [prepare, admitJob, h, Prepared.isJob, Output.isJob] using
        (WorkAdmission.reserve_count h).1

omit [LawfulHashable R] in
private theorem prepareAll_count {limit : Option Nat} {n : Nat} (configured : limit = some n)
    (pid : Pid r) (s : WorkAdmission R limit) (c : Cell prog r) (rev : List (Prepared p))
    (cmds : List (Command p r)) :
    let (next, _, outs) := prepareAll pid s c rev cmds
    next.held.size + rev.countP Prepared.isJob = s.held.size + outs.countP Prepared.isJob := by
  subst limit
  induction cmds generalizing s c rev with
  | nil => simp [prepareAll]
  | cons cmd rest ih =>
    rcases h : prepare s c pid cmd with ⟨next, cell, out⟩
    have one := prepare_count s c pid cmd
    have tail := ih (s := next) (c := cell) (rev := out :: rev)
    simp only [prepareAll, h, List.countP_cons] at one tail ⊢
    omega

omit [LawfulHashable R] in
private theorem submitAll_counts (w : World prog) (rev : List (Output p)) (cmds : List (Prepared p)) :
    let (next, outs) := submitAll w rev cmds
    next.workLimit = w.workLimit ∧ next.work.held.size = w.work.held.size ∧
      outs.countP Output.isJob = rev.countP Output.isJob + cmds.countP Prepared.isJob := by
  induction cmds generalizing w rev with
  | nil => simp [submitAll]
  | cons cmd rest ih =>
    have tail := ih (submit w cmd).1 ((submit w cmd).2 :: rev)
    have step : (submit w cmd).1.workLimit = w.workLimit ∧
        (submit w cmd).1.work.held.size = w.work.held.size ∧
        (submit w cmd).2.isJob = cmd.isJob := by
      cases cmd with
      | publish out => exact ⟨rfl, rfl, rfl⟩
      | deliver pid e =>
        refine ⟨workLimit_send _ _ _, ?_, rfl⟩
        change (w.send pid e).1.outstanding = w.outstanding
        unfold send
        split <;> first | rfl | split <;> rfl
    simpa [submitAll, List.countP_cons, step.1, step.2.1, step.2.2, Nat.add_assoc,
      Nat.add_left_comm, Nat.add_comm] using tail

omit [LawfulHashable R] in
/-- Sending prepared messages can change mailboxes but keeps the configured service limit. -/
theorem workLimit_dispatch (w : World prog) : w.dispatch.1.workLimit = w.workLimit := by
  unfold dispatch
  dsimp only [Id.run, Bind.bind, Pure.pure, Id.instMonad]
  split <;> try rfl
  split <;> try rfl
  split <;> try rfl
  exact (submitAll_counts _ _ _).1

omit [LawfulHashable R] in
/-- Count the actual worker outputs of a whole turn, including a burst from one event.
Every emitted job is charged, and all previously outstanding jobs retain their slots. -/
theorem dispatch_job_count (w : World prog) {n : Nat} (configured : w.workLimit = some n) :
    w.dispatch.1.outstanding = w.outstanding + w.dispatch.2.countP Output.isJob := by
  unfold dispatch
  dsimp only [Id.run, Bind.bind, Pure.pure, Id.instMonad]
  split <;> try rfl
  split <;> try rfl
  split <;> try rfl
  unfold outstanding
  rw [(submitAll_counts _ _ _).2.1, (submitAll_counts _ _ _).2.2]
  simp only [List.countP_cons, Output.isJob, List.countP_nil, Bool.false_eq_true,
    ite_false, Nat.zero_add]
  rw [← prepareAll_count configured]
  rfl

omit [LawfulHashable R] in
/-- A turn can publish only as many jobs as there were free slots on entry. -/
theorem dispatch_jobs_le (w : World prog) {n : Nat} (configured : w.workLimit = some n) :
    w.outstanding + w.dispatch.2.countP Output.isJob ≤ n := by
  rw [← dispatch_job_count w configured]
  exact w.dispatch.1.work.bounded n ((workLimit_dispatch w).trans configured)

end World
end RollCall
