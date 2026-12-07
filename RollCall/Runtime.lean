import RollCall.Recording
import RollCall.AdapterQueue
import Std.Sync.Channel
import Std.Async.Timer

namespace RollCall
variable {R : Type} [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R]
variable {p : Protocol R} {prog : Program p}

private structure Message {R : Type} [BEq R] [Hashable R] {p : Protocol R} (prog : Program p) where
  apply : World prog → BaseIO (World prog × List (Output p) × BaseIO Unit)
  reject : BaseIO Unit

private structure Subscriptions (R : Type) where
  next : Nat := 0
  waiting : Std.HashMap (Nat × Nat) (IO.Promise (Option (Down R))) := ∅

/-- Only a definitionally silent callback can take the fast path. Forwarded or opaque
callbacks stay enabled. The start functions select both modes automatically. -/
inductive CallbackMode {α : Type} : (α → BaseIO Unit) → Type where
  | silent : CallbackMode (fun _ => pure ())
  | enabled : CallbackMode f

private def CallbackMode.get? {f : α → BaseIO Unit} : CallbackMode f → Option (α → BaseIO Unit)
  | .silent => none
  | .enabled => some f

private structure ObserverQueue where
  -- The owner is the single producer. Its final none follows every submitted callback.
  queue : Std.Channel (Option (BaseIO Unit))
  task : Task (Except IO.Error Unit)

private def ObserverQueue.start : IO ObserverQueue := do
  let queue : Std.Channel (Option (BaseIO Unit)) ← Std.Channel.new
  let task ← IO.asTask (prio := .dedicated) do
    repeat
      let some action ← queue.sync.recv | break
      action
  return ⟨queue, task⟩

private def ObserverQueue.submit (q : ObserverQueue) (f : α → BaseIO Unit) (x : α) : BaseIO Unit :=
  q.queue.sync.send (some (f x))

/-- A local single-owner runtime. Public operations acknowledge a serialized transition. -/
structure Runtime {R : Type} [BEq R] [Hashable R] {p : Protocol R} (prog : Program p) where
  private inbox : Std.CloseableChannel (Message prog)
  private record : Option (Frame p → BaseIO Unit)
  private subscriptions : IO.Ref (Subscriptions R)
  private owner : Task (Except IO.Error Unit)
  private callbacks : Option ObserverQueue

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

private def publish (w : World prog) (observe : Output p → BaseIO Unit) (now : Nat)
    (alarms : List (Alarm p)) (outputs : List (Output p)) : BaseIO (List (Alarm p)) := do
  let mut pending := alarms
  for o in outputs do
    observe o
    if let .timer r t ms e := o then
      if w.timerActive t then pending := insertAlarm ⟨now + ms, r, t, e⟩ pending
  return pending.filter fun a => w.timerActive a.ticket

private inductive Wake (α : Type) where
  | message (value : Option α)
  | clock

private def waitUntil (ch : Std.CloseableChannel α) (ms : Nat) : IO (Wake α) :=
  Std.Async.Async.block do
    let timer ← Std.Async.Selector.sleep (.ofNat ms)
    Std.Async.Selectable.one #[
      .case ch.recvSelector (fun m => pure (.message m)),
      .case timer (fun _ => pure .clock)]

private def commit (w : World prog) (input : Input p) (record : Option (Frame p → BaseIO Unit)) :
    BaseIO (World prog × input.Reply × List (Output p)) := do
  let result := input.apply w
  if let some notify := record then notify ⟨input, input.receipt result.2.1 result.2.2⟩
  return result

