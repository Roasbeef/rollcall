import Std

namespace RollCall

inductive RestartStrategy where
  | oneForOne | oneForAll | restForOne
  deriving Repr, DecidableEq

/-- Permit at most maxRestarts restart decisions in a rolling window, in milliseconds. -/
structure RestartBudget where
  maxRestarts : Nat
  windowMs : Nat
  deriving Repr, DecidableEq

def RestartBudget.reserve (b : RestartBudget) (now : Nat) (history : List Nat) : Option (List Nat) :=
  let recent := history.filter fun t => now < t + b.windowMs
  if recent.length < b.maxRestarts then some (now :: recent) else none

theorem RestartBudget.within_limit {b : RestartBudget} {now : Nat} {history accepted : List Nat}
    (h : b.reserve now history = some accepted) : accepted.length ≤ b.maxRestarts := by
  simp only [reserve] at h
  split at h
  · cases h; simp; omega
  · contradiction

/-- When enough admitted decisions are still inside the window, the next request is denied. -/
theorem RestartBudget.exhausted_by_burst (b : RestartBudget) (now : Nat) (history : List Nat)
    (full : b.maxRestarts ≤ history.length)
    (recent : ∀ t ∈ history, now < t + b.windowMs) : b.reserve now history = none := by
  have all : history.filter (fun t => decide (now < t + b.windowMs)) = history :=
    List.filter_eq_self.mpr (fun t ht => decide_eq_true (recent t ht))
  simp [reserve, all, Nat.not_lt.mpr full]

structure RestartPolicy where
  strategy : RestartStrategy
  budget : RestartBudget
  deriving Repr, DecidableEq

/-- List the forest in depth-first start order. Roots and parents must be supervisors. -/
structure ChildSpec (R : Type) where
  role : R
  parent : Option R
  policy : Option RestartPolicy := none
  deriving Repr, DecidableEq

namespace Supervision
structure Member (R : Type) extends ChildSpec R where
  ancestors : List R

structure Forest (R : Type) [BEq R] [Hashable R] where
  members : List (Member R) := []
  history : Std.HashMap R (List Nat) := ∅
  clock : Nat := 0

variable {R : Type} [BEq R] [Hashable R]

/-- An open path of supervisors makes cycles, missing parents and non-contiguous subtrees
invalid. All names are checked before any actor is installed. -/
def validate (specs : List (ChildSpec R)) : Option (Forest R) := Id.run do
  if specs.isEmpty then return none
  let mut seen : Std.HashSet R := ∅
  let mut path : List R := []
  let mut members := []
  for spec in specs do
    if seen.contains spec.role then return none
    seen := seen.insert spec.role
    if spec.policy.any (fun policy => policy.budget.windowMs == 0) then return none
    let parents := match spec.parent with
      | none => []
      | some parent => path.dropWhile (fun r => r != parent)
    if spec.parent.isSome && parents.isEmpty then return none
    if spec.parent.isNone && spec.policy.isNone then return none
    members := { toChildSpec := spec, ancestors := parents } :: members
    path := if spec.policy.isSome then spec.role :: parents else parents
  return some { members := members.reverse }

def Forest.member? (f : Forest R) (role : R) : Option (Member R) :=
  f.members.find? fun m => m.role == role

def Forest.subtree (f : Forest R) (role : R) : List R :=
  (f.members.filter (fun m => m.role == role || m.ancestors.contains role)).map (·.role)

/-- Ordered roots affected by one restart decision. -/
def affected [BEq α] (strategy : RestartStrategy) (failed : α) (siblings : List α) : List α :=
  match strategy with
  | .oneForOne => [failed]
  | .oneForAll => siblings
  | .restForOne => siblings.dropWhile (· != failed)

theorem restForOne_suffix [BEq α] (failed : α) (siblings : List α) :
    (siblings.takeWhile (· != failed)) ++ affected .restForOne failed siblings = siblings :=
  List.takeWhile_append_dropWhile ..

structure Recovery (R : Type) where
  /-- Depth-first startup order. Termination uses the reverse order. -/
  roles : List R
  restart : Bool

/-- Compute a single atomic failure decision. A denied budget escalates to the parent's
own supervisor. Exhausting a root's budget leaves its subtree retired. -/
def Forest.recover (f : Forest R) (atMs : Nat) (failed : Member R) : Forest R × Recovery R :=
  let now := max f.clock atMs
  let rec ascend (child : R) : List R → Forest R × Recovery R
    | [] => ({ f with clock := now }, ⟨f.subtree child, false⟩)
    | parent :: rest => Id.run do
      let some policy := (f.member? parent).bind (·.policy) | return ascend parent rest
      let some history := policy.budget.reserve now (f.history[parent]?.getD [])
        | return ascend parent rest
      let siblings := (f.members.filter (·.parent == some parent)).map (·.role)
      let roots := affected policy.strategy child siblings
      let roles := (f.members.filter (fun m =>
        roots.contains m.role || m.ancestors.any (fun a => roots.contains a))).map (·.role)
      return ({ f with clock := now, history := f.history.insert parent history }, ⟨roles, true⟩)
  let (next, decision) := ascend failed.role failed.ancestors
  ({ next with history := decision.roles.foldl (·.erase ·) next.history }, decision)

/-- A direct child exhausts its root supervisor: the actual planner selects the full root subtree. -/
theorem Forest.root_budget_exhausts (f : Forest R) (now : Nat) (failed root : Member R)
    (direct : failed.ancestors = [root.role]) (registered : f.member? root.role = some root)
    (policy : root.policy = some rule)
    (denied : rule.budget.reserve (max f.clock now) (f.history[root.role]?.getD []) = none) :
    (f.recover now failed).2.restart = false ∧ (f.recover now failed).2.roles = f.subtree root.role := by
  simp [recover, recover.ascend, direct, registered, policy, denied]

end Supervision
end RollCall
