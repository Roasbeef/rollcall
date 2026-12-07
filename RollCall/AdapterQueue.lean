import RollCall.WorkAdmission

namespace RollCall

/-- The service signals this token when the issuing incarnation retires or the owner shuts down. -/
structure JobCancellation where
  private notification : Task (Option Unit)

namespace JobCancellation

/-- Poll between pieces of work, for example before reading another block. -/
def isCancelled (token : JobCancellation) : BaseIO Bool := IO.hasFinished token.notification

/-- Wait for retirement or shutdown. A waiting adapter occupies its worker until it returns. -/
def wait (token : JobCancellation) : BaseIO Unit := do
  discard <| IO.wait token.notification

/-- Stop at a cooperative cancellation point. The adapter's usual `finally` blocks still run. -/
def checkpoint (token : JobCancellation) : IO Unit := do
  if ← token.isCancelled then throw <| IO.userError "adapter job cancelled"

end JobCancellation

namespace Internal
variable {R : Type} [BEq R] [Hashable R] {p : Protocol R}

structure AdapterJob {R : Type} (p : Protocol R) where
  role : R
  ticket : Ticket role
  value : p.Job role

private abbrev Assignment (p : Protocol R) := AdapterJob p × JobCancellation

/-- Only the scheduler owner reads or writes this structure. Idle workers wait on promises
outside the owner. Removing queued work also drops the payload from the native FIFO. -/
structure AdapterQueue {R : Type} [BEq R] [Hashable R] (p : Protocol R) where
  private pending : Std.Queue (AdapterJob p) := ∅
  private idle : Std.Queue (IO.Promise (Option (Assignment p))) := ∅
  private running : Std.HashMap (WorkKey R) (IO.Promise Unit) := ∅

namespace AdapterQueue

private def assign (q : IO.Ref (AdapterQueue p)) (job : AdapterJob p) :
    BaseIO (Assignment p) := do
  let signal ← IO.Promise.new
  q.modify fun s => { s with running := s.running.insert job.ticket.workKey signal }
  return (job, ⟨signal.result?⟩)

def offer (q : IO.Ref (AdapterQueue p)) (job : AdapterJob p) : BaseIO Unit := do
  let s ← q.get
  match s.idle.dequeue? with
  | none => q.set { s with pending := s.pending.enqueue job }
  | some (worker, idle) =>
    q.set { s with idle }
    worker.resolve (some (← assign q job))

def take (q : IO.Ref (AdapterQueue p)) : BaseIO (Task (Option (AdapterJob p × JobCancellation))) := do
  let s ← q.get
  match s.pending.dequeue? with
  | some (job, pending) =>
    q.set { s with pending }
    return Task.pure (some (← assign q job))
  | none =>
    let worker ← IO.Promise.new
    q.set { s with idle := s.idle.enqueue worker }
    return worker.resultD none

def finished (q : IO.Ref (AdapterQueue p)) {r : R} (ticket : Ticket r) : BaseIO Unit :=
  q.modify fun s => { s with running := s.running.erase ticket.workKey }

def retire (q : IO.Ref (AdapterQueue p)) {r : R} (owner : Pid r) :
    BaseIO (List ((role : R) × Ticket role)) := do
  let s ← q.get
  let belongs := fun (key : WorkKey R) =>
    key.1 == r && key.2.1 == owner.scope && key.2.2.1 == owner.generation
  let mut keep : Std.Queue (AdapterJob p) := ∅
  let mut abandoned := []
  for job in s.pending.toArray do
    if belongs job.ticket.workKey then
      abandoned := ⟨job.role, job.ticket⟩ :: abandoned
    else
      keep := keep.enqueue job
  q.set { s with pending := keep }
  -- A running adapter can still be writing or releasing a resource. Its worker
  -- returns the ticket only after the adapter has unwound.
  for (key, signal) in s.running do
    if belongs key then signal.resolve ()
  return abandoned.reverse

def shutdown (q : IO.Ref (AdapterQueue p)) : BaseIO Unit := do
  let s ← q.get
  q.set {}
  for (_, signal) in s.running do signal.resolve ()
  for worker in s.idle.toArray do worker.resolve none

end AdapterQueue
end Internal
end RollCall
