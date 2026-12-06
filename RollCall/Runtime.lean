import RollCall.Recording
import Std.Sync.Channel
import Std.Async.Timer

namespace RollCall
variable {R : Type} [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R]
variable {p : Protocol R} {prog : Program p}

private structure Message {R : Type} [BEq R] [Hashable R] {p : Protocol R} (prog : Program p) where
  apply : World prog → BaseIO (World prog × List (Output p))
  reject : BaseIO Unit

private structure Subscriptions (R : Type) where
  next : Nat := 0
  waiting : Std.HashMap (Nat × Nat) (IO.Promise (Option (Down R))) := ∅

/-- A local single-owner runtime. Public operations acknowledge a serialized transition. -/
structure Runtime {R : Type} [BEq R] [Hashable R] {p : Protocol R} (prog : Program p) where
  private inbox : Std.CloseableChannel (Message prog)
  private record : Frame p → BaseIO Unit
  private subscriptions : IO.Ref (Subscriptions R)
  private owner : Task (Except IO.Error Unit)

namespace Runtime
private initialize scopes : Std.Mutex Nat ← Std.Mutex.new 1
private structure Alarm (p : Protocol R) where
  due : Nat
  role : R
  ticket : Ticket role
  event : p.Event role

private def insertAlarm (a : Alarm p) : List (Alarm p) → List (Alarm p)
  | [] => [a]
  | h :: t => if a.due < h.due then a :: h :: t else h :: insertAlarm a t

private def publish (observe : Output p → BaseIO Unit) (now : Nat)
    (alarms : List (Alarm p)) (outputs : List (Output p)) : BaseIO (List (Alarm p)) := do
  let mut pending := alarms
  for o in outputs do
    observe o
    if let .timer r t ms e := o then
      pending := insertAlarm ⟨now + ms, r, t, e⟩ pending
  return pending

private inductive Wake (α : Type) where
  | message (value : Option α)
  | clock

private def waitUntil (ch : Std.CloseableChannel α) (ms : Nat) : IO (Wake α) :=
  Std.Async.Async.block do
    let timer ← Std.Async.Selector.sleep (.ofNat ms)
    Std.Async.Selectable.one #[
      .case ch.recvSelector (fun m => pure (.message m)),
      .case timer (fun _ => pure .clock)]

private def commit (w : World prog) (input : Input p) (record : Frame p → BaseIO Unit) :
    BaseIO (World prog × input.Reply × List (Output p)) := do
  let result := input.apply w
  record ⟨input, input.receipt result.2.1 result.2.2⟩
  return result

private def loop (inbox : Std.CloseableChannel (Message prog)) (initial : World prog)
    (observe : Output p → BaseIO Unit) (record : Frame p → BaseIO Unit) : IO Unit := do
  let mut w := initial
  let mut alarms : List (Alarm p) := []
  repeat
    -- A queued RPC, a due timer and one actor each get a scheduling opportunity.
    let mut msg ← inbox.tryRecv
    if msg.isNone then
      if ← inbox.isClosed then
        -- close may race the unsuccessful tryRecv. Drain earlier accepted requests.
        msg ← inbox.tryRecv
        if msg.isNone then break
      else if w.ready.isEmpty then
        match alarms with
        | [] => msg ← inbox.sync.recv
        | a :: _ =>
          let now ← IO.monoMsNow
          if now < a.due then
            match ← waitUntil inbox (a.due - now) with
            | .message m => msg := m
            | .clock => pure ()
    if let some handle := msg then
      let (next, outputs) ← handle.apply w
      w := next
      alarms ← publish observe (← IO.monoMsNow) alarms outputs
    let now ← IO.monoMsNow
    if let a :: rest := alarms then
      if a.due ≤ now then
        let (next, d, _) ← commit w (.complete a.ticket a.event) record
        w := next
        -- A full mailbox retains this result. Dispatch below frees a place.
        alarms := if d == .full then insertAlarm { a with due := now + 1 } rest else rest
    if !w.ready.isEmpty then
      let (next, _, outputs) ← commit w .dispatch record
      w := next
      alarms ← publish observe (← IO.monoMsNow) alarms outputs

private def startWithLimits (prog : Program p) (capacity : Nat) (workLimit : Option Nat)
    (observe : Output p → BaseIO Unit) (record : Frame p → BaseIO Unit) : IO (Runtime prog) := do
  if capacity == 0 then throw <| IO.userError "mailbox capacity must be positive"
  let scope ← scopes.atomically (modifyGet fun n => (n, n + 1))
  let inbox ← Std.CloseableChannel.new
  let subscriptions ← IO.mkRef ({} : Subscriptions R)
  let publishOutput := fun (out : Output p) => do
    if let .down d := out then
      let key := (d.pid.generation, d.watcher)
      let sub ← subscriptions.get
      if let some reply := sub.waiting[key]? then
        subscriptions.set { sub with waiting := sub.waiting.erase key }
        reply.resolve (some d)
    observe out
  let owner ← IO.asTask (prio := .dedicated) do
    try loop inbox { capacity, scope, workLimit } publishOutput record finally
      discard inbox.close.toBaseIO
      while let some message ← inbox.tryRecv do message.reject
      let sub ← subscriptions.get
      subscriptions.set {}
      for (_, reply) in sub.waiting do reply.resolve none
  return ⟨inbox, record, subscriptions, owner⟩

