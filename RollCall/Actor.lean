import Std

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

inductive Command {R : Type} (p : Protocol R) (self : R) where
  | tell {to : R} (pid : Pid to) (event : p.Event to)
  | ask {to : R} (pid : Pid to) (build : Pid self → p.Event to)
  | request (job : p.Job self)
  | after (ms : Nat) (event : p.Event self)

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

/-- Build the outgoing message with the issuing incarnation as its typed reply address. -/
def ask {p : Protocol R} {self to : R} (dst : Pid to) (build : Pid self → p.Event to) :
    Turn p self Unit := emit (.ask dst build)

def request {p : Protocol R} {r : R} (job : p.Job r) : Turn p r Unit := emit (.request job)

def after {p : Protocol R} {r : R} (ms : Nat) (e : p.Event r) : Turn p r Unit :=
  emit (.after ms e)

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
