# Upgrade rehearsal: Blood 0.0.19 to 0.0.22

Done on 2026-12-24 on branch `feat-upgrade`, from commit `3251bf72`. 0.0.22 was the newest release
(published 2026-12-24 05:33 UTC). The host's Homebrew 0.0.19 was not touched: macOS used an unpacked
release archive with its own `HOME` and caches, Linux the container of `bin/dx linux`.

**Recommendation: merge after the feature branches now in work, not before them.** The upgrade is
small and everything passes, but nothing we were waiting for is fixed, and 0.0.22 is hours old.
Merging first would make every open branch fail until it is adapted.

## Result

| Check | 0.0.22 |
|---|---|
| `bin/dx linux` (arm64 container) | 568 passed, 0 failed, twice |
| `bin/dx test --timeout 60` on macOS | 568 passed, 0 failed; `app.main` builds |
| `bin/dx test` on macOS as it is | **Fails on this busy machine**: 566, 566 and 567 passed in three runs. Every failure is a `store.fixture` or `transfer.fixture` test over the 30 s default limit |
| `bin/dx app-shoot` | `light.png`, `dark.png` and `form.png` are byte for byte those of 0.0.19 |

The time-outs are not caused by the upgrade. The unchanged branch on 0.0.19 failed two `store.fixture` tests the
same way. Run in turns at a load average of 55 to 105, the slowest one (`store.fixture: edge cases, generated ledgers
with up to four syncs`) took 34 and 47 s on 0.0.19, 37 and 38 s on 0.0.22. Split it, or give `ci.sh` a longer
limit, whether or not this is merged.

Not run: GitHub's runner, a real x86-64 machine, opening the window, `bin/dx mutate`, the crash and load
tests of `serverproof`. The workspaces under `spikes/` still have 0.0.19 locks and were not tried; a
0.0.22 compiler refuses such a lock (`exceeds its package.blood edge: the ref pin`).

## What touched us

Three things. The rehearsal took about an hour and a half in all, most of it re-testing the problems below and
waiting for a busy machine; the edits to Blood source are 17 lines.

1. **Every package lock is refused** until `blood pkg update` rewrites it: 26 packages, no manifest change.
2. **`sql.sqlite.Memory`, `MemoryWith` and `Open` need `std.sys.Clock`** (since 0.0.20). SQLite's own idea of
   "now" comes from it. 16 definitions were refused: `missing_provider: layer sql.sqlite.Memory needs
   std.sys.Clock, which nothing provides here`. Tests now provide `std.sys.Clock.Fixed` (one, on a file,
   `Clock.Live`), and `create` and `check` in `serverproof/server.blood` declare the need. A function that
   opens the database gets a misleading message, `service_wiring: ... declare needs { sql.Db,
   sql.sqlite.Sqlite }`; what it lacks is `needs { std.sys.Clock }`.
3. **Closing a ledger removes its `-wal` file.** 0.0.19 left it, empty after `db.tidy()`. No release note says
   so. `app.a session survives closing the program` read that file and failed with `IoError`. It now asserts
   that the folder holds the ledger and nothing else, which 0.0.19 fails. Closing also folds the log without
   `db.tidy()` (tried by leaving the call out); `tidy` stays because it reports failure.

Also changed: `.blood-version`, the skill in `.claude/skills/blood`, and `bin/dx skill`, which now also
finds the skill in an unpacked release archive. `ci.sh`, the Dockerfile and the CI workflow needed nothing.

**Do not use `blood toolchain use 0.0.22`.** It writes a second pin, `toolchain: "0.0.22"`, into
`workspace.blood`, which `bin/dx` and CI do not read. Change `.blood-version` instead.

## Re-tested problems

Each was reproduced in a few lines and run on both compilers. "Same" means 0.0.22 gives the same result.
The release notes do not mention any of these; they were tried because we had recorded them.

### The five we were waiting for: none fixed

| Problem | 0.0.22 |
|---|---|
| `ui` on Linux with the Wayland, XCB and xkbcommon headers installed | Same. `shell_linux.c: error: GNU-style inline assembly is disabled`; tests of `screen` and `app` are refused and the app does not build |
| `sql.Db` in HTTP workers | Same. Still not `shareable`; `layer_service_mismatch`. `serverproof/desk.blood` stays |
| `LIMIT` after a secondary index in `bsqlite` | Same. Newest 50 by index: 0.25, 2.8 and 10.9 ms with 1,000, 12,000 and 48,000 rows (0.0.19: 0.24, 2.6, 10.6). By rowid: under 0.04 ms |
| An empty field draws its hint in the field's colour | Same. One style still serves both, so `field_style` stays |
| `Runner` without a display | Same. Without our `open_error_count` check, the built app printed one line 6.2 million times in 10 s and had to be stopped (0.0.19: 5.9 million). The check in `app/main.blood` stays |

