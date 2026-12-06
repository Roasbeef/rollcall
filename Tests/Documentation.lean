import Tests.Project

namespace Tests.Documentation
open System

private def checkedExcerpt (root page : FilePath) (ref : String) (lines : List String) : IO Unit := do
  let [path, anchor] := ref.splitOn "#" | throw <| IO.userError s!"{page}: malformed source {ref}"
  let source ← IO.FS.readFile (root / path)
  let [_, rest] := source.splitOn s!"-- ANCHOR: {anchor}\n"
    | throw <| IO.userError s!"{page}: expected one start anchor for {ref}"
  let [expected, _] := rest.splitOn s!"-- ANCHOR_END: {anchor}\n"
    | throw <| IO.userError s!"{page}: expected one end anchor for {ref}"
  unless expected.trimAsciiEnd == (String.intercalate "\n" lines).toSlice do
    throw <| IO.userError s!"{page}: excerpt differs from {ref}"

private def checkLinks (dir page : FilePath) (line : String) : IO Unit := do
  for suffix in (line.splitOn "](").drop 1 do
    let some target := (suffix.splitOn ")").head? | continue
    if target.contains ":" || target.contains " " then continue
    let path := (target.takeWhile (· != '#')).toString
    if !path.isEmpty && !(← (dir / path).pathExists) then
      throw <| IO.userError s!"{page}: missing link {target}"

private def checkPage (root dir page : FilePath) : IO Nat := do
  let mut lines := (← IO.FS.readFile page).splitOn "\n"
  let mut excerpts := 0
  while let line :: rest := lines do
    lines := rest
    if line.startsWith "<!-- source:" then
      unless line.endsWith " -->" do throw <| IO.userError s!"{page}: malformed source marker"
      let ref := ((line.drop "<!-- source:".length).dropEnd " -->".length).trimAscii.toString
      let "```lean" :: code := lines | throw <| IO.userError s!"{page}: expected Lean block for {ref}"
      let (snippet, tail) := code.span (· != "```")
      if tail.isEmpty then throw <| IO.userError s!"{page}: unterminated excerpt {ref}"
      checkedExcerpt root page ref snippet
      lines := tail.drop 1
      excerpts := excerpts + 1
    else if line.startsWith "```" then
      lines := (rest.dropWhile (· != "```")).drop 1
    else
      checkLinks dir page line
  return excerpts

def check : IO Unit := do
  let root ← Tests.projectRoot
  let mut count := 0
  for folder in ["", "book", "docs", "wiki", "raw", "Examples"] do
    let dir := root / folder
    for entry in ← dir.readDir do
      if entry.path.extension == some "md" then
        count := count + (← checkPage root dir entry.path)
  if count < 4 then throw <| IO.userError "missing checked documentation excerpts"
  IO.println s!"PASS {count} documentation excerpts match compiled Lean sources and local links resolve"
end Tests.Documentation
