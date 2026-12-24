# Handoff, 2026-12-24 about 04:15 EST

All work was stopped and every branch was pushed to `origin` (`abedef/maybe`) as it stood.
Nothing was tidied, fixed, tested or merged for the handoff. Times below are local (EST); the
agents' logs are in UTC, five hours ahead.

**How the work stopped.** Two background workflows were running: `blood-app-edit-delete`
(a builder, then a reviewer) and `blood-native-wave-1` (six builders, each followed by a
reviewer). The Claude Code session that owned them ended at about 04:06 to 04:10 and both were
reported as "didn't finish before the previous session ended". No agent was stopped by hand
except the benchmark builder (stopped at 03:16 on the owner's instruction). So every reviewer
below was cut off mid-task, and none returned a verdict. After the restart I found no `blood`,
`bin/dx` or fault-injection process still running.

**What "builder's gates" means below.** The line the builder itself reported in its structured
result, from its own run of `bin/dx test` (macOS) and `bin/dx linux` (container). I did not rerun
any of them. The machine was heavily overloaded for most of the night (load average 60 to over
500, Docker Desktop quit once at 03:07 and was restarted at 03:17), so slow-test timeouts were
common and one result below is a timeout, not a logic failure.

## Branches

`main` is at `b9737ca4` (20 packages, 568 tests; green on macOS, in the Linux container and on
GitHub CI when it was pushed). Every branch below was cut from `port-batch-3`.

### `port-batch-3` — `271cfe68` (plus this note)

- **Meant to do:** integration branch. Four commits on top of `main`: `bin/dx mutate`
  (`14a355b4`), `notes/feature-seams.md` (`3251bf72`), `bin/dx on HOST` (`6781df8b`), CLAUDE.md
  notes on `dell` (`271cfe68`).
- **Done:** all four. No Blood source changed.
- **Last test seen:** `bin/dx on dell linux` on `271cfe68`'s tree (run before the last,
  documentation-only commit): `ok listed=0 picked=568 executed=568 passed=568 failed=0 skipped=0
  refused=0`, `ok: 0 lint findings`. On the Mac, a direct `blood test` at 03:50 gave
  `passed=522 failed=46`: 45 of those are the `store` tests failing because this checkout's
  Postgres container was not running; **the 46th was never identified**.
- **Distrust:** `bin/dx mutate` and `bin/dx on` were each tried once or twice by hand, have no
  tests, and were not run through GitHub CI. The handoff request said this branch was already on
  origin as `port-batch-3-ci4quo`; `git ls-remote` showed no such branch (only
  `refs/claude-teleport/b1ad6e3b1cbbac9d` at the same commit), so I pushed it as `port-batch-3`
  (a fast-forward from `b9737ca4`).
- The branches `feat-*` were cut from `3251bf72`, so they lack `bin/dx on` and the `dell` notes.
  `port-edit` was cut from `b9737ca4` (= `main`), so it lacks all four commits.

### `port-edit` — `1516c5cc`

- **Meant to do:** edit and delete transactions and accounts in the desktop app; never reuse
  ids; atomic changes in the SQLite file. The only branch allowed to edit `ledger/`, `db/`,
  `screen/`, `app/`.
- **Done (builder, `8a011446`, 02:25):** the feature, a new schema migration, tests, READMEs.
  Builder's gates: `ok listed=0 picked=602 executed=602 passed=602 failed=0` on macOS and Linux,
  both on `8a011446`.
- **Half done (reviewer, cut off):** `1516c5cc` is the reviewer's uncommitted work, committed
  as found: changes to `screen/state.blood`, `screen/view.blood`, `screen/chart.blood`, 204 new
  lines in `screen/edit_tests.blood`, 177 in `app/model_tests.blood`, READMEs. **No gate was run
  on this state.** The reviewer's last full run I can see (04:05, on an earlier state of its
  edits) was `picked=615 executed=615 passed=614 failed=1`; the one failure was `app.timing` in
  `app/t_tests.blood:14`, which looks like the reviewer's own temporary timing test. That file is
  not in the commit, and I did not confirm that is the whole explanation.
- **Never started:** the reviewer's verdict, its final gates, its defect list. I do not know
  which defects it found; its transcript was not read in full.