/-- The observer runs at commit order on the owner. Enqueue adapter work there and return promptly. -/
def start (prog : Program p) (capacity := 64)
    (observe : Output p → BaseIO Unit := fun _ => pure ())
    (record : Frame p → BaseIO Unit := fun _ => pure ()) : IO (Runtime prog) :=
  startWithLimits prog capacity none observe record

private def request (rt : Runtime prog) (f : World prog → BaseIO (World prog × α × List (Output p))) : IO α := do
  let reply : IO.Promise (Option α) ← IO.Promise.new
  rt.inbox.sync.send {
    apply := fun w => do
      let (next, value, outputs) ← f w
      reply.resolve (some value)
      return (next, outputs)
    reject := reply.resolve none
  }
  let some (some result) ← IO.wait reply.result? | throw <| IO.userError "scheduler stopped before replying"
  return result

private def call (rt : Runtime prog) (f : World prog → World prog × α × List (Output p)) : IO α :=
  request rt (pure ∘ f)

def read (rt : Runtime prog) (f : World prog → α) : IO α :=
  call rt fun w => (w, f w, [])

def lookup (rt : Runtime prog) (role : R) : IO (Option (Pid role)) := rt.read (·.lookup role)

def state (rt : Runtime prog) {r : R} (pid : Pid r) : IO (Option (p.State r)) :=
  rt.read fun w => (w.inspect pid).map (·.state)

private def submit (rt : Runtime prog) (input : Input p) : IO input.Reply :=
  request rt fun w => commit w input rt.record

def spawn (rt : Runtime prog) (role : R) (supervised := false) : IO (Option (Pid role)) :=
  submit rt (.spawn role supervised)

def send (rt : Runtime prog) {r : R} (pid : Pid r) (event : p.Event r) : IO Delivery :=
  submit rt (.send pid event)

def complete (rt : Runtime prog) {r : R} (ticket : Ticket r) (event : p.Event r) : IO Delivery :=
  submit rt (.complete ticket event)

def monitor (rt : Runtime prog) {r : R} (pid : Pid r) (watcher : Nat) : IO Bool :=
  submit rt (.monitor pid watcher)

/-- Subscribe to a single incarnation. A stale registration returns none immediately.
The task resolves once on retirement, or with none when the runtime closes. -/
def watch (rt : Runtime prog) {r : R} (pid : Pid r) : IO (Option (Task (Option (Down R)))) :=
  request rt fun w => do
    let sub ← rt.subscriptions.get
    let (next, ok, _) ← commit w (.monitor pid sub.next) rt.record
    if !ok then return (w, none, [])
    let reply ← IO.Promise.new
    rt.subscriptions.set {
      next := sub.next + 1
      waiting := sub.waiting.insert (pid.generation, sub.next) reply }
    return (next, some (reply.result?.map (sync := true) Option.join), [])

def stop (rt : Runtime prog) {r : R} (pid : Pid r) : IO Unit := submit rt (.stop pid)

def crash (rt : Runtime prog) {r : R} (pid : Pid r) : IO (Option (Pid r)) := submit rt (.crash pid)

/-- Refuse new calls, finish accepted calls and join the scheduler. Future alarms are abandoned. -/
def close (rt : Runtime prog) : IO Unit := do
  discard rt.inbox.close.toBaseIO
  IO.ofExcept (← IO.wait rt.owner)
end Runtime

/-- Blocking adapters run on this fixed number of dedicated workers. -/
structure Service {R : Type} [BEq R] [Hashable R] {p : Protocol R} (prog : Program p) where
  runtime : Runtime prog
  private jobs : Std.CloseableChannel (Output p)
  private workers : Array (Task (Except IO.Error Unit))

namespace Service
/-- Opting into bounded admission requires handling refusals. The callback runs on the owner. -/
inductive Admission {R : Type} (p : Protocol R) where
  | unlimited
  | bounded (limit : Nat) (onFull : (r : R) → Pid r → p.Job r → BaseIO Unit)

def start (prog : Program p) (run : (r : R) → p.Job r → IO (p.Event r))
    (onError : (r : R) → p.Job r → IO.Error → p.Event r)
    (workers := 2) (capacity := 64)
    (observe : Output p → BaseIO Unit := fun _ => pure ())
    (record : Frame p → BaseIO Unit := fun _ => pure ())
    (admission : Admission p := .unlimited) : IO (Service prog) := do
  if workers == 0 then throw <| IO.userError "at least one adapter worker is required"
  let jobs ← Std.CloseableChannel.new
  let limit := match admission with | .unlimited => none | .bounded n _ => some n
  let rt ← Runtime.startWithLimits prog capacity limit (record := record) fun o => do
    observe o
    match o with
    | .job .. => discard <| jobs.trySend o
    | .jobFull r pid job =>
      if let .bounded _ onFull := admission then onFull r pid job
    | _ => pure ()
  let mut pool := #[]
  for _ in [:workers] do
    let task ← IO.asTask (prio := .dedicated) do
      for o in jobs.sync do
        if let .job r ticket job := o then
          let result ← try run r job catch e => pure (onError r job e)
          repeat
            let outcome ← try
              if limit.isSome then rt.submit (.finishJob ticket result)
              else rt.complete ticket result
            catch _ => return
            if outcome != .full then break
            IO.sleep 1
    pool := pool.push task
  return ⟨rt, jobs, pool⟩

def close (s : Service prog) : IO Unit := do
  try s.runtime.close finally
    discard s.jobs.close.toBaseIO
    for task in s.workers do IO.ofExcept (← IO.wait task)
end Service
end RollCall
