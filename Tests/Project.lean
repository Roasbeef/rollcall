import Init.System.IO

namespace Tests

/-- Locate the source checkout containing the Lake-built test executable. -/
def projectRoot : IO System.FilePath := do
  let mut dir ← IO.FS.realPath (← IO.appPath)
  while let some parent := dir.parent do
    if parent == dir then break
    if ← (parent / "RollCall" / "World.lean").pathExists then return parent
    dir := parent
  throw <| IO.userError "run this check with Lake from the Roll Call checkout"
end Tests
