#!/usr/bin/env python3
"""Run the native acceptance suite, audit theorem dependencies, and check the tutorial."""
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def run(*args, capture=False):
    return subprocess.run(args, cwd=ROOT, text=True, check=True, timeout=120,
                          stdout=subprocess.PIPE if capture else None).stdout


def check_proofs():
    output = run("lake", "env", "lean", "Tests/Axioms.lean", capture=True)
    expected = set(re.findall(r"^#print axioms (\S+)", (ROOT / "Tests/Axioms.lean").read_text(), re.M))
    checked = set()
    for line in output.splitlines():
        match = re.fullmatch(r"'([^']+)' depends on axioms: \[([^\]]*)\]", line)
        if match:
            theorem, names = match.groups()
            extra = set(filter(None, names.split(", "))) - {"propext", "Classical.choice", "Quot.sound"}
            if extra:
                raise ValueError(f"{theorem} introduces {sorted(extra)}")
            checked.add(theorem)
        elif match := re.fullmatch(r"'([^']+)' does not depend on any axioms", line):
            checked.add(match.group(1))
    if checked != expected or not checked:
        raise ValueError(f"incomplete axiom audit: {expected ^ checked}")
    print(output, end="", flush=True)


def check_docs():
    excerpts = 0
    doc_files = [*ROOT.glob("*.md"), *ROOT.glob("docs/*.md"), *ROOT.glob("book/*.md"),
                 *ROOT.glob("wiki/*.md"), *ROOT.glob("raw/*.md")]
    for page in doc_files:
        text = page.read_text()
        for source, anchor, excerpt in re.findall(
                r"<!-- source: ([^#]+)#(\w+) -->\n```lean\n(.*?)\n```", text, re.S):
            source_text = (ROOT / source).read_text()
            begin, end = f"-- ANCHOR: {anchor}\n", f"-- ANCHOR_END: {anchor}"
            if source_text.count(begin) != 1 or source_text.count(end) != 1:
                raise ValueError(f"{source}: invalid anchor {anchor}")
            if excerpt != source_text.split(begin)[1].split(end)[0].rstrip():
                raise ValueError(f"{page}: stale excerpt from {source}#{anchor}")
            excerpts += 1
        for target in re.findall(r"\[[^\]]*\]\(([^ )]+)\)", text):
            if ":" not in target and not (page.parent / target.split("#")[0]).exists():
                raise ValueError(f"{page}: missing link {target}")
    if excerpts < 4:
        raise ValueError("missing checked tutorial excerpts")
    print(f"PASS {excerpts} tutorial excerpts match compiled source; Markdown targets exist", flush=True)


if __name__ == "__main__":
    run("lake", "build")
    run("lake", "test")
    check_proofs()
    check_docs()
