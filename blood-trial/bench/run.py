#!/usr/bin/env python3
"""Runs the benchmarks, Rails against Blood, and writes results.json and RESULTS.md beside itself.

Normally through `bin/dx bench`, which starts PostgreSQL and Redis first:
    bin/dx bench                      everything, all sizes (hours on a busy machine: Rails at 100,000 entries)
    bin/dx bench --quick              sizes 1,000 and 10,000, at most 5 runs of a case
    bin/dx bench --only process,loc   some parts: calc, materialize, process, loc
    bin/dx bench --report             only write RESULTS.md again from results.json
    bin/dx bench --fixtures           ask Rails again for the answers the Blood tests check (fixtures/)

Each side reads the same input files (generate.py). A case's answers are compared before its times are
used: a case whose answers differ is listed as different and gets no ratio. Results are saved after
every step, and a part that is run again replaces its earlier results.

Everything it makes is in tmp/bench/ and in the database `maybe_bench` of this checkout's PostgreSQL.
"""
import argparse, datetime, difflib, json, os, platform, statistics, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import generate, loc

ROOT = os.path.dirname(os.path.dirname(HERE))
WORK = os.path.join(ROOT, "tmp", "bench")
RESULTS, REPORT = os.path.join(HERE, "results.json"), os.path.join(HERE, "RESULTS.md")
DX = os.path.join(ROOT, "bin", "dx")
DATABASE = "maybe_bench"
PARTS = ["calc", "materialize", "process", "loc"]
RAILS = ["env", "RAILS_ENV=production", "SECRET_KEY_BASE_DUMMY=1", f"POSTGRES_DB={DATABASE}", "RAILS_LOG_LEVEL=fatal"]
CORES = os.cpu_count()


def load():
    return round(os.getloadavg()[0], 1)


def note(text):
    print(f"bench: {datetime.datetime.now():%H:%M:%S} load {load()}: {text}", file=sys.stderr, flush=True)


