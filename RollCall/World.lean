import RollCall.WorkAdmission
import RollCall.Supervision
import Std.Data.HashMap.Lemmas

namespace RollCall

structure Address (R : Type) where
  role : R
  pid : Pid role

/-- Both endpoints capture an incarnation. Payload and optional feedback have role-indexed types. -/
structure Envelope {R : Type} (p : Protocol R) where
  source : Address R
  destination : Address R
  event : p.Event destination.role
  receipt : Option (Delivery → p.Event source.role) := none
  ticket : Option Nat := none

def Address.same [BEq R] (a b : Address R) : Bool :=
  a.role == b.role && a.pid.generation == b.pid.generation && a.pid.scope == b.pid.scope

def Envelope.onRoute [BEq R] {p : Protocol R} (source destination : Address R)
    (e : Envelope p) : Bool :=
  e.source.same source && e.destination.same destination

structure Down (R : Type) extends Address R where
  watcher : Nat

/-- A registration belongs to two exact incarnations. Its event constructor is pure. -/
structure ActorMonitor {R : Type} (p : Protocol R) where
  watcher : Address R
  target : Address R
  key : Nat
  onDown : ActorDown target.role → p.Event watcher.role

/-- Committed observations and adapter submissions, in order. -/
inductive Output {R : Type} (p : Protocol R) where
  | dispatched (r : R) (pid : Pid r) (event : p.Event r)
  | turnRejected (r : R) (pid : Pid r) (event : p.Event r) (commandLimit : Nat)
  | job (r : R) (ticket : Ticket r) (work : p.Job r)
  | jobFull (r : R) (owner : Pid r) (work : p.Job r)
  | timer (r : R) (ticket : Ticket r) (ms : Nat) (event : p.Event r)
  | checked (source destination : Address R) (result feedback : Delivery)
  | timerFull (r : R) (owner : Pid r) (key : Option Nat)
  | timerCancelled (r : R) (owner : Pid r) (key : Nat) (result : TimerCancel)
  | sent (address : Address R) (result : Delivery)
  | down (notice : Down R)
  | retired (address : Address R)
  | monitored (watcher target : Address R) (key : Nat) (live : Bool)

def Output.isJob {p : Protocol R} : Output p → Bool
  | .job .. => true
  | _ => false

structure Cell {p : Protocol R} (prog : Program p) (r : R) where
  state : p.State r
  reachable : LocalReachable (prog r) state
  mailbox : Std.Queue (p.Event r) := ∅
  size : Nat := 0
  readIndex : Nat := 0
  /-- Issued jobs have their own serials, distinct from pending timers and call attempts. -/
  jobSerials : Std.HashSet Nat := ∅
  /-- Occupied return positions in the FIFO of a bounded service. -/
  replyPositions : Std.HashSet Nat := ∅
  nextTicket : Nat := 0
  pending : Std.HashSet Nat := ∅
  timers : TimerBook := {}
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

/-- Maximum commands an actor may submit in one event handler by default. -/
def defaultCommandLimit : Nat := 256

structure World {R : Type} [BEq R] [Hashable R] {p : Protocol R} (prog : Program p) where
  scope : Nat := 0
  forest : Supervision.Forest R := {}
  actorMonitors : List (ActorMonitor p) := []
  directory : Directory R := {}
  cells : Std.DHashMap R (Cell prog) := ∅
  ready : Std.Queue (Address R) := ∅
  capacity : Nat := 64
  timerLimit : Nat := 64
  inFlight : List (Envelope p) := []
  transitLimit : Option Nat := none
  onRefused : Option ((r : R) → List (p.Job r) → p.Event r) := none
  workLimit : Option Nat := none
  work : WorkAdmission R workLimit := {}
  commandLimit : Nat := defaultCommandLimit

namespace World
variable {p : Protocol R} {prog : Program p}

/-- Count tracked slots, including work owned by retired actors. Unlimited services track none. -/
def outstanding (w : World prog) : Nat := w.work.held.size

/-- True when this job's reservation still occupies a service slot. -/
def holdsWork (w : World prog) (key : WorkKey R) : Prop := key ∈ w.work.held

def lookup (w : World prog) (r : R) : Option (Pid r) :=
  (w.directory.entries[r]?).map (fun n => ⟨n, w.scope⟩)

private def spawnFresh (w : World prog) (r : R) (supervised : Bool) : World prog :=
  let cell : Cell prog r := { state := (prog r).init, reachable := .initial, supervised,
                               timers := { limit := w.timerLimit } }
  { w with directory := w.directory.bind r, cells := w.cells.insert r cell }

def spawn (w : World prog) (r : R) (supervised := false) : World prog × Option (Pid r) :=
  if (w.lookup r).isSome || (w.forest.member? r).isSome then (w, none)
  else (spawnFresh w r supervised, some ⟨w.directory.next, w.scope⟩)

/-- Install a static forest atomically. Replacing a forest requires all its members to be down. -/
def startForest (w : World prog) (specs : List (ChildSpec R)) : World prog × Bool := Id.run do
  let some forest := Supervision.validate specs | return (w, false)
  if w.forest.members.any (fun m => (w.lookup m.role).isSome) ||
      forest.members.any (fun m => (w.lookup m.role).isSome) then return (w, false)
  return (forest.members.foldl (fun v m => spawnFresh v m.role false) { w with forest }, true)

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

/-- Append a scheduler-generated event after all earlier mailbox admissions. -/
def enqueueSystem (w : World prog) {r : R} (pid : Pid r) (e : p.Event r) : World prog :=
  match w.inspect pid with
  | none => w
  | some c => enqueue w pid c e

omit [LawfulHashable R] in
@[simp] theorem workLimit_enqueueSystem (w : World prog) (pid : Pid r) (e : p.Event r) :
    (w.enqueueSystem pid e).workLimit = w.workLimit := by unfold enqueueSystem; split <;> rfl

omit [LawfulHashable R] in
@[simp] theorem holdsWork_enqueueSystem (w : World prog) (pid : Pid r) (e : p.Event r) (key : WorkKey R) :
    (w.enqueueSystem pid e).holdsWork key = w.holdsWork key := by unfold enqueueSystem; split <;> rfl

omit [LawfulHashable R] in
@[simp] theorem outstanding_enqueueSystem (w : World prog) (pid : Pid r) (e : p.Event r) :
    (w.enqueueSystem pid e).outstanding = w.outstanding := by unfold enqueueSystem; split <;> rfl

omit [LawfulHashable R] in
@[simp] theorem lookup_enqueueSystem (w : World prog) (pid : Pid r) (e : p.Event r) (role : R) :
    (w.enqueueSystem pid e).lookup role = w.lookup role := by unfold enqueueSystem; split <;> rfl

omit [LawfulHashable R] in
@[simp] theorem directory_enqueueSystem (w : World prog) (pid : Pid r) (e : p.Event r) :
    (w.enqueueSystem pid e).directory = w.directory := by unfold enqueueSystem; split <;> rfl

omit [LawfulHashable R] in
@[simp] theorem scope_enqueueSystem (w : World prog) (pid : Pid r) (e : p.Event r) :
    (w.enqueueSystem pid e).scope = w.scope := by unfold enqueueSystem; split <;> rfl

def send (w : World prog) {r : R} (pid : Pid r) (e : p.Event r) : World prog × Delivery :=
  match w.inspect pid with
  | none => (w, .stale)
  | some c => if c.size < w.capacity then (enqueue w pid c e, .admitted) else (w, .full)

/-- Full keeps the ticket retryable. A second successful delivery is impossible for this ticket. -/
def complete (w : World prog) {r : R} (t : Ticket r) (e : p.Event r) : World prog × Delivery :=
  match w.inspect t.owner with
  | none => (w, .stale)
  | some c =>
    if !c.pending.contains t.serial || (w.workLimit.isSome && c.jobSerials.contains t.serial) then (w, .spent)
    else if c.size < w.capacity then
      let updated := { c with
        pending := c.pending.erase t.serial
        timers := c.timers.erase t.serial
        jobSerials := c.jobSerials.erase t.serial }
      (enqueue w t.owner updated e, .admitted)
    else (w, .full)

