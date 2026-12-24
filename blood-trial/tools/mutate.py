#!/usr/bin/env python3
"""Fault injection for the Blood workspace: does a test fail when one line is wrong?

Usage (normally through `bin/dx mutate`):
    mutate.py FAULTS.json [-j N] [--keep] [--run CMD] [-- blood test arguments]

FAULTS.json is a list of objects:
    {"file": "ledger/book.blood", "find": "a < b", "replace": "a <= b", "note": "optional"}
`file` is relative to blood-trial/. `find` must occur exactly once in it.

Every fault is applied in its own fresh copy of the workspace, made for this run under a new
temporary folder. Nothing is ever edited in place and no folder is shared, so any number of runs,
by anyone, can go at once without seeing each other's faults. The checkout itself is never touched.

A fault is "caught" when `blood test` fails in its copy, "survived" when the tests still pass.
With `--run CMD`, CMD is run by `sh -c` in the copy instead of `blood test`, for faults that only
another check can see: `--run 'WEB_SMOKE=require web/smoke.sh'` tries faults in `web/page/*.js`.
The exit status is 0 when every fault was caught, 1 when any survived, 2 on a usage error or when
the unchanged workspace does not pass.
"""
import argparse, concurrent.futures, json, os, platform, shutil, subprocess, sys, tempfile

WORKSPACE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def copy_workspace(dest):
    # APFS clones are instant and take no space; elsewhere this is a plain copy.
    flags = "-cR" if platform.system() == "Darwin" else "-R"
    r = subprocess.run(["cp", flags, WORKSPACE + "/.", dest], capture_output=True, text=True)
    if r.returncode != 0 and flags == "-cR":
        shutil.rmtree(dest, ignore_errors=True)
        os.makedirs(dest)
        r = subprocess.run(["cp", "-R", WORKSPACE + "/.", dest], capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(f"mutate: could not copy the workspace: {r.stderr.strip()}")


RUN = None


def run_tests(folder, test_args, timeout):
    env = dict(os.environ, BLOOD_NO_VERDICT_CACHE="1")
    try:
        r = subprocess.run(["sh", "-c", RUN] if RUN else ["blood", "test", *test_args], cwd=folder, env=env,
                           capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return False, "timed out"
    lines = [l for l in (r.stdout + r.stderr).splitlines() if "picked=" in l or l.strip().startswith("FAIL") or "error" in l or "smoke test:" in l]
    return r.returncode == 0, (lines[-1] if lines else f"exit {r.returncode}")


def one(i, fault, run_dir, test_args, timeout):
    folder = os.path.join(run_dir, f"fault-{i:03d}")
    os.makedirs(folder)
    copy_workspace(folder)
    path = os.path.join(folder, fault["file"])
    text = open(path).read()
    open(path, "w").write(text.replace(fault["find"], fault["replace"], 1))
    passed, last = run_tests(folder, test_args, timeout)
    return i, passed, last, folder


def main():
    argv = sys.argv[1:]
    test_args = []
    if "--" in argv:
        k = argv.index("--")
        argv, test_args = argv[:k], argv[k + 1:]
    p = argparse.ArgumentParser(prog="bin/dx mutate")
    p.add_argument("faults")
    p.add_argument("-j", type=int, default=2, help="faults to try at once (default 2)")
    p.add_argument("--keep", action="store_true", help="keep the copies of surviving faults")
    p.add_argument("--timeout", type=int, default=1200, help="seconds per test run")
    p.add_argument("--run", metavar="CMD", help="a shell command to run in each copy instead of `blood test`")
    a = p.parse_args(argv)
    global RUN
    RUN = a.run
    if RUN and test_args:
        sys.exit("mutate: --run takes no `blood test` arguments")

    faults = json.load(open(a.faults))
    for i, f in enumerate(faults, 1):
        path = os.path.join(WORKSPACE, f["file"])
        if not os.path.isfile(path):
            sys.exit(f"mutate: fault {i}: no file {f['file']}")
        n = open(path).read().count(f["find"])
        if n != 1:
            print(f"mutate: fault {i}: `find` occurs {n} times in {f['file']}, it must occur once", file=sys.stderr)
            sys.exit(2)
        if f["find"] == f["replace"]:
            sys.exit(f"mutate: fault {i} changes nothing")

    run_dir = tempfile.mkdtemp(prefix="blood-mutate-")
    print(f"mutate: {len(faults)} faults, each in its own copy under {run_dir}", flush=True)
    base = os.path.join(run_dir, "unchanged")
    os.makedirs(base)
    copy_workspace(base)
    ok, last = run_tests(base, test_args, a.timeout)
    shutil.rmtree(base, ignore_errors=True)
    if not ok:
        print(f"mutate: the unchanged workspace does not pass ({last}); fix that first", file=sys.stderr)
        sys.exit(2)
    print(f"unchanged: passes ({last})", flush=True)

    survived = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, a.j)) as pool:
        jobs = [pool.submit(one, i, f, run_dir, test_args, a.timeout) for i, f in enumerate(faults, 1)]
        for job in concurrent.futures.as_completed(jobs):
            i, passed, last, folder = job.result()
            f = faults[i - 1]
            what = f.get("note") or f"{f['find']!r} -> {f['replace']!r}"
            print(f"{'SURVIVED' if passed else 'caught  '} {i:3d} {f['file']}: {what}  [{last}]", flush=True)
            if passed:
                survived.append(i)
            if not (passed and a.keep):
                shutil.rmtree(folder, ignore_errors=True)
    if not (survived and a.keep):
        shutil.rmtree(run_dir, ignore_errors=True)
    print(f"mutate: {len(faults) - len(survived)} of {len(faults)} caught; survived: {sorted(survived) or 'none'}")
    sys.exit(1 if survived else 0)


if __name__ == "__main__":
    main()
