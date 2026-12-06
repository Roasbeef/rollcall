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
  let site := "match w.inspect t.owner with\n  | none => (w, .stale)"
  let changed ← replaceOnce (← IO.FS.readFile world) site
    ("match w.inspect t.owner with\n  | none => " ++ m.staleBranch)
  IO.FS.writeFile world changed
  discard <| lake dir #["build", "RollCall.Proofs"] (some "error: RollCall/Proofs.lean:")

  -- Compile the executable semantics independently of the deliberately rejected proof.
  let exports := dir / "RollCall.lean"
  IO.FS.writeFile exports (← replaceOnce (← IO.FS.readFile exports) "import RollCall.Proofs\n" "")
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
