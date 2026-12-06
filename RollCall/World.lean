import RollCall.Actor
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
  | timer (r : R) (ticket : Ticket r) (ms : Nat) (event : p.Event r)
  | sent (address : Address R) (result : Delivery)
  | down (notice : Down R)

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

namespace World
variable {p : Protocol R} {prog : Program p}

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

private def issue (c : Cell prog r) (pid : Pid r) (mk : Ticket r → Output p) :
    Cell prog r × Prepared p :=
  let serial := c.nextTicket
  ({ c with nextTicket := serial + 1, pending := c.pending.insert serial },
   .publish (mk ⟨pid, serial⟩))

private def prepare (c : Cell prog r) (pid : Pid r) (cmd : Command p r) :
    Cell prog r × Prepared p :=
  match cmd with
  | .tell dst e => (c, .deliver dst e)
  | .ask dst build => (c, .deliver dst (build pid))
  | .request job => issue c pid fun t => .job r t job
  | .after ms e => issue c pid fun t => .timer r t ms e

private def submit (w : World prog) (cmd : Prepared p) : World prog × Output p :=
  match cmd with
  | .publish out => (w, out)
  | .deliver dst e => let (next, d) := w.send dst e; (next, .sent ⟨_, dst⟩ d)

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
  let (cell, cmds) := result.2.foldl (fun (acc : Cell prog addr.role × List (Prepared p)) cmd =>
    let (next, action) := prepare acc.1 addr.pid cmd
    (next, action :: acc.2)) (updated, [])
  let committed := put { base with ready } cell
  let (w', rev) := cmds.reverse.foldl (fun (acc : World prog × List (Output p)) cmd =>
    let (next, out) := submit acc.1 cmd
    (next, out :: acc.2)) (committed, [.dispatched addr.role addr.pid e])
  return (w', rev.reverse)

end World
end RollCall