omit [LawfulHashable R] in
theorem complete_work (w : World prog) (t : Ticket r) (e : p.Event r) :
    (w.complete t e).1.workLimit = w.workLimit ∧ (w.complete t e).1.outstanding = w.outstanding := by
  unfold complete
  split <;> first | exact ⟨rfl, rfl⟩ | split <;> first | exact ⟨rfl, rfl⟩ | split <;> exact ⟨rfl, rfl⟩

def timerActive (w : World prog) {r : R} (t : Ticket r) : Bool :=
  (w.inspect t.owner).any (fun c => c.timers.contains t.serial)

/-- Cancel by exact reference. A delayed cancellation cannot revoke a newer attempt with the same key. -/
def cancelTimer (w : World prog) {r : R} (ticket : Ticket r) : World prog × TimerCancel :=
  match w.inspect ticket.owner with
  | none => (w, .stale)
  | some c =>
    if c.timers.contains ticket.serial then
      (put w { c with timers := c.timers.erase ticket.serial,
                      pending := c.pending.erase ticket.serial }, .cancelled)
    else (w, .absent)

omit [LawfulHashable R] in
/-- Cancellation wins over both a reply and a timer firing at the same still-live caller. -/
theorem cancelTimer_blocks_delivery {w next : World prog} (t : Ticket r)
    (cancelled : w.cancelTimer t = (next, .cancelled)) (payload : p.Event r) :
    next.complete t payload = (next, .spent) := by
  cases hi : w.inspect t.owner with
  | none => simp [cancelTimer, hi] at cancelled
  | some c =>
    by_cases active : c.timers.contains t.serial
    · simp [cancelTimer, hi, active] at cancelled
      subst next
      by_cases live : w.lookup r = some t.owner
      · unfold lookup at live
        simp [complete, inspect, put, lookup, live]
      · simp [inspect, live] at hi
    · simp [cancelTimer, hi, active] at cancelled

omit [LawfulHashable R] in
theorem cancelTimer_workLimit (w : World prog) (t : Ticket r) :
    (w.cancelTimer t).1.workLimit = w.workLimit := by
  unfold cancelTimer
  split <;> first | rfl | split <;> rfl

omit [LawfulHashable R] in
theorem cancelTimer_holds (w : World prog) (t : Ticket r) (key : WorkKey R) :
    (w.cancelTimer t).1.holdsWork key = w.holdsWork key := by
  unfold cancelTimer
  split <;> first | rfl | split <;> rfl

/-- Only the managed worker returns its reservation. Retirement alone cannot stop external IO. -/
def finishJob (w : World prog) {r : R} (t : Ticket r) (e : p.Event r) : World prog × Delivery :=
  let settled := { w with work := w.work.release t.workKey }
  match w.inspect t.owner with
  | none => (settled, .stale)
  | some c =>
    if !c.pending.contains t.serial || !c.jobSerials.contains t.serial then
      (settled, .spent)
    else
      let positions := if w.workLimit.isSome then c.replyPositions.insert (c.readIndex + c.size)
        else c.replyPositions
      let updated := { c with pending := c.pending.erase t.serial, jobSerials := c.jobSerials.erase t.serial,
                              replyPositions := positions }
      (enqueue settled t.owner updated e, .admitted)

omit [LawfulHashable R] in
/-- Moving a bounded job's reservation into the FIFO preserves its actor's return-space bound. -/
theorem finishJob_return_bound (w : World prog) (t : Ticket r) (e : p.Event r) (c : Cell prog r)
    (registered : w.lookup r = some t.owner) (live : w.inspect t.owner = some c)
    (pending : c.pending.contains t.serial) (reserved : t.serial ∈ c.jobSerials)
    (bounded : w.workLimit = some n) (fits : c.jobSerials.size + c.replyPositions.size ≤ n) :
    ∃ next, (w.finishJob t e).1.inspect t.owner = some next ∧
      next.jobSerials.size + next.replyPositions.size ≤ n := by
  have contains : c.jobSerials.contains t.serial := reserved
  unfold finishJob
  simp only [live, pending, contains, Bool.not_true, Bool.or_self, Bool.false_eq_true, ite_false]
  have stillRegistered : ({w with work := w.work.release t.workKey} : World prog).lookup r = some t.owner :=
    registered
  rw [inspect_enqueue _ _ stillRegistered]
  refine ⟨_, rfl, ?_⟩
  simp [bounded, Std.HashSet.size_erase, reserved]
  have inserted := Std.HashSet.size_insert_le (m := c.replyPositions) (k := c.readIndex + c.size)
  have nonempty : c.jobSerials.size ≠ 0 := by
    intro zero
    have empty : c.jobSerials.isEmpty := by simp [Std.HashSet.isEmpty_eq_size_eq_zero, zero]
    exact Std.HashSet.not_mem_of_isEmpty empty reserved
  omega

/-- A native worker can discard a retired job without constructing an event. Presenting
the ticket of a live incarnation cannot return its slot through this transition. -/
def abandonJob (w : World prog) {r : R} (t : Ticket r) : World prog × Bool :=
  if w.lookup r = some t.owner then (w, false)
  else ({ w with work := w.work.release t.workKey }, true)

def monitor (w : World prog) {r : R} (pid : Pid r) (watcher : Nat) : World prog × Bool :=
  match w.inspect pid with
  | none => (w, false)
  | some c => (put w { c with watchers := c.watchers.insert watcher }, true)

/-- Actor monitor registration and retirement are serialized with ordinary actor turns. -/
def watchActor (w : World prog) (m : ActorMonitor p) : World prog × Output p :=
  let live := (w.inspect m.target.pid).isSome
  let out := Output.monitored m.watcher m.target m.key live
  if (w.inspect m.watcher.pid).isNone then (w, out)
  else if !live then
    (w.enqueueSystem m.watcher.pid (m.onDown ⟨m.target.pid, .unavailable⟩), out)
  else if w.actorMonitors.any (fun old =>
      old.watcher.same m.watcher && old.target.same m.target && old.key == m.key) then (w, out)
  else ({ w with actorMonitors := m :: w.actorMonitors }, out)

omit [LawfulHashable R] in
/-- An active subscription retains its original callback across duplicate registrations. -/
theorem watchActor_duplicate (w : World prog) (m : ActorMonitor p)
    (liveWatcher : (w.inspect m.watcher.pid).isNone = false)
    (liveTarget : (w.inspect m.target.pid).isSome = true)
    (registered : w.actorMonitors.any (fun old =>
      old.watcher.same m.watcher && old.target.same m.target && old.key == m.key) = true) :
    (w.watchActor m).1 = w := by simp [watchActor, liveWatcher, liveTarget, registered]

omit [LawfulHashable R] in
/-- An already retired target produces one unavailable event in the registered watcher's FIFO. -/
theorem watchActor_unavailable (w : World prog) (m : ActorMonitor p)
    (liveWatcher : (w.inspect m.watcher.pid).isNone = false)
    (gone : w.inspect m.target.pid = none) :
    (w.watchActor m).1 = w.enqueueSystem m.watcher.pid (m.onDown ⟨m.target.pid, .unavailable⟩) := by
  simp [watchActor, liveWatcher, gone]

private def notify (w : World prog) (reason : ExitReason) (m : ActorMonitor p) : World prog :=
  w.enqueueSystem m.watcher.pid (m.onDown ⟨m.target.pid, reason⟩)

private def retireOne (w : World prog) {r : R} (pid : Pid r) (reason : ExitReason) :
    World prog × List (Output p) :=
  if w.lookup r ≠ some pid then (w, []) else
    let watchers := ((w.cells.get? r).map (·.watchers)).getD []
    let addr := Address.mk r pid
    let matchesTarget := fun (m : ActorMonitor p) => m.target.same addr
    let remaining := w.actorMonitors.filter fun m => !matchesTarget m && !m.watcher.same addr
    let base := { w with directory := w.directory.retire r, cells := w.cells.erase r,
                         actorMonitors := remaining }
    let listeners := w.actorMonitors.filter matchesTarget
    let next := listeners.reverse.foldl (fun v m => notify v reason m) base
    (next, .retired addr :: (watchers.map fun watcher => .down ⟨addr, watcher⟩))

private def retireStep (failed : R) (cause sibling : ExitReason)
    (acc : World prog × List (Output p)) (role : R) : World prog × List (Output p) :=
  match acc.1.lookup role with
  | none => acc
  | some pid =>
    let (next, notices) := retireOne acc.1 pid (if role == failed then cause else sibling)
    (next, notices.reverseAux acc.2)

