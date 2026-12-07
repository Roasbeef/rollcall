import RollCall.World

namespace RollCall

/-- Inputs at the serialized scheduler boundary. External results carry their captured address. -/
inductive Input {R : Type} (p : Protocol R) where
  | startForest (specs : List (ChildSpec R))
  | crashAt {r : R} (pid : Pid r) (now : Nat)
  | spawn (r : R) (supervised : Bool)
  | send {r : R} (pid : Pid r) (event : p.Event r)
  | complete {r : R} (ticket : Ticket r) (event : p.Event r)
  | cancelTimer {r : R} (ticket : Ticket r)
  | finishJob {r : R} (ticket : Ticket r) (event : p.Event r)
  | abandonJob {r : R} (ticket : Ticket r)
  | monitor {r : R} (pid : Pid r) (watcher : Nat)
  | stop {r : R} (pid : Pid r)
  | crash {r : R} (pid : Pid r)
  | dispatch
  | emitTurn
  | deliver (source destination : Address R)

/-- Compact witnesses for admission order, lifecycle and actual dispatch identity. -/
inductive Receipt (R : Type) where
  | binding (generation : Option Nat)
  | admission (result : Delivery)
  | timerCancellation (result : TimerCancel)
  | registration (ok : Bool)
  | abandonment (retired : Bool)
  | stopped
  | delivered (result : Option Delivery)
  | turn (actor : Option (R × Nat))
  | turnRejected (actor : R) (generation commandLimit : Nat)
  deriving BEq, Repr

structure Frame {R : Type} (p : Protocol R) where
  input : Input p
  receipt : Receipt R

namespace Input
variable {R : Type} {p : Protocol R}

abbrev Reply : Input p → Type
  | .startForest .. => Bool
  | .crashAt (r := r) .. => Option (Pid r)
  | .spawn r _ => Option (Pid r)
  | .send .. | .complete .. | .finishJob .. => Delivery
  | .cancelTimer .. => TimerCancel
  | .monitor .. => Bool
  | .abandonJob .. => Bool
  | .stop .. | .dispatch | .emitTurn => Unit
  | .deliver .. => Option Delivery
  | .crash (r := r) _ => Option (Pid r)

variable [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R] {prog : Program p}

def apply (w : World prog) (i : Input p) : World prog × i.Reply × List (Output p) :=
  match i with
  | .startForest specs =>
    let (next, ok) := w.startForest specs
    (next, ok, [])
  | .crashAt (r := r) pid now =>
    let (next, outputs) := w.crashAt pid now
    (next, if (w.inspect pid).isSome then next.lookup r else none, outputs)
  | .spawn r supervised =>
    let (next, pid) := w.spawn r supervised
    (next, pid, [])
  | .send pid e =>
    let (next, d) := w.send pid e
    (next, d, [])
  | .complete ticket e =>
    let (next, d) := w.complete ticket e
    (next, d, [])
  | .cancelTimer ticket =>
    let (next, d) := w.cancelTimer ticket
    (next, d, [])
  | .finishJob ticket e =>
    let (next, d) := w.finishJob ticket e
    (next, d, [])
  | .abandonJob ticket =>
    let (next, retired) := w.abandonJob ticket
    (next, retired, [])
  | .monitor pid key =>
    let (next, ok) := w.monitor pid key
    (next, ok, [])
  | .stop pid =>
    let (next, outputs) := w.stop pid
    (next, (), outputs)
  | .crash (r := r) pid =>
    let (next, outputs) := w.crash pid
    (next, if (w.inspect pid).isSome then next.lookup r else none, outputs)
  | .dispatch =>
    let (next, outputs) := w.dispatch
    (next, (), outputs)
  | .emitTurn =>
    let (next, outputs) := w.emitTurn
    (next, (), outputs)
  | .deliver source destination => w.deliver source destination

def receipt (i : Input p) (value : i.Reply) (outputs : List (Output p)) : Receipt R :=
  match i with
  | .startForest .. => .registration value
  | .spawn .. | .crash .. | .crashAt .. => .binding (value.map Pid.generation)
  | .send .. | .complete .. | .finishJob .. => .admission value
  | .cancelTimer .. => .timerCancellation value
  | .monitor .. => .registration value
  | .abandonJob .. => .abandonment value
  | .stop .. => .stopped
  | .deliver .. => .delivered value
  | .dispatch | .emitTurn =>
    match outputs with
    | .dispatched r pid _ :: _ => .turn (some (r, pid.generation))
    | .turnRejected r pid _ limit :: _ => .turnRejected r pid.generation limit
    | _ => .turn none
end Input

/-- Replay a native recording, checking every receipt. Supply the original scope and capacities.
Timer firings enter as completions. Wall-clock latency is outside this check. -/
def replayFrames {R : Type} [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R]
    {p : Protocol R} {prog : Program p} (initial : World prog) (frames : Array (Frame p)) :
    Except String (World prog × Array (Output p)) := do
  let mut w := initial
  let mut outs := #[]
  for h : index in [:frames.size] do
    let frame := frames[index]
    if frame.input matches .dispatch | .emitTurn then
      if w.ready.isEmpty then throw s!"frame {index}: no ready token"
    let (next, value, outputs) := frame.input.apply w
    let actual := frame.input.receipt value outputs
    if actual matches .delivered none then throw s!"frame {index}: no in-flight envelope"
    unless actual == frame.receipt do
      throw s!"frame {index}: scheduler receipt differs"
    w := next
    outs := outs ++ outputs.toArray
  return (w, outs)
end RollCall