def run(command, env=None):
    """Runs a command, gives back its result lines with the load around each, and stops on failure."""
    log = open(os.path.join(WORK, "last-command.log"), "w")
    before, found = load(), []
    p = subprocess.Popen(command, cwd=ROOT, env={**os.environ, **(env or {})}, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    for line in p.stdout:
        log.write(line)
        if line.startswith('{"bench":1'):
            now = load()
            found.append({**json.loads(line), "load": [before, now]})
            before = now
    log.close()
    if p.wait() != 0:
        sys.exit(f"bench: failed ({p.returncode}): {' '.join(command)[:300]}\n{open(log.name).read()[-3000:]}")
    return found


def rails(*args):
    return run([DX, "rails", *RAILS, *args])


def linux(command):
    return run([DX, "linux-sh", "-o", WORK, command])


def sql(text):
    """Text of a query's rows in the benchmark database."""
    r = subprocess.run([DX, "psql", "-qAt", "-v", "ON_ERROR_STOP=1", "-c", f"\\connect {DATABASE}", "-c", text], cwd=ROOT, capture_output=True, text=True, stdin=subprocess.DEVNULL)
    if r.returncode != 0:
        sys.exit(f"bench: psql: {r.stderr}")
    return r.stdout


def output(*command):
    return subprocess.run(command, cwd=ROOT, capture_output=True, text=True).stdout.strip()


# --- preparation -----------------------------------------------------------------------------------

def make_database():
    note("making the database")
    # The test environment, because Rails refuses to load a schema over a production database.
    run([DX, "rails", "env", "RAILS_ENV=test", f"POSTGRES_DB={DATABASE}", "sh", "-ec",
         "bundle check >/dev/null 2>&1 || bundle install --quiet; bin/rails db:create db:schema:load >/dev/null"])


def build_blood():
    note("building the Blood programs")
    folder = os.path.join(WORK, "bin")
    os.makedirs(folder, exist_ok=True)
    r = subprocess.run(["blood", "build", "bench.main", "-o", os.path.join(folder, "bench-host")], cwd=os.path.dirname(HERE))
    if r.returncode != 0:
        sys.exit("bench: the Blood program does not build")
    run([DX, "linux-build", "bench.main", "-o", os.path.join(folder, "bench-linux")])


def machine():
    return {
        "host": output("sysctl", "-n", "machdep.cpu.brand_string") or platform.processor(), "cores": CORES,
        "memory_gb": round(os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES") / 2**30),
        "system": f"{platform.system()} {platform.release()} {platform.machine()}",
        "docker": output("docker", "info", "--format", "{{.NCPU}} CPUs, {{.MemTotal}} bytes of memory, {{.OperatingSystem}}, {{.Architecture}}"),
        "blood": output("blood", "--version"), "commit": output("git", "rev-parse", "--short", "HEAD"),
    }


# --- parts -----------------------------------------------------------------------------------------

def same(ours, theirs):
    """None when two answer files are equal, else the first lines that differ."""
    a, b = (open(p).read().splitlines() for p in (theirs, ours))
    return None if a == b else [l for l in difflib.unified_diff(a, b, "rails", "blood", n=0, lineterm="")][:8]


def calc(args, results):
    inputs = [(d, n) for n in args.sizes for d in ("cash", "invest", "book", "transfer", "csv")] + [("sheet", n) for n in args.accounts]
    for dataset, size in inputs:
        note(f"{dataset} {size}")
        path, effort = f"in/{dataset}-{size}.json", [str(args.runs), str(args.seconds)]
        for side in ("rails", "linux", "host"):
            os.makedirs(os.path.join(WORK, "out", side), exist_ok=True)
        rows = rails("bin/rails", "runner", "blood-trial/bench/rails/bench.rb", "calc", "tmp/bench/out/rails", *effort, f"tmp/bench/{path}")
        results["versions"] = next(r["versions"] for r in rows if "versions" in r)
        rows = [{**r, "where": "linux"} for r in rows if "name" in r]
        rows += [{**r, "where": "linux"} for r in linux(f"/out/bin/bench-linux calc /out/out/linux {' '.join(effort)} /out/{path}")]
        rows += [{**r, "where": "host"} for r in run([f"{WORK}/bin/bench-host", "calc", f"{WORK}/out/host", *effort, f"{WORK}/{path}"])]
        for r in rows:
            if r["side"] == "rails":
                continue
            # Every Rails answer to the same question must be this one.
            for other in rows:
                if other["side"] == "rails" and other["name"] == r["name"]:
                    file = lambda x, folder: os.path.join(WORK, "out", folder, f"{dataset}-{size}-{x['name']}-{x['mode']}.txt")
                    different = same(file(r, r["where"]), file(other, "rails"))
                    if different:
                        r["different"] = other["different"] = different
        # A case whose answer nobody compared is not a result either.
        for r in rows:
            r["compared"] = len({o["side"] for o in rows if o["name"] == r["name"]}) == 2
        keep(results, "calc", [r for r in results.get("calc", []) if (r["dataset"], r["size"]) != (dataset, size)] + rows)


DERIVED = """SELECT 'balance', date, currency, balance, cash_balance, start_cash_balance, start_non_cash_balance, cash_inflows, cash_outflows, non_cash_inflows, non_cash_outflows,
 net_market_flows, cash_adjustments, non_cash_adjustments, flows_factor, start_balance, end_cash_balance, end_non_cash_balance, end_balance FROM balances ORDER BY date, currency"""
HELD = "SELECT 'holding', security_id, date, currency, qty, price, amount FROM holdings ORDER BY security_id, date, currency"
ACCOUNT = "SELECT 'account', balance, cash_balance FROM accounts"


def saved_rows(side, dataset, size):
    text = sql(DERIVED) + sql(HELD) + sql(ACCOUNT)
    sql("DELETE FROM balances; DELETE FROM holdings; UPDATE accounts SET balance = 1, cash_balance = 1")
    sql("VACUUM ANALYZE")
    path = os.path.join(WORK, "out", f"{dataset}-{size}-saved-{side}.txt")
    open(path, "w").write(text)
    return path, len(text.splitlines())


def materialize(args, results):
    os.makedirs(os.path.join(WORK, "out", "rails"), exist_ok=True)
    with open(os.path.join(WORK, "currencies.json"), "w") as f:
        f.write(open(os.path.join(os.path.dirname(HERE), "fixtures", "currencies_full.json")).read())
    url = output(DX, "env").split("DATABASE_URL='")[1].split("'")[0].rsplit("/", 1)[0] + "/" + DATABASE
    for size in args.sizes:
        for dataset in ("cash", "invest"):
            note(f"materialize {dataset} {size}")
            path, effort = f"in/{dataset}-{size}.json", [str(args.runs), str(args.seconds)]
            rows = [{**r, "where": "linux"} for r in rails("bin/rails", "runner", "blood-trial/bench/rails/bench.rb", "materialize", "tmp/bench/out/rails", *effort, f"tmp/bench/{path}") if "name" in r]
            wanted, count = saved_rows("rails", dataset, size)
            inside = f"DATABASE_URL=\"${{DATABASE_URL%/*}}/{DATABASE}\" /out/bin/bench-linux materialize /out/out {' '.join(effort)} /out/currencies.json /out/{path}"
            there = {
                "linux": lambda: linux(inside),
                "host": lambda: run([f"{WORK}/bin/bench-host", "materialize", f"{WORK}/out", *effort, f"{WORK}/currencies.json", f"{WORK}/{path}"], {"DATABASE_URL": url}),
            }
            for where, go in there.items():
                blood = [{**r, "where": where} for r in go()]
                got, _ = saved_rows(where, dataset, size)
                different = same(got, wanted)
                if different:
                    for r in blood + rows:
                        r["different"] = different
                rows += blood
            for r in rows:
                r["lines"], r["compared"] = count, True
            keep(results, "materialize", [r for r in results.get("materialize", []) if (r["dataset"], r["size"]) != (dataset, size)] + rows)


def process(args, results):
    note("starting programs")
    runs = min(args.runs, 5)
    build = os.path.join(WORK, "bin", "serverproof-linux")
    run([DX, "linux-build", "serverproof.server.main", "-o", build])
    rows = rails("ruby", "blood-trial/bench/rails/process.rb", str(runs))
    rows += linux(f"bench/server-process.sh /out/bin/serverproof-linux {runs}")
    if platform.system() == "Darwin":
        rows += desktop_app(runs)
    rows += services()
    keep(results, "process", rows)


def desktop_app(runs):
    """The app with `--shoot`: a scripted session on a new ledger and three pictures, with no window."""
    app = os.path.join(WORK, "bin", "maybe")
    if subprocess.run(["blood", "build", "app.main", "-o", app], cwd=os.path.dirname(HERE)).returncode != 0:
        sys.exit("bench: the app does not build")
    shots, rows = os.path.join(WORK, "shots"), []
    os.makedirs(shots, exist_ok=True)
    for _ in range(runs):
        before = load()
        r = subprocess.run(["/usr/bin/time", "-l", app, "--shoot", shots], capture_output=True, text=True)
        if r.returncode != 0:
            sys.exit(f"bench: the app failed: {r.stderr[-1000:]}")
        words = r.stderr.split()
        rows.append({"bench": 1, "side": "blood", "process": "app --shoot (macOS)", "ready_ns": int(float(words[words.index("real") - 1]) * 1e9),
                     "memory_kb": int(words[words.index("maximum") - 1]) // 1024, "load": [before, load()]})
    return rows


def services():
    """What PostgreSQL and Redis use now, from Docker."""
    rows = []
    for service in ("db", "redis"):
        name = output("docker", "ps", "-q", "--filter", f"label=com.docker.compose.project={os.environ['COMPOSE_PROJECT_NAME']}", "--filter", f"label=com.docker.compose.service={service}")
        used = output("docker", "exec", name, "sh", "-c", "awk '/^(anon|shmem) / { s += $2 } END { print s }' /sys/fs/cgroup/memory.stat")
        rows.append({"bench": 1, "side": "rails", "process": {"db": "postgres", "redis": "redis"}[service], "ready_ns": None, "memory_kb": int(used) // 1024, "load": [load(), load()]})
    return rows


def lines_of_code(_args, results):
    keep(results, "loc", loc.measure())


def fixtures():
    """Small inputs and Rails' answers to them, for bench_tests.blood."""
    folder, out = os.path.join(HERE, "fixtures"), os.path.join(WORK, "out", "fixtures")
    for f in (folder, out):
        os.makedirs(f, exist_ok=True)
    names = []
    for made, size in [(generate.cash, 120), (generate.invest, 120), (generate.book, 120), (generate.transfer, 120), (generate.csv, 60), (generate.sheet, 20)]:
        generate.write(folder, made.__name__, made, size)
        names.append(f"blood-trial/bench/fixtures/{made.__name__}-{size}.json")
    for r in rails("bin/rails", "runner", "blood-trial/bench/rails/bench.rb", "calc", "tmp/bench/out/fixtures", "1", "1", *names):
        if "name" in r:
            stem = f"{r['dataset']}-{r['size']}-{r['name']}"
            text = open(os.path.join(out, f"{stem}-{r['mode']}.txt")).read()
            path = os.path.join(folder, f"{stem}.txt")
            # Every mode of Rails must say the same.
            if r["mode"] not in ("preloaded", "read_only", "queries") and open(path).read() != text:
                sys.exit(f"bench: Rails gives two answers to {stem}")
            open(path, "w").write(text)


def keep(results, part, rows):
    results[part] = rows
    results.setdefault("when", {})[part] = f"{datetime.datetime.now().astimezone():%Y-%m-%d %H:%M %z}"
    with open(RESULTS + ".new", "w") as f:
        json.dump(results, f, indent=1)
        f.write("\n")
    os.replace(RESULTS + ".new", RESULTS)
    with open(REPORT, "w") as f:
        f.write(report(results))


# --- the report ------------------------------------------------------------------------------------

LABELS = {
    "balance.forward": "Balances, forward", "balance.reverse": "Balances, reverse", "holding.forward": "Holdings, forward", "holding.reverse": "Holdings, reverse",
    "transfer.match": "Transfer matching", "income.totals": "Income totals, all time", "income.month": "Income statement, one month", "income.statistics": "Medians and averages",
    "budget.figures": "Budget figures", "search.totals": "Search totals, no filter", "search.filtered": "Search totals, filtered", "rules.matching": "Rule matching",
    "sheet.balance": "Balance sheet", "csv.rows": "CSV to rows", "materialize": "Materialize",
}
ORDER = list(LABELS)
MODES = ["preloaded", "read_only", "queries", "cached"]


def duration(ns):
    for unit, size in (("s", 1e9), ("ms", 1e6), ("us", 1e3)):
        if ns >= size:
            x = ns / size
            return f"{x:.0f} {unit}" if x >= 100 else f"{x:.3g} {unit}"
    return f"{ns:.0f} ns"


def cell(row):
    if row is None:
        return ""
    s = row["samples_ns"]
    text = duration(statistics.median(s))
    return f"{text}, once" if len(s) == 1 else f"{text} ({duration(min(s))} to {duration(max(s))}; {len(s)})"


def times(a, b):
    """How many times as long `a` takes as `b`, by medians. Ranges that overlap are marked."""
    x = statistics.median(a["samples_ns"]) / statistics.median(b["samples_ns"])
    text = f"{x:,.0f}" if x >= 10 else f"{x:.2g}"
    apart = min(a["samples_ns"]) > max(b["samples_ns"]) or max(a["samples_ns"]) < min(b["samples_ns"])
    return text if apart else f"{text} (ranges overlap)"


def table(head, rows):
    out = ["| " + " | ".join(head) + " |", "|" + "---|" * len(head)]
    return "\n".join(out + ["| " + " | ".join(r) + " |" for r in rows]) + "\n"


def loads(rows):
    seen = [x for r in rows for x in r["load"]]
    return min(seen), max(seen)


def comparison(rows):
    """One line per question, size and Rails mode, against Blood in a container of the same kind."""
    lines = []
    keys = sorted({(ORDER.index(r["name"]), r["name"], r["dataset"], r["size"]) for r in rows}, key=lambda k: (k[0], k[2], k[3]))
    for _, name, dataset, size in keys:
        group = [r for r in rows if (r["name"], r["dataset"], r["size"]) == (name, dataset, size)]
        blood = {(r["where"], r["mode"]): r for r in group if r["side"] == "blood"}
        for r in sorted((r for r in group if r["side"] == "rails"), key=lambda r: MODES.index(r["mode"]) if r["mode"] in MODES else 9):
            # Budget figures with a warm Rails cache read ready totals, and so does this Blood mode.
            own = "totals_known" if name == "budget.figures" and r["mode"] == "cached" else next(m for (_, m) in blood if m != "totals_known")
            on_linux, on_host = blood.get(("linux", own)), blood.get(("host", own))
            valid = r["compared"] and not r.get("different")
            low, high = loads([r] + [b for b in (on_linux, on_host) if b])
            label = LABELS[name] + (f" ({dataset})" if name == "materialize" else "")
            lines.append([label, f"{size:,}", r["mode"].replace("_", " "), cell(r), cell(on_linux), times(r, on_linux) if valid else "answers differ", cell(on_host), f"{low:g} to {high:g}"])
    return table(["Case", "Size", "Rails mode", "Rails, Linux", "Blood, Linux", "Rails / Blood", "Blood, macOS", "Load"], lines)


def process_table(rows):
    lines = []
    for name in dict.fromkeys(r["process"] for r in rows):
        group = [r for r in rows if r["process"] == name]
        ready = [r["ready_ns"] for r in group if r["ready_ns"] is not None]
        low, high = loads(group)
        start = f"{duration(statistics.median(ready))} ({duration(min(ready))} to {duration(max(ready))}; {len(ready)})" if ready else ""
        lines.append([group[0]["side"].capitalize(), name, start, f"{statistics.median(r['memory_kb'] for r in group) / 1024:.0f} MB", f"{low:g} to {high:g}"])
    return table(["Side", "Program", "Start", "Memory", "Load"], lines)


def code_table(rows):
    f = lambda c: f"{c['code']:,}"
    lines = [[r["feature"], f(r["ruby"]), f(r["blood"]), f(r["ruby_tests"]), f(r["blood_tests"]), ", ".join(r["packages"])] for r in rows]
    total = lambda k: f"{sum(r[k]['code'] for r in rows):,}"
    return table(["Feature", "Ruby", "Blood", "Ruby tests", "Blood tests", "Blood packages"], lines + [["**Total**", total("ruby"), total("blood"), total("ruby_tests"), total("blood_tests"), ""]])


def report(results):
    measured = [r for part in ("calc", "materialize", "process") for r in results.get(part, [])]
    m, v = results.get("machine", {}), results.get("versions", {})
    cores = m.get("cores", CORES)
    out = ["# Rails against Blood\n\nWritten by `bin/dx bench`; do not edit. What is measured and how is in [README.md](README.md), every run is in `results.json`.\n"]
    if measured:
        low, high = loads(measured)
        # One process of ours keeps the load near 1, and Docker adds some.
        if high > cores / 3:
            out.append(f"> **ROUGH. Do not draw conclusions from these numbers.** The machine was busy with other work: its load average was between {low:g} and {high:g} on {cores} cores\n"
                       "> while they were taken. Times are inflated and vary by an unknown amount, and not equally for both sides. Run `bin/dx bench` again on an idle machine.\n")
        else:
            out.append(f"Load average while measuring: {low:g} to {high:g} on {cores} cores.\n")
    facts = [["Machine", f"{m.get('host')}, {cores} cores, {m.get('memory_gb')} GB, {m.get('system')}"], ["Containers", m.get("docker", "")],
             ["Rails", f"Rails {v.get('rails')}, {v.get('ruby')}, YJIT {'on' if v.get('yjit') else 'off'}, {v.get('env')} mode"], ["PostgreSQL", str(v.get("postgres"))],
             ["Blood", m.get("blood", "")], ["Commit", m.get("commit", "")], ["Taken", "; ".join(f"{k} {t}" for k, t in results.get("when", {}).items())]]
    out.append(table(["", ""], facts))
    differ = [r for r in measured if r.get("different")]
    if results.get("calc"):
        out.append("## Calculators and reports\n\nMedian (fastest to slowest; runs). \"Rails / Blood\" compares the two Linux columns: 10 means Rails took ten times as long. "
                   "Blood reads its input from memory in every row of this table; Rails does only in `preloaded`. "
                   "In the other modes Rails also queries PostgreSQL, so the ratio is not one of languages.\n")
        out.append(comparison(results["calc"]))
    if results.get("materialize"):
        out.append("## Materializing a ledger, both on PostgreSQL\n\nLoad the account's ledger, calculate, save every balance and holding into empty tables. Same database, same tables, same rows afterwards.\n")
        out.append(comparison(results["materialize"]))
    if measured:
        n = len({(r["name"], r["dataset"], r["size"]) for r in measured if "name" in r})
        out.append(f"## Answers\n\n{n} questions were asked of both sides, and " + ("every answer was equal, line for line.\n" if not differ else "these answers differ:\n"))
        for r in differ:
            out.append(f"- {r['side']} {r['name']} {r['dataset']} {r['size']} {r['mode']}:\n\n```\n" + "\n".join(r["different"]) + "\n```\n")
    if results.get("process"):
        out.append("## Start and memory\n\nMemory is PSS in Linux and the largest resident size on macOS. The Blood server is `serverproof`, which does far less than the Rails app; see README.md.\n")
        out.append(process_table(results["process"]))
    if results.get("loc"):
        out.append("## Lines of code\n\nLines that are neither blank nor only a comment. The rule and the files are in `loc.py`; the features do not match line for line.\n")
        out.append(code_table(results["loc"]))
    return "\n".join(out)


def main():
    p = argparse.ArgumentParser(prog="bin/dx bench", description="Rails against Blood; see blood-trial/bench/README.md")
    p.add_argument("--quick", action="store_true", help="sizes 1,000 and 10,000 and at most 5 runs of a case")
    p.add_argument("--only", type=lambda s: s.split(","), default=PARTS, help="parts, separated by commas: " + ", ".join(PARTS))
    p.add_argument("--sizes", type=generate.numbers, help="entries per ledger, separated by commas")
    p.add_argument("--accounts", type=generate.numbers, default=[10, 100, 1_000], help="accounts of the balance sheet")
    p.add_argument("--runs", type=int, help="at most this many timed runs of a case (10)")
    p.add_argument("--seconds", type=int, default=20, help="start no new run of a case after this long (20)")
    p.add_argument("--report", action="store_true", help="only write RESULTS.md from results.json")
    p.add_argument("--fixtures", action="store_true", help="only write fixtures/ again, from Rails")
    args = p.parse_args()
    args.sizes = args.sizes or ([1_000, 10_000] if args.quick else [1_000, 10_000, 100_000])
    args.runs = args.runs or (5 if args.quick else 10)
    if set(args.only) - set(PARTS):
        p.error("--only takes " + ", ".join(PARTS))
    results = json.load(open(RESULTS)) if os.path.exists(RESULTS) else {}
    if args.report:
        open(REPORT, "w").write(report(results))
        return
    os.makedirs(WORK, exist_ok=True)
    if args.fixtures:
        make_database()
        fixtures()
        return
    results["machine"] = machine()
    if set(args.only) - {"loc"}:
        make_database()
    if {"calc", "materialize"} & set(args.only):
        build_blood()
        for size in args.sizes:
            for made in (generate.cash, generate.invest, generate.book, generate.transfer, generate.csv):
                write_input(made.__name__, made, size)
        for size in args.accounts:
            write_input("sheet", generate.sheet, size)
    for part, work in zip(PARTS, (calc, materialize, process, lines_of_code)):
        if part in args.only:
            work(args, results)
    note(f"done: {os.path.relpath(REPORT, ROOT)}")
    if any(r.get("different") for part in ("calc", "materialize") for r in results.get(part, [])):
        sys.exit("bench: some answers differ; see the report")


def write_input(kind, make, size):
    os.makedirs(os.path.join(WORK, "in"), exist_ok=True)
    generate.write(os.path.join(WORK, "in"), kind, make, size)


if __name__ == "__main__":
    main()
