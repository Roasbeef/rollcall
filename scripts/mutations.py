#!/usr/bin/env python3
"""Check both proposed stale-delivery bugs in throwaway copies of the actual scheduler."""
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MUTANTS = {
    "route-by-name": (
        "match w.lookup r with\n    | some current => w.send current e\n    | none => (w, .stale)",
        "old completion admitted",
    ),
    "cleanup-by-serial": (
        "match w.cells.get? r with\n    | some current => "
        "(put w { current with pending := current.pending.erase t.serial }, .stale)\n"
        "    | none => (w, .stale)",
        "stale cleanup changed replacement",
    ),
}


def run(cwd, *args, success=True):
    result = subprocess.run(args, cwd=cwd, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, timeout=180)
    if (result.returncode == 0) != success:
        raise RuntimeError(f"{args} exited {result.returncode}\n{result.stdout}")
    return result.stdout


def check(work, name, replacement, reason):
    checkout = work / name
    shutil.copytree(ROOT, checkout, ignore=shutil.ignore_patterns(".git", ".lake", "target"))
    source = checkout / "RollCall/World.lean"
    prelude, body = source.read_text().split("def complete ", 1)
    stale = "| none => (w, .stale)"
    assert body.startswith("(w : World prog)") and stale in body.split("def monitor", 1)[0]
    source.write_text(prelude + "def complete " + body.replace(stale, "| none => " + replacement, 1))
    proof = run(checkout, "lake", "build", "RollCall.Proofs", success=False)
    if "error: RollCall/Proofs.lean:" not in proof:
        raise RuntimeError(f"mutated core did not reach its proof obligation\n{proof}")
    # Compile the executable witness independently of the deliberately broken theorem.
    exports = checkout / "RollCall.lean"
    exports.write_text(exports.read_text().replace("import RollCall.Proofs\n", ""))
    run(checkout, "lake", "build", "Examples.TraceCLI")
    runner = checkout / "Witness.lean"
    runner.write_text("import Examples.TraceCLI\ndef main := Examples.TraceCLI.run\n")
    demo = ["lake", "env", "lean", "--run", str(runner)]
    trace = work / f"{name}.json"
    out = run(checkout, *demo, "minimize", work / "reconnect.json", trace)
    if reason not in out or reason not in run(checkout, *demo, "replay", trace, success=False):
        raise RuntimeError(f"wrong mutation witness\n{out}")
    clean = run(ROOT, ROOT / ".lake/build/bin/demo", "replay", trace)
    print(f"{name}: theorem rejected; {out.strip()}; clean {clean.splitlines()[-1]}", flush=True)


if __name__ == "__main__":
    run(ROOT, "lake", "build", "demo")
    with tempfile.TemporaryDirectory(prefix="rollcall-mutations-") as tmp:
        work = Path(tmp)
        run(ROOT, ROOT / ".lake/build/bin/demo", "record-reconnect", work / "reconnect.json")
        for name, (replacement, reason) in MUTANTS.items():
            check(work, name, replacement, reason)