### Fixed

| Recorded in | Problem |
|---|---|
| `series` 2, `csvimport` 4 | `std.time.Date` has `==` and `<=` |
| `holding` 1 | a comprehension can be passed straight to a `[T]` parameter |
| `market` 1 | a contract can convert an integer |
| `rules` 1 | `match try f(x) { ... }` parses |
| `search` 1 | defaults on fields of a refined type work |
| `sheet` 2 | a field of a loop element can be edited with a closure |

The workarounds were left in place; they are correct, and removing them is not part of an upgrade.

### Better messages, same limit

- `sheet` 1: `partition_point` on a borrowed `Vec` no longer crashes the compiler. `blood check` refuses it
  with a line number; `.view_of()` is still needed.
- `csvimport` 5, `transfer` 1: a contract calling a function with a `while` loop or a `Set` now says why.
- `income` 5: a failure that leaves a test is named by type (`probe.E`, was `unknown`), without its values or line.

### Same

- Language: refined types over an enum (`anchor` 1), private methods across files (`anchor` 2), `try` with two
  failures (`anchor` 3), `.ok()` on a failing call (`anchor` 5), a typed `for` binder (`balance`), a closure type with
  two failures (`budget` 1), `.None` in an `else` (`budget` 2) or ending a `try` (`search` 7), `??` answering a view
  (`budget` 3), `(rows[0][0] ?? "").len()` (`csvimport` 6), `catch { _ as e }` (`csvimport` 7), naming a whole enum in
  `catch` (`rules` 2), keys cloned from a borrowed generic map (`income` 2), `??` between two options (`market` 5),
  pushing a `char` into `Vec<u32>` (`rules` 3), methods on a refined `u64` (`transfer` 2), array literals for a generic
  `Vec` (`series` 5), struct update on a generic type (`series` 6), `for` over a `view Vec` (`store` 2), `from` after
  `fails` (`transfer` 3), text made from a slice (`series` 4), foreign `sql.FromVal` (`store`, obstacle 1).
- Library: no `u64.min` (`budget` 4), no `.contains` on arrays (`income` 6), `append_copy` takes no slice (`market` 6),
  `Decimal.parse` rounds past 28 digits without a word (`income` 3).
- Tools: a failed `assert` skips `defer` (`store`, obstacle 3); `t.assume(false)` does not stop the trial
  (`transfer` 4); tape tests refuse `--guard` (`balance`); a bare `blood lint` still reports findings in Blood's own
  packages, so `ci.sh` keeps its list of names.

Not re-tested: everything else in those lists. Three reproductions did not show the recorded problem on 0.0.19
either, so they say nothing: a layer's `let` step (`csvimport` 3), copying out of a slice (`market` 3) and a
two-character index expression (`search` 5).

## What got worse

- The clock is one more thing to provide in every SQLite test.
- The app grew from 6.37 to 6.77 MB.

Compile times were not compared: the load on the machine changed too much.

## Merging later

Other branches add packages on 0.0.19 now. After merging them with this branch:

1. On a conflict in `package.lock`, take either side; step 3 rewrites it. Keep `0.0.22` in `.blood-version`.
2. Install 0.0.22 on the host (`brew upgrade blood`, if the formula has it, or the release archive), once no
   branch needs 0.0.19 any more.
3. `python3 blood-trial/tools/upgrade_0_0_22.py`: updates the lock, and adds the missing clocks where the
   compiler asks. On the tree before this upgrade it made the same edits as were made by hand (in one test it adds the
   clock to two inner `provide`s, not the outer one) and named the two functions left over.
4. Add `std.sys.Clock` to the `needs` of functions it lists. Look for tests that read a closed ledger's `-wal`.
5. `bin/dx test`, `bin/dx linux`, `bin/dx app-shoot DIR`.

**A branch can prepare now.** `provide { std.sys.Clock.Fixed, sql.sqlite.Memory, ... }` in tests also passes
`check` and `lint` on 0.0.19. A `needs { std.sys.Clock }` row does not: 0.0.19 lints it as `unused_needs`.
