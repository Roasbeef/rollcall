import RollCall.Runtime

/-!
# Stop a scan between pages

Run `lake exe demo cancellation`. A session asks a worker to count the bytes
in a paginated report. The session closes while a page read is in progress.
See how many pages the worker requests before it returns.
-/

namespace Examples.Cancellation
open RollCall

inductive Event where
  | scan (report : Nat)
  | counted (report bytes : Nat)
  | failed (report : Nat)
  | refused (reports : List Nat)

abbrev protocol : Protocol Nat where
  State _ := Nat
  Event _ := Event
  Job _ := Nat  -- Report number. Each session owns its own running total.

def sessions : Program protocol := fun _ => Behavior.on 0 fun
  | .scan report => Turn.request report
  | .counted _ bytes => modify (· + bytes)
  | .failed _ | .refused _ => pure ()  -- An unfinished scan contributes no bytes.

/-!
A paginated reader returns a chunk or `none` at the end of a report.
Checking before each read gives the worker a point at which it can stop
without asking for another page. A blocking read already underway has to return.
-/

-- ANCHOR: scan-pages
def countPages (cancel : JobCancellation) (readPage : Nat → IO (Option ByteArray)) :
    IO Nat := do
  let mut page := 0
  let mut bytes := 0
  repeat
    cancel.checkpoint  -- Throws when the issuing session has retired.
    let some data ← readPage page | return bytes
    bytes := bytes + data.size
    page := page + 1
  return bytes
-- ANCHOR_END: scan-pages

def run : IO String := do
  let reading ← IO.Promise.new
  let finishRead ← IO.Promise.new
  let pages ← IO.mkRef (#[] : Array Nat)
  let service ← Service.startCancellable sessions
    (run := fun _ report cancel => do
      let size ← countPages cancel fun page => do
        pages.modify (·.push page)
        if page == 0 then
          -- Hold this read open so the caller can retire the session mid-read.
          reading.resolve ()
          discard <| IO.wait finishRead.result?
          return some (ByteArray.mk #[1, 2, 3])
        return none
      return .counted report size)
    (onError := fun _ report _ => .failed report)
    (workers := 1) (admission := .bounded 1 fun _ reports => .refused reports)
  try
    let some pid ← service.runtime.spawn 0 | throw (IO.userError "session already exists")
    let .admitted ← service.runtime.send pid (.scan 7) | throw (IO.userError "scan refused")
    discard <| IO.wait reading.result?
    service.runtime.stop pid  -- The acknowledgement includes signalling this worker.
  finally
    finishRead.resolve ()  -- Let the in-progress read finish and the worker check its token.
    service.close          -- Join the worker before reading the list of pages it actually opened.
  let visited ← pages.get
  unless visited == #[0] do throw (IO.userError s!"read after cancellation: {visited}")
  return s!"Session retired during page 0. Pages opened: {visited}"
end Examples.Cancellation