- **Distrust:** the builder ran its fault injection with a hand-written script and at one point
  had two copies running against one scratch copy, corrupting results; it restarted from a clean
  copy. Its fault-injection figures were not checked by anyone. Nobody has clicked in the live
  window. The READMEs' test counts on this commit may not match the code.

### `feat-categories` — `642d1dca`

- **Meant to do:** new package `categories` (migrations 100 to 199): categories, tags,
  merchants and notes on transactions; management panel and pickers.
- **Done (builder):** rules, service, memory and SQLite layers, panel, pickers, README with
  integration notes. Builder's gates on `642d1dca`: `ok listed=0 picked=618 executed=618
  passed=618 failed=0` for both `bin/dx test` and `bin/dx linux`. Builder reported 62 of 62
  injected faults caught.
- **Half done:** the reviewer was in the middle of fault injection and had committed nothing.
  The failing counts in its log (`passed=48 failed=2` and similar on the 50 package tests) are
  injected faults being caught, not failures of the branch.
- **Never started:** reviewer's verdict and fixes. Not wired into the app.

### `feat-portfolio` — `e077e614`

- **Meant to do:** new package `portfolio` (migrations 600 to 699): securities, trades, prices,
  holdings and account value on top of the ported `holding` package; holdings table and trade
  form; a price fetcher.
- **Done (builder):** all of the above, a comparison with 152 Rails-generated ledgers, and a
  network price layer ("daily closes over HTTPS"; I did not check which source or that it still
  answers). Builder's gates on `e077e614`: `ok listed=0 picked=604 executed=604 passed=604
  failed=0` on macOS and Linux. Builder reported all 53 injected faults caught after adding tests.
- **Half done / never started:** the reviewer had only just started (no tests run, nothing
  committed). Not wired into the app.
- **Distrust:** one test took 103 s under load against a 30 s limit before passing on a quieter
  run; it may time out again on a loaded machine.

### `feat-rates` — `1b51c62f`

- **Meant to do:** new package `rates` (migrations 700 to 799): one rates service, every
  currency from `config/currencies.yml`, stored rates, a fetcher (Frankfurter), adapters for the
  ported packages.
- **Done (builder, `d7edd9e3`):** as above. Builder's gates: `ok listed=0 picked=607
  executed=607 passed=607 failed=0` for both, run on `0e8bb186`; the builder says the one later
  commit changes only a README sentence and one line of `tools/currencies.rb`.
- **Half done (reviewer, cut off):** `1b51c62f` is the reviewer's uncommitted work: a new
  `rates/edges_tests.blood` (137 lines) and small changes to `convert.blood`, `quote.blood`,
  `rate.blood`, `rates.blood`, `frankfurter/main.blood`. **No gate was run on this state.** The
  reviewer's last package run I can see: `picked=43 executed=43 passed=43 failed=0 refused=1`;
  I do not know which test was refused or why.
- **Never started:** reviewer's verdict. The app is still single-currency.

### `feat-web` — `b37845d4`

- **Meant to do:** new package `web`: the existing `screen` package in a browser through
  Blood's WebAssembly target, plus `bin/dx web`.
- **Done:** builder commit `8a8119cf` (gates `picked=576 ... passed=576 failed=0`, both). The
  reviewer then fixed things and committed `b37845d4` at 04:06 ("refuse stored ledgers a Book
  would refuse, limit ?rows, test the exports") after reporting both gates passing at
  `ok listed=0 picked=583 executed=583 passed=583 failed=0`. Those gates ran just before that
  commit; I did not confirm they were on exactly the committed tree.
- **Half done:** the reviewer was cut off during clean-up and returned no verdict, so its list of
  defects and remaining risks exists only in its transcript.
- **Distrust:** data is in memory or in whatever browser storage the builder found (see the
  package README; I did not read it). Both agents said they checked it in a real browser; I did
  not.

### `feat-upgrade` — `761c2f73`

- **Meant to do:** rehearse the Blood upgrade. It went from 0.0.19 to **0.0.22** (newest at the
  time), in the Linux container and with a private macOS binary; the Homebrew `blood` on the Mac
  was not to be touched.
- **Done (builder):** pin moved, source and manifests fixed (the builder says 17 lines), skill
  refreshed, a report in `blood-trial/notes/` and a script for redoing the upgrade after other
  branches merge.
- **Last test seen (builder, on the final tree):** Linux `bin/dx linux`:
  `ok ... picked=568 executed=568 passed=568 failed=0`. macOS with `bin/dx test --timeout 60`:
  the same line. macOS plain `bin/dx test`: `passed=567 failed=1`, one test exceeding the 30 s
  default. The builder first blamed machine load, then saw it again at lower load and did not
  settle the cause. The builder's result says `gate_passes: false` for this reason.
- **Half done / never started:** the reviewer had only set up a private 0.0.22 and run nothing.
- **Distrust:** do not merge without rerunning; every other branch was written against 0.0.19.
  I did not verify that the Homebrew `blood` is still 0.0.19 after this (`blood --version` was
  not rerun at handoff).

### `feat-bench` — `bc71c1ca`

- **Meant to do:** Rails against Blood benchmarks (`blood-trial/bench/`, `bin/dx bench`).
- **State:** stopped on purpose at 03:16 after the owner said benchmarks must be their own step,
  separate from development. One WIP commit: 20 files, about 2,400 lines. **No gate was ever run
  on it; I do not know if it compiles.** No review. No numbers from it should be used: the
  machine's load average was 200 to 550 while it ran.

### `handoff-notes`

`port-batch-3` plus this file.

## Not started at all

From the plan agreed with the owner (none of it exists):

- **Wave 2:** server and remote client (`maybed`, API, the desktop app against a server);
  transfers; valuations and reconciliation; backup and export; income statement and net-worth
  screens; budgets; rules; CSV import screens.
- **Integration:** wiring `categories`, `portfolio`, `rates` and `web` into the app's window and
  ledger (each package README has an "Integration notes" section), multi-currency in the ledger.
- **Late:** one-off import of the owner's Rails data; the shared `core` types consolidation
  across the ported packages; benchmarks.
- **Deferred by decision:** Stripe, Plaid, AI chat, OAuth apps and the rest of DECISIONS.md §7.

## In flight when stopped

- The six reviewers described above.
- A measurement the owner asked for and I had not begun: with both machines quiet, time the
  full test suite on the Mac and on `dell` (same commit, caches cleared, three runs each, native
  and container, then two and four suites at once) to decide whether `dell` is slower and whether
  to work in parallel or in sequence. The only numbers so far are not a fair comparison: 33 s on
  idle `dell` (547 tests) against 226 s on the Mac at a load of 60 to 95 (568 tests, 46 failing
  as described under `port-batch-3`).
- The owner's instruction was to hold all new work until that measurement is done.

## Exists only on this Mac (not in git)

- **Worktrees** in `/Users/abed/Junk/maybe-worktrees/`: `port-edit`, `feat-categories`,
  `feat-portfolio`, `feat-rates`, `feat-web`, `feat-upgrade` (`feat-bench`'s was removed; the
  branch remains). Each has a git-ignored `.env.dev` with its ports and its own `.blood` cache.
- **Docker** (Docker Desktop): one project per checkout, each with a Postgres volume. Running at
  handoff: `dx-port-edit-b0ea`, `dx-feat-categories-2618`, `dx-feat-portfolio-2707`,
  `dx-feat-rates-61f3`, `dx-feat-upgrade-d80d`. Stopped: `dx-maybe-7558` (main checkout),
  `dx-feat-bench-d9b7`. No `feat-web` container appeared in `docker ps -a`. The databases hold only test schemas; the
  shared `maybe-dx-bundle` volume holds the Rails gems. I left them all as they were.
- **Scratch folder** `/private/tmp/claude-501/s/372815572624/scratchpad` (19 GB; the OS may
  clear it): agents' private folders `b3/` to `b6/`, their fault lists and logs, a private
  Blood 0.0.22 macOS toolchain under `b6/upgrade-build/`, gate logs (`b3-gate.log`,
  `m1-gate.log`, `dell-test.log`, `dell-linux.log`). Fault-injection copies may also remain under
  `$TMPDIR/blood-mutate-*`.
- **Agent transcripts**, including each cut-off reviewer's findings so far:
  `~/.claude/projects/-Users-abed-Junk-maybe/bdf634fa-979f-47e6-bad2-60538253f8a9/subagents/workflows/`
  (`wf_fdca723f-4e5` is edit and delete, `wf_97dd5dd8-a39` is wave 1; `journal.jsonl` holds each
  finished builder's full report). These are the only record of what the reviewers found.
- **Rendered pictures** in `tmp/app-shots/` (git-ignored) and a test ledger the desktop app may
  have created at `~/Library/Application Support/Maybe/ledger.db` (I did not check it exists).
- **Tools:** Blood 0.0.19 from Homebrew at `/opt/homebrew/bin/blood`.
- **Memory notes** for future local sessions in
  `~/.claude/projects/-Users-abed-Junk-maybe/memory/` (experimental stance; benchmarks are a
  separate step; `dell`).

## Exists only on `dell` (Omarchy host, `ssh dell`)

- Blood 0.0.19 in `~/.blood` (214 MB), installed with the tagged `install.sh`.
- `clang`, `lld`, and Docker enabled at boot, with user `abed` in the `docker` group. The owner
  ran that command with sudo; I cannot use sudo there.
- `~/maybe-build/` (2.1 GB): `maybe-2847634776/` (a copy of the main checkout made by
  `bin/dx on dell`, with its own `.blood` cache and `.env.dev`), `smoke/` (an earlier manual
  copy), `tmp/` (the install script).
- Docker project `dx-maybe-2847634776-30b5`: Postgres and Redis containers (running at handoff),
  volume `..._pgdata`, image `...-blood:latest`, plus `postgres:16` and `redis:7`.
- No Claude Code session, GitHub login or git clone of this repository was set up there: the copy
  has no `.git`.
- `dell` is also a media centre on a TV: nothing that opens a window or plays sound may run
  there, and the desktop app must never be started on it.

## Learned and not (or barely) written down in the repo

- `dell` has the Wayland, XCB and xkbcommon headers, so Blood 0.0.19's `ui` fails to compile
  there natively (`shell_linux.c:12:1: error: GNU-style inline assembly is disabled`) and the 21
  `screen` and `app` tests are refused. In the container on `dell` all 568 pass. (This much is in
  CLAUDE.md on `port-batch-3`.)
- Running `blood test` from inside a package folder runs the whole workspace, and from
  `money/laws` 118 tests failed, probably from relative fixture paths. Not investigated. Run from
  `blood-trial/`.
- `blood test` has a 30 s default per-test limit in some modes and 60 s in others; under load
  several long tests exceed it. `--timeout 60` exists.
- Seven agents at once on this 12-core Mac (with another project's sessions also building) is far
  too many: load averages of 200 to 550 and Docker Desktop quitting. Three or four is the most I
  would run here.
- The six `feat-*` worktree folders vanished about 90 seconds after `bin/dx wt new` created them;
  the branches survived and the folders were recreated with `git worktree add`. The cause was
  never found.
- Workflow agents cannot be sent messages while they run, so they never learned about
  `bin/dx on dell`; all their gates ran on the Mac. The reviewers were told to use `bin/dx mutate`;
  the edit-and-delete pair started before it existed.
- Direct dependencies and workspace grants: a package that depends directly on `tls`, `tls.io` or
  `bsqlite` makes a workspace `Grant` for that package an error, which is why `workspace.blood`
  has no grants and `db` and `app` declare `bsqlite` themselves.

## Not verified at handoff

- No test, lint or build was run by me after the agents stopped, on any branch.
- Whether any branch merges cleanly with another. `port-edit` and the `feat-*` branches all touch
  `workspace.blood`, `ci.sh`'s lint line, `package.lock` and `blood-trial/README.md`, so those
  will conflict; `feat-upgrade` touches manifests across the workspace.
- Whether the two "WIP handoff" commits (`port-edit`, `feat-rates`) even compile.
- GitHub CI: pushing these branches triggers the Blood workflow on each. I did not wait for or
  read any result.
- The contents of the reviewers' findings; I read only the tail of each log.