private def loop (inbox : Std.CloseableChannel (Message prog)) (initial : World prog)
    (observe : Output p → BaseIO Unit) (record : Option (Frame p → BaseIO Unit))
    (onRetire : Address R → BaseIO (List ((r : R) × Ticket r))) : IO Unit := do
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
      let (next, outputs, acknowledge) ← handle.apply w
      w := next
      for output in outputs do
        if let .retired addr := output then
          for ⟨_, ticket⟩ in ← onRetire addr do
            -- Only jobs removed before a worker claimed them can return credit here.
            let (settled, _, _) ← commit w (.abandonJob ticket) record
            w := settled
      alarms ← publish w observe (← IO.monoMsNow) alarms outputs
      acknowledge
    let now ← IO.monoMsNow
    if let a :: rest := alarms then
      if a.due ≤ now then
        let (next, d, _) ← commit w (.complete a.ticket a.event) record
        w := next
        -- A full mailbox retains this result. Dispatch below frees a place.
        alarms := if d == .full then insertAlarm { a with due := now + 1 } rest else rest
    if !w.ready.isEmpty then
      let (next, _, outputs) ← commit w .emitTurn record
      w := next
      alarms ← publish w observe (← IO.monoMsNow) alarms outputs
      while let env :: _ := w.inFlight do
        let (next, _, outputs) ← commit w (.deliver env.source env.destination) record
        w := next
        alarms ← publish w observe (← IO.monoMsNow) alarms outputs

private def startWithLimits (prog : Program p) (capacity : Nat) (workLimit : Option Nat)
    (onRefused : Option ((r : R) → List (p.Job r) → p.Event r))
    (observe : Option (Output p → BaseIO Unit)) (record : Option (Frame p → BaseIO Unit))
    (timerLimit := 64) (ingressCapacity := 256) (transitLimit : Option Nat := none)
    (onOutput : Output p → BaseIO Unit := fun _ => pure ())
    (onRetire : Address R → BaseIO (List ((r : R) × Ticket r)) := fun _ => pure [])
    (onShutdown : BaseIO Unit := pure ()) (commandLimit := defaultCommandLimit) : IO (Runtime prog) := do
  if capacity == 0 then throw <| IO.userError "mailbox capacity must be positive"
  let scope ← scopes.atomically (modifyGet fun n => (n, n + 1))
  let inbox ← Std.CloseableChannel.new (some ingressCapacity)
  let callbacks ← if observe.isSome || record.isSome then some <$> ObserverQueue.start
    else pure none
  let recordAsync := callbacks.bind fun q => record.map q.submit
  let observeAsync := callbacks.bind fun q => observe.map q.submit
  let subscriptions ← IO.mkRef ({} : Subscriptions R)
  let publishOutput := fun (out : Output p) => do
    if let .down d := out then
      let key := (d.pid.generation, d.watcher)
      let sub ← subscriptions.get
      if let some reply := sub.waiting[key]? then
        subscriptions.set { sub with waiting := sub.waiting.erase key }
        reply.resolve (some d)
    onOutput out
    if let some notify := observeAsync then notify out
  let owner ← IO.asTask (prio := .dedicated) do
    try
      loop inbox { capacity, scope, workLimit, timerLimit, onRefused, transitLimit, commandLimit }
        publishOutput recordAsync onRetire
    finally
      discard inbox.close.toBaseIO
      while let some message ← inbox.tryRecv do message.reject
      onShutdown
      let sub ← subscriptions.get
      subscriptions.set {}
      for (_, reply) in sub.waiting do reply.resolve none
      if let some q := callbacks then q.queue.sync.send none
  return ⟨inbox, recordAsync, subscriptions, owner, callbacks⟩

/-- User observers and recorders run in commit order on a separate task. -/
def start (prog : Program p) (capacity := 64)
    (observe : Output p → BaseIO Unit := fun _ => pure ())
    (record : Frame p → BaseIO Unit := fun _ => pure ()) (timerLimit := 64)
    (ingressCapacity := 256) (transitLimit : Option Nat := none)
    (commandLimit := defaultCommandLimit)
    (selection : CallbackMode observe × CallbackMode record := by
      constructor <;> first | exact .silent | exact .enabled) : IO (Runtime prog) :=
  startWithLimits prog capacity none none
    selection.1.get?
    selection.2.get? (timerLimit := timerLimit)
    (ingressCapacity := ingressCapacity) (transitLimit := transitLimit) (commandLimit := commandLimit)

