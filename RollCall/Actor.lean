import RollCall.Timers

namespace RollCall

/-- A role selects all three types. A role can carry a connection or session key. -/
structure Protocol (Role : Type) where
  State : Role → Type
  Event : Role → Type
  Job : Role → Type

/-- A destination within one runtime lifetime. The role is a type index. -/
structure Pid {Role : Type} (role : Role) where
  generation : Nat
  scope : Nat
  deriving Repr, Inhabited

instance {R : Type} {r : R} : DecidableEq (Pid r) := fun
  | ⟨g, scope⟩, ⟨g', scope'⟩ => decidable_of_iff (g = g' ∧ scope = scope') (by simp)

structure Ticket {Role : Type} (role : Role) where
  owner : Pid role
  serial : Nat
  deriving Repr, DecidableEq

/-- A reply belongs to one call attempt of a typed caller. -/
structure CallRef {Role : Type} (caller : Role) where
  ticket : Ticket caller
  deriving Repr, DecidableEq

inductive Delivery where
  | admitted | stale | full | spent
  deriving Repr, DecidableEq, Inhabited

/-- The cause delivered to an actor monitoring a specific incarnation. -/
inductive ExitReason where
  | stopped | crashed | shutdown | intensity | unavailable
  deriving Repr, DecidableEq

structure ActorDown {R : Type} (target : R) where
  pid : Pid target
  reason : ExitReason
  deriving Repr

inductive Command {R : Type} (p : Protocol R) (self : R) where
  | tell {to : R} (pid : Pid to) (event : p.Event to)
  | tellChecked {to : R} (pid : Pid to) (event : p.Event to) (receipt : Delivery → p.Event self)
  | monitor {target : R} (pid : Pid target) (key : Nat) (onDown : ActorDown target → p.Event self)
  | ask {to : R} (pid : Pid to) (build : Pid self → p.Event to)
  | request (job : p.Job self)
  | after (ms : Nat) (event : p.Event self)
  | afterKey (key ms : Nat) (event : p.Event self)
  | cancelTimer (key : Nat)
  | call {to : R} (key : Nat) (dst : Pid to) (build : CallRef self → p.Event to)
      (ms : Nat) (onTimeout : p.Event self)
  | reply {to : R} (ref : CallRef to) (event : p.Event to)

structure Behavior {R : Type} (p : Protocol R) (r : R) where
  init : p.State r
  step : p.State r → p.Event r → p.State r × List (Command p r)

abbrev Program {R : Type} (p : Protocol R) := (r : R) → Behavior p r

/-- Pure do-notation for a handler. Commands accumulate in declaration order. -/
abbrev Turn {R : Type} (p : Protocol R) (r : R) :=
  StateT (p.State r) (StateM (Array (Command p r)))

namespace Turn
def emit {p : Protocol R} {r : R} (cmd : Command p r) : Turn p r Unit :=
  liftM (m := StateM (Array (Command p r))) (modify (·.push cmd))

def tell {p : Protocol R} {self to : R} (dst : Pid to) (e : p.Event to) : Turn p self Unit :=
  emit (.tell dst e)

/-- Send to the captured destination and offer the mailbox-admission result back to this actor. -/
def tellChecked {p : Protocol R} {self to : R} (dst : Pid to) (e : p.Event to)
    (receipt : Delivery → p.Event self) : Turn p self Unit := emit (.tellChecked dst e receipt)

/-- Subscribe once to an incarnation. Registration against a stale PID schedules unavailable.
Re-registering the same watcher PID, target PID and key keeps the original callback. -/
def monitor {p : Protocol R} {self target : R} (pid : Pid target) (key : Nat)
    (onDown : ActorDown target → p.Event self) : Turn p self Unit :=
  emit (.monitor pid key onDown)

/-- Build the outgoing message with the issuing incarnation as its typed reply address. -/
def ask {p : Protocol R} {self to : R} (dst : Pid to) (build : Pid self → p.Event to) :
    Turn p self Unit := emit (.ask dst build)

def request {p : Protocol R} {r : R} (job : p.Job r) : Turn p r Unit := emit (.request job)

def after {p : Protocol R} {r : R} (ms : Nat) (e : p.Event r) : Turn p r Unit :=
  emit (.after ms e)

/-- Rearm this slot. Any older timer or call using the key becomes spent immediately. -/
def afterKey {p : Protocol R} {self : R} (key ms : Nat) (event : p.Event self) : Turn p self Unit :=
  emit (.afterKey key ms event)

def cancelTimer {p : Protocol R} {self : R} (key : Nat) : Turn p self Unit :=
  emit (.cancelTimer key)

/-- Send a request with a fresh reply capability. First admitted reply or timeout wins. -/
def call {p : Protocol R} {self to : R} (key : Nat) (dst : Pid to)
    (build : CallRef self → p.Event to) (ms : Nat) (onTimeout : p.Event self) : Turn p self Unit :=
  emit (.call key dst build ms onTimeout)

def reply {p : Protocol R} {self to : R} (ref : CallRef to) (event : p.Event to) : Turn p self Unit :=
  emit (.reply ref event)

def run {p : Protocol R} {r : R} (turn : Turn p r Unit) (s : p.State r) :
    p.State r × List (Command p r) :=
  let ((_, s'), cmds) := turn s #[]
  (s', cmds.toList)
end Turn

def Behavior.on {p : Protocol R} {r : R} (init : p.State r)
    (handle : p.Event r → Turn p r Unit) : Behavior p r :=
  ⟨init, fun s e => Turn.run (handle e) s⟩

/-- A certificate for a committed state. Lean erases this field from native code. -/
inductive LocalReachable {p : Protocol R} {r : R} (b : Behavior p r) : p.State r → Prop
  | initial : LocalReachable b b.init
  | turn {s} (prev : LocalReachable b s) (e : p.Event r) : LocalReachable b (b.step s e).1

theorem LocalReachable.invariant {p : Protocol R} {r : R} {b : Behavior p r}
    {I : p.State r → Prop} (init : I b.init)
    (step : ∀ s e, I s → I (b.step s e).1) {s} (h : LocalReachable b s) : I s := by
  induction h with
  | initial => exact init
  | turn _ e ih => exact step _ e ih
end RollCall
