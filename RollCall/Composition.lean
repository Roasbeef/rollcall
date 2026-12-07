import RollCall.World

namespace RollCall
-- Give each composition a hashable role type for the runtime directory.
deriving instance Hashable for Sum

/-- The sum tag chooses the entire protocol family. Events and jobs retain their original types. -/
abbrev Protocol.sum (left : Protocol L) (right : Protocol R) : Protocol (Sum L R) where
  State | .inl l => left.State l | .inr r => right.State r
  Event | .inl l => left.Event l | .inr r => right.Event r
  Job   | .inl l => left.Job l   | .inr r => right.Job r

namespace Pid

/-- Address the left component inside the same runtime and generation. -/
def inl {l : L} (pid : Pid l) : Pid (Sum.inl (β := R) l) := ⟨pid.generation, pid.scope⟩

/-- Address the right component inside the same runtime and generation. -/
def inr {r : R} (pid : Pid r) : Pid (Sum.inr (α := L) r) := ⟨pid.generation, pid.scope⟩

def ofInl {l : L} (pid : Pid (Sum.inl (β := R) l)) : Pid l := ⟨pid.generation, pid.scope⟩
def ofInr {r : R} (pid : Pid (Sum.inr (α := L) r)) : Pid r := ⟨pid.generation, pid.scope⟩

@[simp] theorem ofInl_inl {l : L} (pid : Pid l) : ofInl (R := R) pid.inl = pid := rfl
@[simp] theorem ofInr_inr {r : R} (pid : Pid r) : ofInr (L := L) pid.inr = pid := rfl

end Pid

-- Only the sum injections use these representation-preserving conversions.
private def reindexPid {source : R} {target : S} (pid : Pid source) : Pid target :=
  ⟨pid.generation, pid.scope⟩

private def reindexCall {source : R} {target : S} (ref : CallRef source) : CallRef target :=
  ⟨⟨reindexPid ref.ticket.owner, ref.ticket.serial⟩⟩

/-- Translate one component's destinations into a larger role space. The enclosing program
supplies the role injection and the corresponding conversions for its event and job families. -/
private def Command.embed {p : Protocol R} {q : Protocol S} (role : R → S)
    (event : (r : R) → p.Event r → q.Event (role r))
    (job : (r : R) → p.Job r → q.Job (role r)) {self : R} :
    Command p self → Command q (role self)
  | .tell (to := dst) pid e => .tell (reindexPid pid) (event dst e)
  | .tellChecked (to := dst) pid e receipt =>
      .tellChecked (reindexPid pid) (event dst e) (event self ∘ receipt)
  | .monitor (target := target) pid key onDown =>
      .monitor (target := role target) (reindexPid pid) key fun down =>
        event self (onDown ⟨reindexPid down.pid, down.reason⟩)
  | .ask (to := dst) pid build => .ask (reindexPid pid) fun sender =>
      event dst (build (reindexPid sender))
  | .request work => .request (job self work)
  | .after ms e => .after ms (event self e)
  | .afterKey key ms e => .afterKey key ms (event self e)
  | .cancelTimer key => .cancelTimer key
  | .call (to := dst) key pid build ms timeout =>
      .call key (reindexPid pid) (fun ref => event dst (build (reindexCall ref)))
        ms (event self timeout)
  | .reply (to := dst) ref e => .reply (reindexCall ref) (event dst e)

namespace Program

/-- Run the original handler, then embed its commands in order. A reply builder receives
the original component's PID for the issuing incarnation. -/
def compose {p : Protocol L} {q : Protocol R} (left : Program p) (right : Program q) :
    Program (p.sum q)
  | .inl l => {
      init := (left l).init
      step := fun s e =>
        let (state, commands) := (left l).step s e
        (state, commands.map (Command.embed Sum.inl (fun _ => id) (fun _ => id))) }
  | .inr r => {
      init := (right r).init
      step := fun s e =>
        let (state, commands) := (right r).step s e
        (state, commands.map (Command.embed Sum.inr (fun _ => id) (fun _ => id))) }

variable {p : Protocol L} {q : Protocol R} (left : Program p) (right : Program q)

/-- Project the history of a composed left cell back to a history of the original handler. -/
theorem reachable_left {l : L} {s : p.State l}
    (reachable : LocalReachable ((compose left right) (.inl l)) s) :
    LocalReachable (left l) s :=
  LocalReachable.invariant (b := compose left right (.inl l))
    (I := fun state => @LocalReachable L p l (left l) state)
    .initial (fun _ e h => .turn h e) reachable

theorem reachable_right {r : R} {s : q.State r}
    (reachable : LocalReachable ((compose left right) (.inr r)) s) :
    LocalReachable (right r) s :=
  LocalReachable.invariant (b := compose left right (.inr r))
    (I := fun state => @LocalReachable R q r (right r) state)
    .initial (fun _ e h => .turn h e) reachable

/-- Reuse an established component invariant on every committed cell of that component. -/
theorem frame_left {l : L} {I : p.State l → Prop}
    (verified : ∀ {s}, LocalReachable (left l) s → I s)
    (c : Cell (compose left right) (.inl l)) : I c.state :=
  verified (reachable_left left right c.reachable)

theorem frame_right {r : R} {I : q.State r → Prop}
    (verified : ∀ {s}, LocalReachable (right r) s → I s)
    (c : Cell (compose left right) (.inr r)) : I c.state :=
  verified (reachable_right left right c.reachable)

end Program
end RollCall