/-- Reverse declaration order for shutdown. Every old PID is retired before any replacement starts. -/
private def retireRoles (w : World prog) (roles : List R) (failed : R) (cause sibling : ExitReason) :
    World prog × List (Output p) :=
  let acc := roles.reverse.foldl (retireStep failed cause sibling) (w, [])
  (acc.1, acc.2.reverse)

def stop (w : World prog) {r : R} (pid : Pid r) : World prog × List (Output p) :=
  if (w.inspect pid).isSome && (w.forest.member? r).isSome then
    retireRoles w (w.forest.subtree r) r .stopped .shutdown
  else retireOne w pid .stopped

/-- Supervised crash using a monotonic millisecond timestamp supplied by the driver. -/
def crashAt (w : World prog) {r : R} (pid : Pid r) (atMs : Nat) :
    World prog × List (Output p) := Id.run do
  let some cell := w.inspect pid | return (w, [])
  if cell.supervised then
    let (next, notices) := retireOne w pid .crashed
    return (spawnFresh next r true, notices)
  let some member := w.forest.member? r | return retireOne w pid .crashed
  let (forest, decision) := w.forest.recover atMs member
  let (next, notices) := retireRoles { w with forest } decision.roles r .crashed
    (if decision.restart then .shutdown else .intensity)
  return (if decision.restart then decision.roles.foldl (fun v role => spawnFresh v role false) next
          else next, notices)

/-- Pure callers can keep the current supervision clock. Native callers record crashAt. -/
def crash (w : World prog) {r : R} (pid : Pid r) : World prog × List (Output p) :=
  w.crashAt pid w.forest.clock

/-- A checked receipt uses ordinary sender mailbox admission. Its disposition remains observable. -/
private def report (w : World prog) (env : Envelope p) (result : Delivery) :
    World prog × Output p :=
  match env.receipt with
  | none => (w, .sent env.destination result)
  | some f =>
    let (next, d) := w.send env.source.pid (f result)
    (next, .checked env.source env.destination result d)

