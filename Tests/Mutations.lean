import Lake.Util.IO
import Tests.Project

open System

private structure Mutation where
  name : String
  staleBranch : String
  violation : String

private def mutants : List Mutation := [
  ⟨"route-by-name",
    "match w.lookup r with\n    | some current => w.send current e\n    | none => (w, .stale)",
    "old completion admitted"⟩,
  ⟨"cleanup-by-serial",
    "match w.cells.get? r with\n    | some c => (put w { c with pending := c.pending.erase t.serial }, .stale)\n    | none => (w, .stale)",
    "stale cleanup changed replacement"⟩]

/-- Drain both pipes while the command runs. A timed-out Lake build can own compiler children. -/
private def lake (dir : FilePath) (args : Array String) (expectedError : Option String := none) :
    IO String := do
  let child ← IO.Process.spawn {
    cmd := "lake", args, cwd := dir, stdin := .null,
    stdout := .piped, stderr := .piped, setsid := true}
  let out ← IO.asTask (prio := .dedicated) child.stdout.readToEnd
  let err ← IO.asTask (prio := .dedicated) child.stderr.readToEnd
  let deadline := (← IO.monoMsNow) + 180000
  let mut code := 0
  repeat
    if let some status ← child.tryWait then
      code := status
      break
    if (← IO.monoMsNow) ≥ deadline then
      child.kill
      discard child.wait
      throw <| IO.userError s!"lake {args} timed out in {dir}"
    IO.sleep 50
  let log := (← IO.ofExcept (← IO.wait out)) ++ (← IO.ofExcept (← IO.wait err))
  let ok := match expectedError with
    | none => code == 0
    | some reason => code != 0 && log.contains reason
  unless ok do throw <| IO.userError s!"unexpected result from lake {args} (exit {code})\n{log}"
  return log.trimAsciiEnd.toString

private def replaceOnce (source original replacement : String) : IO String := do
  let [before, after] := source.splitOn original
    | throw <| IO.userError s!"expected one mutation site for {original}"
  return before ++ replacement ++ after

private def check (root tmp : FilePath) (m : Mutation) : IO Unit := do
  let dir := tmp / m.name
  IO.FS.createDir dir
  for name in ["RollCall", "Examples"] do
    Lake.copyDirAll (root / name) (dir / name)
  for name in ["lakefile.toml", "lake-manifest.json", "lean-toolchain", "RollCall.lean"] do
    Lake.copyFile (root / name) (dir / name)
  let world := dir / "RollCall" / "World.lean"
  -- Keep independent transport proofs available while compiling the broken transition.
  -- The law and the executable trace both call the same modified copy of World.complete.
  let model ← IO.FS.readFile world
  let [_, body] := model.splitOn "def complete (" | throw <| IO.userError "missing World.complete"
  let definition := "def complete (" ++ (body.splitOn "\n\n").head!
  let site := "match w.inspect t.owner with\n  | none => (w, .stale)"
  let changed ← replaceOnce definition site
    ("match w.inspect t.owner with\n  | none => " ++ m.staleBranch)
  let candidate ← replaceOnce changed "def complete (" "def candidateComplete ("
  IO.FS.writeFile world (← replaceOnce model definition (definition ++ "\n\n" ++ candidate))

  let proofs ← IO.FS.readFile (dir / "RollCall" / "Proofs.lean")
  let [_, afterName] := proofs.splitOn "theorem stale_complete " | throw <| IO.userError "missing stale_complete"
  let law := "theorem checkCandidate " ++ (afterName.splitOn "\n\n").head!
  let header := "import RollCall.World\nnamespace RollCall.World\n" ++
    "variable {R : Type} [BEq R] [Hashable R] [LawfulBEq R] [LawfulHashable R]\n" ++
    "variable {p : Protocol R} {prog : Program p} {w : World prog} {r : R}\n"
  discard <| lake dir #["build", "RollCall.World"]
  let testLaw := dir / "WitnessProof.lean"
  IO.FS.writeFile testLaw (header ++ law ++ "\nend RollCall.World\n")
  discard <| lake dir #["env", "lean", "WitnessProof.lean"]
  IO.FS.writeFile testLaw (header ++ law.replace "complete" "candidateComplete" ++ "\nend RollCall.World\n")
  discard <| lake dir #["env", "lean", "WitnessProof.lean"] (some "unsolved goals")

  let driver := dir / "RollCall" / "Simulation.lean"
  IO.FS.writeFile driver (← replaceOnce (← IO.FS.readFile driver) "s.world.complete ticket event"
    "s.world.candidateComplete ticket event")
  discard <| lake dir #["build", "Examples.TraceCLI"]
  IO.FS.writeFile (dir / "Witness.lean") "import Examples.TraceCLI\ndef main := Examples.TraceCLI.run\n"
  let witness := #["env", "lean", "--run", "Witness.lean"]
  let trace := (tmp / (m.name ++ ".json")).toString
  let result ← lake dir (witness ++ #["minimize", (tmp / "reconnect.json").toString, trace])
  unless result.contains m.violation do throw <| IO.userError s!"wrong minimized failure: {result}"
  discard <| lake dir (witness ++ #["replay", trace]) (some m.violation)
  let clean ← lake root #["exe", "demo", "replay", trace]
  IO.println s!"{m.name}: theorem rejected; {result}; clean {clean.splitOn "\n" |>.getLast!}"

def main : IO Unit := do
  let root ← Tests.projectRoot
  IO.FS.withTempDir fun tmp => do
    discard <| lake root #["exe", "demo", "record-reconnect", (tmp / "reconnect.json").toString]
    for m in mutants do check root tmp m