private def request (rt : Runtime prog) (f : World prog → BaseIO (World prog × α × List (Output p))) : IO α := do
  let reply : IO.Promise (Option α) ← IO.Promise.new
  rt.inbox.sync.send {
    apply := fun w => do
      let (next, value, outputs) ← f w
      return (next, outputs, reply.resolve (some value))
    reject := reply.resolve none
  }
  let some (some result) ← IO.wait reply.result? | throw <| IO.userError "scheduler stopped before replying"
  return result

private def call (rt : Runtime prog) (f : World prog → World prog × α × List (Output p)) : IO α :=
  request rt (pure ∘ f)

def read (rt : Runtime prog) (f : World prog → α) : IO α :=
  call rt fun w => (w, f w, [])

/-- From outside an observer, wait until callbacks have processed preceding owner commits. -/
def flushObservers (rt : Runtime prog) : IO Unit := do
  let some q := rt.callbacks | return
  let done ← IO.Promise.new
  request rt fun w => do
    q.queue.sync.send (some (done.resolve ()))
    return (w, (), [])
  discard <| IO.wait done.result?

/-- After close, wait for outstanding observer work from a separate caller. -/
def joinObservers (rt : Runtime prog) : IO Unit := do
  if let some q := rt.callbacks then IO.ofExcept (← IO.wait q.task)

def lookup (rt : Runtime prog) (role : R) : IO (Option (Pid role)) := rt.read (·.lookup role)

def state (rt : Runtime prog) {r : R} (pid : Pid r) : IO (Option (p.State r)) :=
  rt.read fun w => (w.inspect pid).map (·.state)

private def submit (rt : Runtime prog) (input : Input p) : IO input.Reply :=
  request rt fun w => commit w input rt.record

/-- Install all members of a validated forest at one owner boundary. -/
def startForest (rt : Runtime prog) (specs : List (ChildSpec R)) : IO Bool :=
  submit rt (.startForest specs)

def spawn (rt : Runtime prog) (role : R) (supervised := false) : IO (Option (Pid role)) :=
  submit rt (.spawn role supervised)

def send (rt : Runtime prog) {r : R} (pid : Pid r) (event : p.Event r) : IO Delivery :=
  submit rt (.send pid event)

def complete (rt : Runtime prog) {r : R} (ticket : Ticket r) (event : p.Event r) : IO Delivery :=
  submit rt (.complete ticket event)

def reply (rt : Runtime prog) {r : R} (ref : CallRef r) (event : p.Event r) : IO Delivery :=
  rt.complete ref.ticket event

def cancelCall (rt : Runtime prog) {r : R} (ref : CallRef r) : IO TimerCancel :=
  submit rt (.cancelTimer ref.ticket)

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

def crash (rt : Runtime prog) {r : R} (pid : Pid r) : IO (Option (Pid r)) :=
  request rt fun w => do commit w (.crashAt pid (← IO.monoMsNow)) rt.record

/-- Refuse new calls, finish accepted calls and join the scheduler. Future alarms are abandoned. -/
def close (rt : Runtime prog) : IO Unit := do
  discard rt.inbox.close.toBaseIO
  IO.ofExcept (← IO.wait rt.owner)
end Runtime

/-- Blocking adapters run on this fixed number of dedicated workers. -/
structure Service {R : Type} [BEq R] [Hashable R] {p : Protocol R} (prog : Program p) where
  runtime : Runtime prog
  private workers : Array (Task (Except IO.Error Unit))

namespace Service
/-- Route a turn's refused jobs back to their issuer as one typed event. -/
inductive Admission {R : Type} (p : Protocol R) where
  | unlimited
  | bounded (limit : Nat) (onFull : (r : R) → List (p.Job r) → p.Event r)

