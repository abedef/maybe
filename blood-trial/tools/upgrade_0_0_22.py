#!/usr/bin/env python3
"""Bring a branch written for Blood 0.0.19 up to 0.0.22. Run it after merging, with 0.0.22 on PATH:

    python3 blood-trial/tools/upgrade_0_0_22.py

It rewrites package.lock (`blood pkg update`), then lets the compiler say where a SQLite layer lacks
the clock it now needs, and adds one in the same `provide`: the fixed clock for a database in memory,
the real one for a file. It changes nothing the compiler did not name and prints what is left for a
person. Running it again is harmless. See notes/upgrade-0.0.19-to-0.0.22.md.
"""
import os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MISSING = re.compile(r"rejected missing_provider: layer `(sql\.sqlite\.\w+)` needs `std\.sys\.Clock`.*? at (\S+\.blood):(\d+):\d+")


def blood(*args):
    r = subprocess.run(["blood", *args], cwd=ROOT, capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr


def add_clocks(output):
    """Edits the lines the compiler named; answers how many changed."""
    done = 0
    for layer, name, line in sorted(set(MISSING.findall(output))):
        path = os.path.join(ROOT, name)
        lines = open(path, encoding="utf-8").read().split("\n")
        i = int(line) - 1
        clock = "std.sys.Clock.Live" if layer.endswith(".Open") else "std.sys.Clock.Fixed"
        new = lines[i].replace("provide { ", "provide { " + clock + ", ", 1)
        if new == lines[i] or "std.sys.Clock" in lines[i]:
            print(f"  by hand: {name}:{line} ({layer})")
            continue
        lines[i] = new
        open(path, "w", encoding="utf-8").write("\n".join(lines))
        print(f"  {clock} added at {name}:{line}")
        done += 1
    return done


def main():
    version = blood("--version")[1].split()[1]
    pinned = open(os.path.join(ROOT, ".blood-version")).read().strip()
    if version != pinned:
        sys.exit(f"upgrade: blood {version} is on PATH, .blood-version says {pinned}")
    code, out = blood("pkg", "update")
    print(out.strip().split("\n")[0])
    if code != 0:
        sys.exit(out)
    while True:
        code, out = blood("check")
        if code == 0 or add_clocks(out) == 0:
            break
    if code == 0:
        print("blood check: ok. Now run ci.sh: tests that read a closed ledger's -wal file must change by hand.")
        return
    print("blood check still refuses the following. A function that opens the database itself needs")
    print("`std.sys.Clock` in its `needs` row (reported as service_wiring):")
    for l in out.split("\n"):
        if "rejected" in l or "unsupported" in l:
            at = re.search(r"\S+\.blood:\d+", l)
            print(f"  {at.group() if at else '?'}: {l[:160]}")
    sys.exit(1)


if __name__ == "__main__":
    main()