/-- Direct admission is the reference semantics for one actor-to-actor envelope. -/
def admitEnvelope (w : World prog) (env : Envelope p) : World prog × Delivery × Output p :=
  let (w', result) := match env.ticket with
    | none => w.send env.destination.pid env.event
    | some serial => w.complete ⟨env.destination.pid, serial⟩ env.event
  let (next, out) := report w' env result
  (next, result, out)

/-- Emit without addressing the receiver's current mailbox. A saturated transport immediately
reports full and, for checked sends, offers the sender the corresponding typed event. -/
def emitEnvelope (w : World prog) (env : Envelope p) : World prog × Option (Output p) :=
  if w.transitLimit.any (fun n => n ≤ w.inFlight.length) then
    let (next, out) := report w env .full
    (next, some out)
  else ({ w with inFlight := w.inFlight ++ [env] }, none)

/-- A route selects its oldest envelope. Unrelated routes can pass it. -/
def deliver (w : World prog) (source destination : Address R) :
    World prog × Option Delivery × List (Output p) :=
  match w.inFlight.find? (Envelope.onRoute source destination) with
  | none => (w, none, [])
  | some env =>
    let base := { w with inFlight := w.inFlight.eraseP (Envelope.onRoute source destination) }
    let (next, result, out) := base.admitEnvelope env
    (next, some result, [out])

/-- Map a sequence of updates through a projection that each update preserves. -/
private theorem foldl_project (f : α → β → α) (project : α → γ)
    (each : ∀ a b, project (f a b) = project a) (xs : List β) (a : α) :
    project (xs.foldl f a) = project a := by
  induction xs generalizing a with
  | nil => rfl
  | cons x xs ih => exact (ih (f a x)).trans (each a x)

private def ledger (w : World prog) := (w.workLimit, w.work.held)
private def stamp (w : World prog) := (w.scope, w.directory.next)

omit [LawfulHashable R] in
private theorem notify_ledger (w : World prog) (e : ExitReason) (m : ActorMonitor p) :
    ledger (notify w e m) = ledger w := by
  unfold notify enqueueSystem
  split <;> rfl

omit [LawfulHashable R] in
private theorem notify_stamp (w : World prog) (e : ExitReason) (m : ActorMonitor p) :
    stamp (notify w e m) = stamp w := by
  unfold notify enqueueSystem
  split <;> rfl

private theorem retireOne_ledger (w : World prog) (pid : Pid r) (e : ExitReason) :
    ledger (retireOne w pid e).1 = ledger w := by
  unfold retireOne
  split
  · rfl
  · apply foldl_project _ ledger (fun v => notify_ledger v e)

omit [LawfulHashable R] in
private theorem notify_subscriptions (w : World prog) (e : ExitReason) (m : ActorMonitor p) :
    (notify w e m).actorMonitors = w.actorMonitors := by
  unfold notify enqueueSystem
  split <;> rfl

/-- Stopping a live standalone actor removes every subscription involving its incarnation. -/
theorem stop_clears_monitors (w : World prog) (pid : Pid r) {c : Cell prog r}
    (live : w.inspect pid = some c) (standalone : w.forest.member? r = none)
    (m : ActorMonitor p) (remaining : m ∈ (w.stop pid).1.actorMonitors) :
    m.target.same ⟨r, pid⟩ = false ∧ m.watcher.same ⟨r, pid⟩ = false := by
  have notices (ms : List (ActorMonitor p)) (v : World prog) :
      (ms.foldl (fun a n => notify a .stopped n) v).actorMonitors = v.actorMonitors :=
    foldl_project (fun a n => notify a .stopped n) World.actorMonitors
      (fun a n => notify_subscriptions a .stopped n) ms v
  have registered : w.lookup r = some pid := by
    unfold inspect at live
    split at live <;> simp_all
  have endpoint : w.stop pid = retireOne w pid .stopped := by simp [stop, standalone]
  rw [endpoint] at remaining
  simp only [retireOne, registered, ne_self_iff_false, ↓reduceIte, notices] at remaining
  simpa using (List.mem_filter.mp remaining).2

private theorem retireOne_stamp (w : World prog) (pid : Pid r) (e : ExitReason) :
    stamp (retireOne w pid e).1 = stamp w := by
  unfold retireOne
  split
  · rfl
  · apply foldl_project _ stamp (fun v => notify_stamp v e)

private theorem retireRoles_ledger (w : World prog) (roles : List R) (r : R) (a b : ExitReason) :
    ledger (retireRoles w roles r a b).1 = ledger w := by
  unfold retireRoles retireStep
  apply foldl_project _ (fun acc : World prog × List (Output p) => ledger acc.1)
  intro acc role
  dsimp
  split
  · rfl
  · exact retireOne_ledger _ _ _

private theorem spawnRoles_ledger (w : World prog) (roles : List R) :
    ledger (roles.foldl (fun v role => spawnFresh v role false) w) = ledger w :=
  foldl_project (fun v r => spawnFresh v r false) ledger (fun _ _ => rfl) roles w

private theorem startForest_ledger (w : World prog) (specs : List (ChildSpec R)) :
    ledger (w.startForest specs).1 = ledger w := by
  unfold startForest
  dsimp only [Id.run, Bind.bind, Pure.pure, Id.instMonad]
  split <;> try rfl
  split <;> try rfl
  apply foldl_project (fun v (m : Supervision.Member R) => spawnFresh v m.role false) ledger
  intros; rfl

private theorem stop_ledger (w : World prog) (pid : Pid r) :
    ledger (w.stop pid).1 = ledger w := by
  unfold stop
  split
  · exact retireRoles_ledger ..
  · exact retireOne_ledger ..

private theorem crashAt_ledger (w : World prog) (pid : Pid r) (now : Nat) :
    ledger (w.crashAt pid now).1 = ledger w := by
  unfold crashAt
  dsimp only [Id.run, Bind.bind, Pure.pure, Id.instMonad]
  repeat' first | rfl | apply retireOne_ledger | split
  all_goals first
    | exact (spawnRoles_ledger _ _).trans (retireRoles_ledger _ _ _ _ _)
    | apply retireRoles_ledger

theorem startForest_work (w : World prog) (specs : List (ChildSpec R)) :
    (w.startForest specs).1.workLimit = w.workLimit ∧
    (w.startForest specs).1.work.held = w.work.held := Prod.mk.inj (startForest_ledger w specs)

theorem stop_work (w : World prog) (pid : Pid r) :
    (w.stop pid).1.workLimit = w.workLimit ∧ (w.stop pid).1.work.held = w.work.held :=
  Prod.mk.inj (stop_ledger w pid)

theorem crashAt_work (w : World prog) (pid : Pid r) (now : Nat) :
    (w.crashAt pid now).1.workLimit = w.workLimit ∧
    (w.crashAt pid now).1.work.held = w.work.held := Prod.mk.inj (crashAt_ledger w pid now)

theorem crashAt_rebinds_one (w : World prog) (pid : Pid r) (now : Nat) {c : Cell prog r}
    (live : w.inspect pid = some c) (supervised : c.supervised = true) :
    (w.crashAt pid now).1.lookup r = some ⟨w.directory.next, w.scope⟩ := by
  have eq := Prod.mk.inj (retireOne_stamp w pid .crashed)
  simp [crashAt, live, supervised, spawnFresh, lookup, Directory.bind, eq.1, eq.2]

private abbrev jobLedger (w : World prog) := (w.workLimit, w.work.held)

omit [LawfulHashable R] in
private theorem ledger_send (w : World prog) (pid : Pid r) (e : p.Event r) :
    (w.send pid e).1.jobLedger = w.jobLedger := by
  unfold send; split <;> first | rfl | split <;> rfl

omit [LawfulHashable R] in
private theorem ledger_complete (w : World prog) (t : Ticket r) (e : p.Event r) :
    (w.complete t e).1.jobLedger = w.jobLedger := by
  unfold complete; repeat' first | rfl | split

omit [LawfulHashable R] in
private theorem ledger_report (w : World prog) (env : Envelope p) (d : Delivery) :
    (report w env d).1.jobLedger = w.jobLedger ∧ (report w env d).2.isJob = false := by
  cases h : env.receipt <;> simp [report, h, ledger_send, Output.isJob]

omit [LawfulHashable R] in
private theorem ledger_admit (w : World prog) (env : Envelope p) :
    (w.admitEnvelope env).1.jobLedger = w.jobLedger ∧ (w.admitEnvelope env).2.2.isJob = false := by
  cases h : env.ticket <;>
    simp only [admitEnvelope, h, (ledger_report ..).1, (ledger_report ..).2,
      ledger_send, ledger_complete, and_self]

omit [LawfulHashable R] in
private theorem ledger_emit (w : World prog) (env : Envelope p) :
    (w.emitEnvelope env).1.jobLedger = w.jobLedger := by
  unfold emitEnvelope; split
  · exact (ledger_report ..).1
  · rfl

omit [LawfulHashable R] in
theorem work_deliver (w : World prog) (a b : Address R) :
    (w.deliver a b).1.workLimit = w.workLimit ∧ (w.deliver a b).1.work.held = w.work.held := by
  unfold deliver
  split
  · exact ⟨rfl, rfl⟩
  · exact Prod.mk.inj (ledger_admit ..).1

omit [LawfulHashable R] in
/-- A delivery selects the first matching envelope. Earlier envelopes on other routes retain
their order, and all subsequent envelopes stay in transit while this one is admitted. -/
theorem deliver_fifo (w : World prog) (env : Envelope p) (pre post : List (Envelope p))
    (queue : w.inFlight = pre ++ env :: post)
    (other : ∀ e ∈ pre, e.onRoute env.source env.destination = false) :
    w.deliver env.source env.destination =
      let (next, d, out) := ({w with inFlight := pre ++ post} : World prog).admitEnvelope env
      (next, some d, [out]) := by
  have head : env.onRoute env.source env.destination = true := by simp [Envelope.onRoute, Address.same]
  let route : Envelope p → Bool := Envelope.onRoute env.source env.destination
  have select (xs : List (Envelope p)) (h : ∀ e ∈ xs, route e = false) :
      (xs ++ env :: post).find? route = some env ∧
      (xs ++ env :: post).eraseP route = xs ++ post := by
    induction xs with
    | nil => simp [route, head]
    | cons x xs ih =>
      have hx := h x (by simp)
      have tail := ih (fun e he => h e (by simp [he]))
      simp [hx, tail]
  have selected := select pre other
  unfold deliver
  rw [queue, selected.1, selected.2]

omit [LawfulHashable R] in
/-- With an empty transport and room, emission followed by immediate delivery refines direct
admission. Equality includes the committed world, destination outcome and checked receipt. -/
theorem eager_refines (w : World prog) (env : Envelope p) (empty : w.inFlight = [])
    (room : w.transitLimit.any (fun n => n ≤ w.inFlight.length) = false) :
    let offered := w.emitEnvelope env
    offered.2 = none ∧ offered.1.deliver env.source env.destination =
      let (next, d, out) := w.admitEnvelope env
      (next, some d, [out]) := by
  dsimp only
  unfold emitEnvelope
  rw [room]
  simp only [Bool.false_eq_true, ite_false, empty, List.nil_append]
  refine ⟨trivial, ?_⟩
  rw [deliver_fifo _ env [] [] rfl (by simp)]
  cases w
  simp_all

/-- Installing a transport queue does not affect admission to either mailbox. -/
private abbrev withTransit (w : World prog) (q : List (Envelope p)) : World prog :=
  { w with inFlight := q }

omit [LawfulHashable R] in
private theorem send_transit (w : World prog) (q : List (Envelope p)) (pid : Pid r) (e : p.Event r) :
    (w.withTransit q).send pid e = ((w.send pid e).1.withTransit q, (w.send pid e).2) ∧
      (w.send pid e).1.inFlight = w.inFlight := by
  have h : (w.withTransit q).inspect pid = w.inspect pid := rfl
  unfold send
  rw [h]
  repeat' first | exact ⟨rfl, rfl⟩ | split

omit [LawfulHashable R] in
private theorem complete_transit (w : World prog) (q : List (Envelope p)) (t : Ticket r) (e : p.Event r) :
    (w.withTransit q).complete t e = ((w.complete t e).1.withTransit q, (w.complete t e).2) ∧
      (w.complete t e).1.inFlight = w.inFlight := by
  have h : (w.withTransit q).inspect t.owner = w.inspect t.owner := rfl
  unfold complete
  rw [h]
  repeat' first | exact ⟨rfl, rfl⟩ | split

omit [LawfulHashable R] in
private theorem report_transit (w : World prog) (q : List (Envelope p)) (e : Envelope p) (d : Delivery) :
    report (w.withTransit q) e d = ((report w e d).1.withTransit q, (report w e d).2) ∧
      (report w e d).1.inFlight = w.inFlight := by
  cases h : e.receipt with
  | none => simp [report, h]
  | some f =>
    have eq := send_transit w q e.source.pid (f d)
    simp only [report, h, eq.1, eq.2, and_self]

omit [LawfulHashable R] in
private theorem admit_transit (w : World prog) (q : List (Envelope p)) (e : Envelope p) :
    (w.withTransit q).admitEnvelope e = ((w.admitEnvelope e).1.withTransit q, (w.admitEnvelope e).2) ∧
      (w.admitEnvelope e).1.inFlight = w.inFlight := by
  cases h : e.ticket with
  | none =>
    have sent := send_transit w q e.destination.pid e.event
    let arrival := w.send e.destination.pid e.event
    have feedback := report_transit arrival.1 q e arrival.2
    dsimp only [arrival] at feedback
    simp only [admitEnvelope, h, sent.1, feedback.1, feedback.2, sent.2, and_self]
  | some serial =>
    let t : Ticket e.destination.role := ⟨e.destination.pid, serial⟩
    have sent := complete_transit w q t e.event
    let arrival := w.complete t e.event
    have feedback := report_transit arrival.1 q e arrival.2
    dsimp only [arrival, t] at feedback
    dsimp only [t] at sent
    simp only [admitEnvelope, h, sent.1, feedback.1, feedback.2, sent.2, and_self]

omit [LawfulHashable R] in
/-- An offered envelope never takes a bounded queue above its configured capacity. -/
theorem emitEnvelope_bound (w : World prog) (e : Envelope p) (limit : Nat)
    (configured : w.transitLimit = some limit) (bounded : w.inFlight.length ≤ limit) :
    (w.emitEnvelope e).1.inFlight.length ≤ limit := by
  unfold emitEnvelope
  split
  · change (report w e .full).1.inFlight.length ≤ limit
    rw [(report_transit w [] e .full).2]
    exact bounded
  · rename_i h
    simp [configured] at h
    simp only [List.length_append, List.length_cons, List.length_nil]
    omega

omit [LawfulHashable R] in
/-- Eagerly draining an emitted batch is equivalent to admitting the whole batch directly
in list order. The complete final world and ordered outputs agree, including all receipts. -/
theorem eager_batch_refines (w : World prog) (batch : List (Envelope p)) (out : List (Output p))
    (empty : w.inFlight = []) :
    batch.foldl (fun (acc : World prog × List (Output p)) e =>
      let (next, _, observations) := acc.1.deliver e.source e.destination
      (next, acc.2 ++ observations)) ({ w with inFlight := batch }, out) =
    batch.foldl (fun (acc : World prog × List (Output p)) e =>
      let (next, _, observation) := acc.1.admitEnvelope e
      (next, acc.2 ++ [observation])) (w, out) := by
  induction batch generalizing w out with
  | nil =>
    simp only [List.foldl_nil]
    rw [← empty]
  | cons e rest ih =>
    simp only [List.foldl_cons]
    rw [deliver_fifo (w.withTransit (e :: rest)) e [] rest rfl (by simp)]
    have take := (admit_transit w rest e).1
    unfold withTransit at take
    simp only [List.nil_append, take]
    apply ih
    exact (admit_transit w [] e).2.trans empty

private theorem retireOne_lookup_other (w : World prog) (pid : Pid r) (e : ExitReason)
    (other : R) (different : r ≠ other) :
    (retireOne w pid e).1.lookup other = w.lookup other := by
  have notices (ms : List (ActorMonitor p)) (v : World prog) :
      (ms.foldl (fun a m => notify a e m) v).lookup other = v.lookup other :=
    foldl_project (fun a m => notify a e m) (fun a => a.lookup other)
      (fun _ _ => lookup_enqueueSystem ..) ms v
  unfold retireOne
  split <;> try rfl
  dsimp only
  rw [notices]
  simp [lookup, Directory.retire, Std.HashMap.getElem?_erase, different]

private theorem retireOne_lookup_self (w : World prog) (pid : Pid r) (e : ExitReason)
    (bound : w.lookup r = some pid) : (retireOne w pid e).1.lookup r = none := by
  have notices (ms : List (ActorMonitor p)) (v : World prog) :
      (ms.foldl (fun a m => notify a e m) v).lookup r = v.lookup r :=
    foldl_project (fun a m => notify a e m) (fun a => a.lookup r)
      (fun _ _ => lookup_enqueueSystem ..) ms v
  simp only [retireOne, bound, ne_self_iff_false, ↓reduceIte, notices]
  simp [lookup, Directory.retire]

/-- An update to the selected name establishes a property; later updates preserve it. -/
private theorem foldl_establishes {α β : Type} (step : α → β → α) (name : β)
    (invariant property : α → Prop)
    (preserve : ∀ a b, invariant a → invariant (step a b))
    (hit : ∀ a, invariant a → property (step a name))
    (keep : ∀ a b, invariant a → property a → property (step a b))
    (xs : List β) (a : α) (valid : invariant a) (seen : name ∈ xs ∨ property a) :
    property (xs.foldl step a) := by
  induction xs generalizing a with
  | nil => simpa using seen
  | cons b xs ih =>
    apply ih _ (preserve _ _ valid)
    rcases seen with found | earlier
    · rcases List.mem_cons.mp found with eq | later
      · subst b; exact Or.inr (hit _ valid)
      · exact Or.inl later
    · exact Or.inr (keep _ _ valid earlier)

private theorem retireRoles_stamp (w : World prog) (roles : List R) (r : R) (a b : ExitReason) :
    stamp (retireRoles w roles r a b).1 = stamp w := by
  unfold retireRoles retireStep
  apply foldl_project _ (fun acc : World prog × List (Output p) => stamp acc.1)
  intro acc role
  dsimp
  split
  · rfl
  · exact retireOne_stamp _ _ _

private theorem spawnRoles_fresh (w : World prog) (roles : List R) (role : R) (floor : Nat)
    (valid : floor ≤ w.directory.next) (inside : role ∈ roles) :
    ∃ pid : Pid role, (roles.foldl (fun v r => spawnFresh v r false) w).lookup role = some pid ∧
      floor ≤ pid.generation := by
  let recent := fun (v : World prog) =>
    ∃ pid : Pid role, v.lookup role = some pid ∧ floor ≤ pid.generation
  have hit (v : World prog) (bound : floor ≤ v.directory.next) :
      recent (spawnFresh v role false) := by
    refine ⟨⟨v.directory.next, v.scope⟩, ?_, bound⟩
    simp [spawnFresh, lookup, Directory.bind]
  apply foldl_establishes (fun v r => spawnFresh v r false) role (fun v => floor ≤ v.directory.next)
    recent (fun v _ bound => Nat.le_trans bound (Nat.le_succ _)) hit _ roles w valid (.inl inside)
  intro v r bound old
  by_cases eq : r = role
  · subst r; exact hit v bound
  · obtain ⟨pid, live, age⟩ := old
    refine ⟨pid, ?_, age⟩
    simpa [spawnFresh, lookup, Directory.bind, Std.HashMap.getElem?_insert, eq] using live

private theorem retireRoles_lookup_inside (w : World prog) (roles : List R) (failed role : R)
    (cause sibling : ExitReason) (inside : role ∈ roles) :
    (retireRoles w roles failed cause sibling).1.lookup role = none := by
  let step := @retireStep R _ _ _ _ p prog failed cause sibling
  let gone := fun (x : World prog × List (Output p)) => x.1.lookup role = none
  have hit (acc) : gone (step acc role) := by
    unfold step retireStep gone
    split
    · assumption
    · exact retireOne_lookup_self _ _ _ ‹_›
  apply foldl_establishes step role (fun _ => True) gone (fun _ _ _ => trivial)
    (fun acc _ => hit acc) _ roles.reverse (w, []) trivial (.inl (List.mem_reverse.mpr inside))
  intro acc r _ old
  by_cases eq : r = role
  · subst r; exact hit acc
  · unfold step retireStep gone
    split
    · exact old
    · exact (retireOne_lookup_other _ _ _ _ eq).trans old

/-- Every role named in a managed stop's subtree is unbound after all its notifications. -/
theorem stop_retires_subtree (w : World prog) (pid : Pid r) {c : Cell prog r}
    (live : w.inspect pid = some c) {m : Supervision.Member R}
    (managed : w.forest.member? r = some m) (role : R) (inside : role ∈ w.forest.subtree r) :
    (w.stop pid).1.lookup role = none := by
  simp only [stop, live, managed, Option.isSome_some, Bool.and_self, ↓reduceIte]
  exact retireRoles_lookup_inside _ _ _ _ _ _ inside

/-- When escalation denies a restart, every role selected by that decision is unbound. -/
theorem crashAt_exhausted_retires (w : World prog) (pid : Pid r) (now : Nat) {c : Cell prog r}
    (live : w.inspect pid = some c) (managed : c.supervised = false) {m : Supervision.Member R}
    (membership : w.forest.member? r = some m) (denied : (w.forest.recover now m).2.restart = false)
    (role : R) (inside : role ∈ (w.forest.recover now m).2.roles) :
    (w.crashAt pid now).1.lookup role = none := by
  simp only [crashAt, live, managed, membership, denied, Bool.false_eq_true, ↓reduceIte,
    Id.run, Pure.pure]
  exact retireRoles_lookup_inside _ _ _ _ _ _ inside

/-- Every selected child receives a generation at least as high as the pre-crash allocator. -/
theorem crashAt_restarts_fresh (w : World prog) (pid : Pid r) (now : Nat) {c : Cell prog r}
    (live : w.inspect pid = some c) (managed : c.supervised = false) {m : Supervision.Member R}
    (membership : w.forest.member? r = some m) (admitted : (w.forest.recover now m).2.restart = true)
    (role : R) (inside : role ∈ (w.forest.recover now m).2.roles) :
    ∃ next : Pid role, (w.crashAt pid now).1.lookup role = some next ∧
      w.directory.next ≤ next.generation := by
  simp only [crashAt, live, managed, membership, admitted, Bool.false_eq_true, ↓reduceIte,
    Id.run, Pure.pure]
  apply spawnRoles_fresh _ _ _ _ _ inside
  let recovery := w.forest.recover now m
  let base := { w with forest := recovery.1 }
  exact Nat.le_of_eq (congrArg Prod.snd (retireRoles_stamp base recovery.2.roles r .crashed .shutdown)).symm

private theorem foldl_project_members (f : α → β → α) (project : α → γ) (xs : List β)
    (each : ∀ a b, b ∈ xs → project (f a b) = project a) (a : α) :
    project (xs.foldl f a) = project a := by
  induction xs generalizing a with
  | nil => rfl
  | cons x xs ih =>
    exact (ih (fun u b hb => each u b (List.mem_cons_of_mem _ hb)) (f a x)).trans
      (each _ _ List.mem_cons_self)

private theorem retireRoles_lookup_other (w : World prog) (roles : List R) (r other : R)
    (a b : ExitReason) (outside : other ∉ roles) :
    (retireRoles w roles r a b).1.lookup other = w.lookup other := by
  unfold retireRoles retireStep
  apply foldl_project_members _ (fun acc : World prog × List (Output p) => acc.1.lookup other)
  intro acc role hrole
  dsimp
  split <;> try rfl
  apply retireOne_lookup_other
  intro h
  subst role
  exact outside (List.mem_reverse.mp hrole)

private theorem spawnRoles_lookup_other (w : World prog) (roles : List R) (other : R)
    (outside : other ∉ roles) :
    (roles.foldl (fun v role => spawnFresh v role false) w).lookup other = w.lookup other := by
  apply foldl_project_members (fun v role => spawnFresh v role false) (fun v => v.lookup other)
  intro v role hr
  have different : role ≠ other := fun h => outside (h ▸ hr)
  simp [spawnFresh, lookup, Directory.bind, Std.HashMap.getElem?_insert, different]

/-- A supervised failure can only change bindings in its escalation decision, even when
other roles receive monitor notifications during shutdown. -/
theorem crashAt_lookup_outside {w : World prog} (pid : Pid r) (now : Nat) {c : Cell prog r}
    (live : w.inspect pid = some c) (managed : c.supervised = false)
    {m : Supervision.Member R} (membership : w.forest.member? r = some m) (other : R)
    (outside : other ∉ (w.forest.recover now m).2.roles) :
    (w.crashAt pid now).1.lookup other = w.lookup other := by
  simp only [crashAt, live, managed, membership, Bool.false_eq_true, ↓reduceIte,
    Id.run, Pure.pure]
  split
  · rw [spawnRoles_lookup_other _ _ other outside, retireRoles_lookup_other _ _ _ _ _ _ outside]
    rfl
  · rw [retireRoles_lookup_other _ _ _ _ _ _ outside]
    rfl

theorem crashAt_stale (w : World prog) (pid : Pid r) (now : Nat)
    (stale : w.inspect pid = none) : w.crashAt pid now = (w, []) := by simp [crashAt, stale]

theorem startForest_invalid (w : World prog) (specs : List (ChildSpec R))
    (invalid : Supervision.validate specs = none) : w.startForest specs = (w, false) := by
  simp [startForest, invalid]

private inductive Prepared {R : Type} (p : Protocol R) where
  | deliver {r : R} (dst : Pid r) (event : p.Event r)
  | checked (env : Envelope p)
  | reply {r : R} (ref : CallRef r) (event : p.Event r)
  | publish (out : Output p)
  | monitor (m : ActorMonitor p)

private def issue (c : Cell prog r) : Cell prog r :=
  { c with nextTicket := c.nextTicket + 1, pending := c.pending.insert c.nextTicket }

/-- Reserve the slot and mint a ticket before the interpreter can arm the alarm. -/
def admitTimer (c : Cell prog r) (pid : Pid r) (key : Option Nat) (ms : Nat) (event : p.Event r) :
    Cell prog r × Output p :=
  match c.timers.arm key c.nextTicket with
  | none => (c, .timerFull r pid key)
  | some (timers, old) =>
    let pending := (old.map (fun serial => c.pending.erase serial)).getD c.pending
    ({ c with timers, pending := pending.insert c.nextTicket, nextTicket := c.nextTicket + 1 },
     .timer r ⟨pid, c.nextTicket⟩ ms event)

omit [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R] in
/-- An admitted replacement invalidates the older call attempt even before any clock step. -/
theorem admitTimer_replaces {c : Cell prog r} (pid : Pid r) (key ms old : Nat) (e : p.Event r)
    (prior : c.timers.findKey? key = some old) (fresh : old ≠ c.nextTicket)
    (admitted : (admitTimer c pid (some key) ms e).2 matches .timer ..) :
    (admitTimer c pid (some key) ms e).1.pending.contains old = false := by
  cases h : c.timers.arm (some key) c.nextTicket with
  | none => simp [admitTimer, h] at admitted
  | some pair =>
    obtain ⟨next, displaced⟩ := pair
    have eq := TimerBook.arm_previous h
    simp [prior] at eq
    subst displaced
    simp [admitTimer, h, Std.HashSet.contains_insert, Ne.symm fresh]

private def prepareTimer (c : Cell prog r) (pid : Pid r) (key : Option Nat) (ms : Nat)
    (e : p.Event r) : Cell prog r × Prepared p :=
  let (next, out) := admitTimer c pid key ms e
  (next, .publish out)

/-- The only transition that publishes a worker job. A refusal allocates no actor ticket. -/
def admitJob {limit : Option Nat} (work : WorkAdmission R limit) (c : Cell prog r)
    (pid : Pid r) (job : p.Job r) : WorkAdmission R limit × Cell prog r × Output p :=
  let t : Ticket r := ⟨pid, c.nextTicket⟩
  match work.reserve t.workKey with
  | some next =>
    -- Reserve the return position until dispatch, even if external sends fill the mailbox.
    if limit.any (fun cap => cap ≤ c.jobSerials.size + c.replyPositions.size) then
      (work, c, .jobFull r pid job)
    else
      let cell := issue c
      let cell := { cell with jobSerials := cell.jobSerials.insert t.serial }
      (next, cell, .job r t job)
  | none => (work, c, .jobFull r pid job)

omit [LawfulHashable R] in
/-- A bounded admission reserves the serial and space for its eventual reply. -/
theorem admitJob_return_reserved {n : Nat} (work : WorkAdmission R (some n)) (c : Cell prog r)
    (pid : Pid r) (job : p.Job r) (accepted : (admitJob work c pid job).2.2 matches .job ..) :
    let cell := (admitJob work c pid job).2.1
    cell.pending.contains c.nextTicket ∧ cell.jobSerials.contains c.nextTicket ∧
      cell.jobSerials.size + cell.replyPositions.size ≤ n := by
  cases h : work.reserve (Ticket.workKey (⟨pid, c.nextTicket⟩ : Ticket r)) with
  | none => simp [admitJob, h] at accepted
  | some next =>
    by_cases full : n ≤ c.jobSerials.size + c.replyPositions.size
    · simp [admitJob, h, full] at accepted
    · simp [admitJob, h, full, issue]
      have added := Std.HashSet.size_insert_le (m := c.jobSerials) (k := c.nextTicket)
      omega

private def prepare {limit : Option Nat} (work : WorkAdmission R limit) (c : Cell prog r)
    (pid : Pid r) (cmd : Command p r) : WorkAdmission R limit × Cell prog r × Prepared p :=
  match cmd with
  | .monitor target key onDown => (work, c, .monitor ⟨⟨r, pid⟩, ⟨_, target⟩, key, onDown⟩)
  | .tell dst e => (work, c, .deliver dst e)
  | .tellChecked dst e cb => (work, c, .checked ⟨⟨_, pid⟩, ⟨_, dst⟩, e, some cb, none⟩)
  | .ask dst build => (work, c, .deliver dst (build pid))
  | .request job =>
    let (next, cell, out) := admitJob work c pid job
    (next, cell, .publish out)
  | .after ms e => (work, prepareTimer c pid none ms e)
  | .afterKey key ms e | .call key _ _ ms e => (work, prepareTimer c pid (some key) ms e)
  | .cancelTimer key =>
    match c.timers.findKey? key with
    | none => (work, c, .publish (.timerCancelled r pid key .absent))
    | some serial =>
      let next := { c with timers := c.timers.erase serial, pending := c.pending.erase serial }
      (work, next, .publish (.timerCancelled r pid key .cancelled))
  | .reply ref e => (work, c, .reply ref e)

private def submit (w : World prog) (cmd : Prepared p) : World prog × Output p :=
  match cmd with
  | .reply ref e =>
    let (next, d) := w.complete ref.ticket e
    (next, .sent ⟨_, ref.ticket.owner⟩ d)
  | .monitor m => w.watchActor m
  | .publish out => (w, out)
  | .checked env => let (next, _, out) := w.admitEnvelope env; (next, out)
  | .deliver dst e => let (next, d) := w.send dst e; (next, .sent ⟨_, dst⟩ d)

/-- The request is emitted only if its deadline reserved a slot. The ordinary delivery
path carries the typed reference over the same scheduler boundary as a tell. -/
private def prependAction (cmd : Command p r) (pid : Pid r) (serial : Nat) (action : Prepared p)
    (rev : List (Prepared p)) : List (Prepared p) :=
  match cmd, action with
  | .call _ dst build .., .publish (.timer ..) =>
    .deliver dst (build ⟨⟨pid, serial⟩⟩) :: action :: rev
  | _, _ => action :: rev

private def prepareAll {limit : Option Nat} (pid : Pid r) (work : WorkAdmission R limit)
    (cell : Cell prog r) (rev : List (Prepared p)) :
    List (Command p r) → WorkAdmission R limit × Cell prog r × List (Prepared p)
  | [] => (work, cell, rev.reverse)
  | cmd :: rest =>
    let serial := cell.nextTicket
    let (next, cell, action) := prepare work cell pid cmd
    prepareAll pid next cell (prependAction cmd pid serial action rev) rest

private def refusedFor (issuer : R) (cmd : Prepared p) : Option (p.Job issuer) :=
  match cmd with
  | .publish (.jobFull r _ job) => if h : r == issuer then some ((eq_of_beq h) ▸ job) else none
  | _ => none

/-- One batched refusal event uses the FIFO position freed by this turn. -/
private def notifyRefusal {r : R} (w : World prog) (pid : Pid r) (cmds : List (Prepared p)) : World prog := Id.run do
  let some notify := w.onRefused | return w
  let jobs := cmds.filterMap (refusedFor r)
  if jobs.isEmpty then return w
  return w.enqueueSystem pid (notify r jobs)

omit [LawfulHashable R] in
@[simp] private theorem workLimit_notifyRefusal {r : R} (w : World prog) (pid : Pid r) (cmds : List (Prepared p)) :
    (notifyRefusal w pid cmds).workLimit = w.workLimit := by
  unfold notifyRefusal
  dsimp only [Id.run, Bind.bind, Pure.pure, Id.instMonad]
  split <;> try rfl
  split <;> simp

omit [LawfulHashable R] in
@[simp] private theorem outstanding_notifyRefusal {r : R} (w : World prog) (pid : Pid r) (cmds : List (Prepared p)) :
    (notifyRefusal w pid cmds).outstanding = w.outstanding := by
  unfold notifyRefusal
  dsimp only [Id.run, Bind.bind, Pure.pure, Id.instMonad]
  split <;> try rfl
  split <;> simp

private def submitAll (w : World prog) (rev : List (Output p)) :
    List (Prepared p) → World prog × List (Output p)
  | [] => (w, rev.reverse)
  | cmd :: rest =>
    let (next, out) := submit w cmd
    submitAll next (out :: rev) rest

private def emitOne (source : Address R) (w : World prog) (cmd : Prepared p) :
    World prog × Option (Output p) :=
  match cmd with
  | .publish out => (w, some out)
  | .deliver dst e => w.emitEnvelope ⟨source, ⟨_, dst⟩, e, none, none⟩
  | .checked env => w.emitEnvelope env
  | .reply ref e =>
    w.emitEnvelope ⟨source, ⟨_, ref.ticket.owner⟩, e, none, some ref.ticket.serial⟩
  | .monitor m => let (next, out) := w.watchActor m; (next, some out)

private def emitAll (source : Address R) (w : World prog) (rev : List (Output p)) :
    List (Prepared p) → World prog × List (Output p)
  | [] => (w, rev.reverse)
  | cmd :: rest =>
    let (next, out) := emitOne source w cmd
    emitAll source next (match out with | none => rev | some o => o :: rev) rest

private def afterDequeue (c : Cell prog r) (remaining : Std.Queue (p.Event r)) : Cell prog r :=
  { c with mailbox := remaining, size := c.size - 1, readIndex := c.readIndex + 1,
           replyPositions := c.replyPositions.erase c.readIndex }

private def readyAfter (addr : Address R) (rest : Std.Queue (Address R))
    (remaining : Std.Queue (p.Event addr.role)) : Std.Queue (Address R) :=
  if remaining.isEmpty then rest else rest.enqueue addr

/-- Consume only the selected input. State, pending effects, and peer actors keep their
previous values. The next message, if any, goes to the back of the ready queue. -/
def consumeOnly (w : World prog) (addr : Address R) (rest : Std.Queue (Address R))
    (c : Cell prog addr.role) (remaining : Std.Queue (p.Event addr.role)) : World prog :=
  put { w with ready := readyAfter addr rest remaining } (afterDequeue c remaining)

omit [LawfulHashable R] in
theorem consumeOnly_state (w : World prog) (addr : Address R) (rest : Std.Queue (Address R))
    (c : Cell prog addr.role) (remaining : Std.Queue (p.Event addr.role))
    (bound : w.lookup addr.role = some addr.pid) :
    ((w.consumeOnly addr rest c remaining).inspect addr.pid).map Cell.state = some c.state := by
  unfold lookup at bound
  simp [consumeOnly, inspect, put, lookup, bound, afterDequeue]

/-- Run at most one FIFO message. One ready token per nonempty live mailbox gives round robin. -/
private def turnWith (submitCommands : Address R → World prog → List (Output p) →
    List (Prepared p) → World prog × List (Output p)) (w : World prog) :
    World prog × List (Output p) := Id.run do
  let some (addr, rest) := w.ready.dequeue? | return (w, [])
  let base := { w with ready := rest }
  let some c := w.inspect addr.pid | return (base, [])
  let some (e, remaining) := c.mailbox.dequeue? | return (base, [])
  let result := (prog addr.role).step c.state e
  -- Look ahead only far enough to distinguish an exact fit from one extra command.
  unless (result.2.drop w.commandLimit).isEmpty do
    return (w.consumeOnly addr rest c remaining, [.turnRejected addr.role addr.pid e w.commandLimit])
  let updated := { afterDequeue c remaining with state := result.1, reachable := .turn c.reachable e }
  let ready := readyAfter addr rest remaining
  let (work, cell, cmds) := prepareAll addr.pid base.work updated [] result.2
  let committed := put { base with ready, work } cell
  return submitCommands addr (notifyRefusal committed addr.pid cmds) [.dispatched addr.role addr.pid e] cmds

/-- Legacy atomic turn, retained for direct model users and historical recordings. -/
def dispatch (w : World prog) := turnWith (fun _ => submitAll) w

/-- A split turn leaves actor sends in transit until an explicit route delivery. -/
def emitTurn (w : World prog) := turnWith emitAll w

omit [LawfulHashable R] in
/-- Oversized turns on either scheduler consume exactly the input, restore the old state,
and report only a refusal. Equality of the entire world rules out partial command effects. -/
theorem reject_oversized_turn (w : World prog) (addr : Address R) (rest : Std.Queue (Address R))
    (c : Cell prog addr.role) (e : p.Event addr.role) (remaining : Std.Queue (p.Event addr.role))
    (ready : w.ready.dequeue? = some (addr, rest)) (live : w.inspect addr.pid = some c)
    (head : c.mailbox.dequeue? = some (e, remaining))
    (over : w.commandLimit < ((prog addr.role).step c.state e).2.length) :
    let refused := (w.consumeOnly addr rest c remaining,
      [Output.turnRejected addr.role addr.pid e w.commandLimit])
    w.dispatch = refused ∧ w.emitTurn = refused := by
  have nonempty : ¬ (((prog addr.role).step c.state e).2.drop w.commandLimit).isEmpty := by
    simp only [List.isEmpty_iff, List.drop_eq_nil_iff]
    omega
  simp [dispatch, emitTurn, turnWith, ready, live, head, nonempty]

omit [LawfulHashable R] in
/-- A successful native turn implies that the actor's entire command list fit the quota. -/
theorem emitTurn_committed_within (w : World prog) (addr : Address R) (rest : Std.Queue (Address R))
    (c : Cell prog addr.role) (e : p.Event addr.role) (remaining : Std.Queue (p.Event addr.role))
    (ready : w.ready.dequeue? = some (addr, rest)) (live : w.inspect addr.pid = some c)
    (head : c.mailbox.dequeue? = some (e, remaining))
    (committed : w.emitTurn.2.head? = some (.dispatched addr.role addr.pid e)) :
    ((prog addr.role).step c.state e).2.length ≤ w.commandLimit := by
  apply Nat.le_of_not_lt
  intro over
  rw [(reject_oversized_turn w addr rest c e remaining ready live head over).2] at committed
  simp at committed

omit [LawfulHashable R] in
@[simp] theorem workLimit_send (w : World prog) (pid : Pid r) (e : p.Event r) :
    (w.send pid e).1.workLimit = w.workLimit := by
  unfold send
  split <;> first | rfl | split <;> rfl

private def Prepared.isJob : Prepared p → Bool
  | .monitor _ => false
  | .publish out => out.isJob
  | .deliver .. | .reply .. | .checked .. => false

omit [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R] in
private theorem prependAction_count (cmd : Command p r) (pid : Pid r) (serial : Nat)
    (out : Prepared p) (rev : List (Prepared p)) :
    (prependAction cmd pid serial out rev).countP Prepared.isJob =
      (out :: rev).countP Prepared.isJob := by
  unfold prependAction
  split <;> simp [List.countP_cons, Prepared.isJob, Output.isJob]

omit [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R] in
private theorem prepareTimer_nonjob (c : Cell prog r) (pid : Pid r) (key : Option Nat) (ms : Nat)
    (e : p.Event r) : (prepareTimer c pid key ms e).2.isJob = false := by
  cases h : c.timers.arm key c.nextTicket with
  | none => simp [prepareTimer, admitTimer, h, Prepared.isJob, Output.isJob]
  | some pair => cases pair; simp [prepareTimer, admitTimer, h, Prepared.isJob, Output.isJob]

omit [LawfulHashable R] in
private theorem prepare_count {n : Nat} (s : WorkAdmission R (some n)) (c : Cell prog r)
    (pid : Pid r) (cmd : Command p r) :
    let (next, _, out) := prepare s c pid cmd
    next.held.size = s.held.size + (if out.isJob then 1 else 0) := by
  cases cmd <;> try rfl
  case after ms e => simp [prepare, prepareTimer_nonjob]
  case afterKey key ms e => simp [prepare, prepareTimer_nonjob]
  case call key dst build ms e => simp [prepare, prepareTimer_nonjob]
  case cancelTimer key =>
    cases h : c.timers.findKey? key <;> simp [prepare, h, Prepared.isJob, Output.isJob]
  case request job =>
    cases h : s.reserve (Ticket.workKey (⟨pid, c.nextTicket⟩ : Ticket r)) with
    | none => simp [prepare, admitJob, h, Prepared.isJob, Output.isJob]
    | some next =>
      by_cases full : n ≤ c.jobSerials.size + c.replyPositions.size
      · simp [prepare, admitJob, h, full, Prepared.isJob, Output.isJob]
      · simpa [prepare, admitJob, h, full, Prepared.isJob, Output.isJob] using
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
    have tail := ih (s := next) (c := cell) (rev := prependAction cmd pid c.nextTicket out rev)
    simp only [prepareAll, h, prependAction_count, List.countP_cons] at one tail ⊢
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
      | monitor m =>
        have keeps : (w.watchActor m).1.jobLedger = w.jobLedger := by
          unfold watchActor
          dsimp only
          repeat' first | rfl | split | (unfold enqueueSystem)
        have notice : (w.watchActor m).2.isJob = false := by
          unfold watchActor
          dsimp only
          repeat' first | rfl | split
        exact ⟨congrArg Prod.fst keeps, congrArg (fun x => x.2.size) keeps, notice⟩
      | publish out => exact ⟨rfl, rfl, rfl⟩
      | checked env =>
        have h := ledger_admit w env
        exact ⟨congrArg Prod.fst h.1, congrArg (fun x => x.2.size) h.1, h.2⟩
      | reply ref e =>
        exact ⟨(complete_work w ref.ticket e).1, (complete_work w ref.ticket e).2, rfl⟩
      | deliver pid e =>
        refine ⟨workLimit_send _ _ _, ?_, rfl⟩
        change (w.send pid e).1.outstanding = w.outstanding
        unfold send
        split <;> first | rfl | split <;> rfl
    simpa [submitAll, List.countP_cons, step.1, step.2.1, step.2.2, Nat.add_assoc,
      Nat.add_left_comm, Nat.add_comm] using tail

omit [LawfulHashable R] in
private theorem workLimit_emitAll (source : Address R) (w : World prog) (rev : List (Output p))
    (cmds : List (Prepared p)) : (emitAll source w rev cmds).1.workLimit = w.workLimit := by
  induction cmds generalizing w rev with
  | nil => rfl
  | cons cmd rest ih =>
    simp only [emitAll, ih]
    cases cmd with
    | publish out => rfl
    | monitor m =>
      unfold emitOne watchActor
      dsimp only
      repeat' first | rfl | exact workLimit_enqueueSystem .. | split
    | _ => exact congrArg Prod.fst (ledger_emit ..)

omit [LawfulHashable R] in
/-- Emission can reserve work but preserves the service's configured limit. -/
theorem workLimit_emitTurn (w : World prog) : w.emitTurn.1.workLimit = w.workLimit := by
  unfold emitTurn turnWith
  dsimp only [Id.run, Bind.bind, Pure.pure, Id.instMonad]
  split <;> try rfl
  split <;> try rfl
  split <;> try rfl
  split <;> try rfl
  rw [workLimit_emitAll, workLimit_notifyRefusal]
  rfl

omit [LawfulHashable R] in
/-- Sending prepared messages can change mailboxes but keeps the configured service limit. -/
theorem workLimit_dispatch (w : World prog) : w.dispatch.1.workLimit = w.workLimit := by
  unfold dispatch turnWith
  dsimp only [Id.run, Bind.bind, Pure.pure, Id.instMonad]
  split <;> try rfl
  split <;> try rfl
  split <;> try rfl
  split <;> try rfl
  rw [(submitAll_counts ..).1, workLimit_notifyRefusal]
  rfl

omit [LawfulHashable R] in
/-- Count the actual worker outputs of a whole turn, including a burst from one event.
Every emitted job is charged, and all previously outstanding jobs retain their slots. -/
theorem dispatch_job_count (w : World prog) {n : Nat} (configured : w.workLimit = some n) :
    w.dispatch.1.outstanding = w.outstanding + w.dispatch.2.countP Output.isJob := by
  unfold dispatch turnWith
  dsimp only [Id.run, Bind.bind, Pure.pure, Id.instMonad]
  split <;> try rfl
  split <;> try rfl
  split <;> try rfl
  split <;> try rfl
  unfold outstanding
  rw [(submitAll_counts _ _ _).2.1, (submitAll_counts _ _ _).2.2]
  simp only [List.countP_cons, Output.isJob, List.countP_nil, Bool.false_eq_true,
    ite_false, Nat.zero_add]
  rw [← prepareAll_count configured]
  exact outstanding_notifyRefusal ..

omit [LawfulHashable R] in
/-- A turn can publish only as many jobs as there were free slots on entry. -/
theorem dispatch_jobs_le (w : World prog) {n : Nat} (configured : w.workLimit = some n) :
    w.outstanding + w.dispatch.2.countP Output.isJob ≤ n := by
  rw [← dispatch_job_count w configured]
  exact w.dispatch.1.work.bounded n ((workLimit_dispatch w).trans configured)

end World
end RollCall