private def workLoop (rt : Runtime prog) (queue : IO.Ref (Internal.AdapterQueue p))
    (run : (r : R) → p.Job r → JobCancellation → IO (p.Event r))
    (onError : (r : R) → p.Job r → IO.Error → p.Event r) : IO Unit := do
  repeat
    let assignment ← try
        rt.request fun w => do return (w, ← Internal.AdapterQueue.take queue, [])
      catch _ => return
    let some (job, cancel) ← IO.wait assignment | return
    let result ← if ← cancel.isCancelled then pure none else do
      try pure (some (← run job.role job.value cancel))
      catch err =>
        if ← cancel.isCancelled then pure none
        else pure (some (onError job.role job.value err))
    try
      rt.request fun w => do
        Internal.AdapterQueue.finished queue job.ticket
        match result with
        | some event =>
          let (next, _, outputs) ← Runtime.commit w (.finishJob job.ticket event) rt.record
          return (next, (), outputs)
        | none =>
          let (next, _, outputs) ← Runtime.commit w (.abandonJob job.ticket) rt.record
          return (next, (), outputs)
    catch _ => return

/-- A managed adapter gets a read-only token for its issuing incarnation. Poll it between
blocks or wait for it when the adapter can sleep until retirement. -/
def startCancellable (prog : Program p)
    (run : (r : R) → p.Job r → JobCancellation → IO (p.Event r))
    (onError : (r : R) → p.Job r → IO.Error → p.Event r)
    (workers := 2) (capacity := 64)
    (observe : Output p → BaseIO Unit := fun _ => pure ())
    (record : Frame p → BaseIO Unit := fun _ => pure ())
    (admission : Admission p := .unlimited) (timerLimit := 64) (ingressCapacity := 256)
    (transitLimit : Option Nat := none) (commandLimit := defaultCommandLimit)
    (selection : CallbackMode observe × CallbackMode record := by
      constructor <;> first | exact .silent | exact .enabled) :
    IO (Service prog) := do
  if workers == 0 then throw <| IO.userError "at least one adapter worker is required"
  let queue ← IO.mkRef ({} : Internal.AdapterQueue p)
  let (limit, refusal) := match admission with
    | .unlimited => (none, none)
    | .bounded n onFull => (some n, some onFull)
  let rt ← Runtime.startWithLimits prog capacity limit refusal
    selection.1.get?
    selection.2.get?
    (timerLimit := timerLimit) (ingressCapacity := ingressCapacity) (transitLimit := transitLimit)
    (commandLimit := commandLimit)
    (onOutput := fun out => do
      if let .job r t work := out then Internal.AdapterQueue.offer queue ⟨r, t, work⟩)
    (onRetire := fun addr => Internal.AdapterQueue.retire queue addr.pid)
    (onShutdown := Internal.AdapterQueue.shutdown queue)
  let mut pool := #[]
  for _ in [:workers] do
    pool := pool.push (← IO.asTask (prio := .dedicated) (workLoop rt queue run onError))
  return ⟨rt, pool⟩

/-- Existing adapters run to completion. A job still queued when its owner retires is removed. -/
def start (prog : Program p) (run : (r : R) → p.Job r → IO (p.Event r))
    (onError : (r : R) → p.Job r → IO.Error → p.Event r)
    (workers := 2) (capacity := 64)
    (observe : Output p → BaseIO Unit := fun _ => pure ())
    (record : Frame p → BaseIO Unit := fun _ => pure ())
    (admission : Admission p := .unlimited) (timerLimit := 64) (ingressCapacity := 256)
    (transitLimit : Option Nat := none) (commandLimit := defaultCommandLimit)
    (selection : CallbackMode observe × CallbackMode record := by
      constructor <;> first | exact .silent | exact .enabled) :
    IO (Service prog) :=
  startCancellable prog (fun r job _ => run r job) onError workers capacity observe record
    admission timerLimit ingressCapacity transitLimit commandLimit selection

def close (s : Service prog) : IO Unit := do
  try s.runtime.close finally
    for task in s.workers do IO.ofExcept (← IO.wait task)
end Service
end RollCall
