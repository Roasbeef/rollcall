import RollCall.World
import Lean.Data.Json

namespace RollCall

/-- Work accepted by the environment. Its owner may retire while the adapter holds it. -/
structure Held {R : Type} (p : Protocol R) where
  role : R
  ticket : Ticket role
  job : p.Job role

structure VirtualTimer {R : Type} (p : Protocol R) where
  role : R
  ticket : Ticket role
  due : Nat
  event : p.Event role

structure Simulation {R : Type} [BEq R] [Hashable R] {p : Protocol R} (prog : Program p) where
  world : World prog := {}
  now : Nat := 0
  jobs : List (Held p) := []
  timers : List (VirtualTimer p) := []

namespace Simulation
variable {R : Type} [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R]
variable {p : Protocol R} {prog : Program p}

def dispatch (s : Simulation prog) : Simulation prog × List (Output p) := Id.run do
  let (world, outputs) := s.world.dispatch
  let mut next := { s with world }
  for o in outputs do
    match o with
    | .job r t work => next := { next with jobs := next.jobs ++ [⟨r, t, work⟩] }
    | .timer r t ms e => next := { next with timers := next.timers ++ [⟨r, t, s.now + ms, e⟩] }
    | _ => pure ()
  return (next, outputs)

/-- Release a held adapter result. A full mailbox leaves the environment holding the result. -/
def release (s : Simulation prog) {r : R} (ticket : Ticket r) (event : p.Event r) :
    Except String (Simulation prog × Delivery) := do
  let matchesTicket := fun (j : Held p) => j.role == r &&
    j.ticket.owner.scope == ticket.owner.scope && j.ticket.owner.generation == ticket.owner.generation && j.ticket.serial == ticket.serial
  unless s.jobs.any matchesTicket do throw "ticket is not held by the adapter"
  let (world, d) := s.world.complete ticket event
  let jobs := if d == .full then s.jobs else s.jobs.filter (fun j => !matchesTicket j)
  return ({ s with world, jobs }, d)

def advance (s : Simulation prog) (ms : Nat) : Simulation prog := { s with now := s.now + ms }

/-- Choose a recorded timer by index. Simultaneous timers can be explored in either order. -/
def fire (s : Simulation prog) (index : Nat) : Except String (Simulation prog × Delivery) := do
  let some timer := s.timers[index]? | throw "timer is absent"
  unless timer.due ≤ s.now do throw "timer is not due"
  let (world, d) := s.world.complete timer.ticket timer.event
  let timers := if d == .full then s.timers else s.timers.eraseIdx index
  return ({ s with world, timers }, d)
end Simulation

/-- Replay uses the actual choices and inputs. It reports the first disabled step. -/
def replay (initial : S) (apply : S → A → Except String S) (history : List A) : Except String S :=
  go 0 initial history
where
  go index s
    | [] => .ok s
    | a :: rest => match apply s a with
      | .error reason => .error s!"step {index}: {reason}"
      | .ok next => go (index + 1) next rest

structure Exploration (A : Type) where
  history : List A
  failure : Option String := none

/-- Seeded exploration records the failing input too, so newly discovered failures can be replayed. -/
def generate (initial : S) (enabled : S → List A) (apply : S → A → Except String S)
    (seed fuel : Nat) : Exploration A := go initial (mkStdGen seed) [] fuel
where
  go s gen rev
    | 0 => ⟨rev.reverse, none⟩
    | n + 1 => Id.run do
      let choices := enabled s
      if choices.isEmpty then return ⟨rev.reverse, none⟩
      let (i, gen') := randNat gen 0 (choices.length - 1)
      let some a := choices[i]? | return ⟨rev.reverse, some "generator index out of range"⟩
      match apply s a with
      | .ok next => return go next gen' (a :: rev) n
      | .error reason => return ⟨(a :: rev).reverse, some reason⟩

/-- Delete individual steps while the supplied replay oracle reaches the same failure. -/
def shrink (history : List A) (fails : List A → Bool) : List A := go history history.length
where
  go xs
    | 0 => xs
    | fuel + 1 =>
      let candidates := (List.range xs.length).findSome? fun i =>
        let shorter := xs.eraseIdx i
        if fails shorter then some shorter else none
      match candidates with
      | none => xs
      | some shorter => go shorter fuel

def encodeTrace [Lean.ToJson A] (history : List A) : String :=
  (Lean.toJson history).compress

def decodeTrace [Lean.FromJson A] (data : String) : Except String (List A) :=
  Lean.Json.parse data >>= Lean.fromJson?
end RollCall
