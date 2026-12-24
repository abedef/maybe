# Blood porting trial

> **Experimental. Do not deploy this for anyone else or expose it to the internet.** It is a
> personal experiment built on Blood, a pre-alpha language. It deliberately uses Blood's TLS,
> cryptography and other packages that the Blood project itself calls unaudited and not for
> production, and it has had no security review. See [DECISIONS.md](DECISIONS.md).

A time-boxed test of whether the financial core of this app can be ported to
[Blood](https://blood-lang.org) (repository: `anomalyco/blood`, pre-alpha).

Status: thirty Blood 0.0.19 packages pass 871 tests. The app (`ledger/`, `db/`, `screen/`, `app/`: 93 tests; `web/`: 34, and ten checks in a browser where one is installed) is described below, and so are `portfolio/` with its four companions (70 tests), which is new work rather than a port. The ported packages (516 tests): `money/` with `money/laws/` (78), `balance/` forward and reverse calculators (71), `store/` PostgreSQL layer and account sync (51), `holding/` holdings engine (31), `transfer/` transfer matching (28), `series/` periods, trends and series (37), `csvimport/` CSV import up to database writes (31), `anchor/` opening and current anchors and reconciliations (19), `income/` income statement and category rules (29), `sheet/` balance sheet and balance charts (32), `rules/` transaction rules engine (25), `budget/` budgets (29), `market/` market data import (31) and `search/` transaction search, its order and totals (24). `rates/` with `rates/frankfurter/` (60) is the exchange-rate service. Fixtures in `fixtures/` come from the Ruby tests and from running the real Rails code through the scripts in `tools/oracle/` (`bin/dx rails`). Each package has its own README listing its API, the Blood features it uses and the differences from Ruby; each `spec/` file lists what was found in the Ruby original. Run `./ci.sh` here, or `bin/dx test` from the repository root, which also starts PostgreSQL; the `store` tests need `DATABASE_URL`.

[`serverproof/`](serverproof/README.md) (17 of those tests) is not a port: it is the first Blood server and client run on Linux, with SQLite, TLS, login and a background job in one process, and its README holds the measurements.

## Run the app

```sh
bin/dx app                      # build and open the window (macOS)
bin/dx app -- ~/some/ledger.db  # on another file
bin/dx app-shoot /some/dir      # pictures of a scripted session, without a display
```

One program with the ledger inside: no server and no network (today; [DECISIONS.md](DECISIONS.md) sections 9 and 12 set the direction towards a journal held by a server). It keeps everything in one SQLite file,
by default `~/Library/Application Support/Maybe/ledger.db`. You can create, edit and delete accounts and
transactions, filter transactions, and see balances, net worth and a 90-day chart.

| Package | Role |
|---|---|
| [`ledger/`](ledger/README.md) | the `Ledger` service, its rules, and a layer in memory; balances come from `balance/` |
| [`db/`](db/README.md) | the same service in a SQLite file |
| [`screen/`](screen/README.md) | state, messages, `update` and `draw`; no I/O |
| [`app/`](app/README.md) | the program: window, clock, file |
| [`web/`](web/README.md) | the same window in a browser (`bin/dx web`, tried by `bin/dx web-test`), on a ledger the browser stores and can save to a file |
| [`categories/`](categories/README.md) | categories, tags and merchants, with their panel and pickers (81 tests); not in the window yet |
| [`portfolio/`](portfolio/README.md) | trades, prices, holdings and their value, with a panel; not in the window yet |

**On Linux.** All four packages are ordinary workspace members, and `bin/dx linux` and CI check, lint
and test them like the rest. Nothing had to be kept out: tests use `ui`'s headless window, which needs
no system libraries. Only one step depends on the system: at the end of `ci.sh`, a Mac also builds
the program, because tests never link it.

This holds only where the headers of Wayland, XCB and xkbcommon are not all installed, as in our
container. `ui` compiles its Linux window when it finds the three together, and in Blood 0.0.19 that
fails (`shell_linux.c: error: GNU-style inline assembly is disabled`), which refuses every test of
`screen` and `app`. With only the packages we expect on GitHub's runner (XCB, FreeType and Fontconfig
headers) the tests pass; the runner itself has not been tried. If CI ever fails this way, remove
`libwayland-dev` or `libxkbcommon-dev` there.

**Size against Rails**, counted with `wc -l`, comments and blank lines included, tests left out:

| | Lines |
|---|---|
| New Blood: `ledger` 593, `db` 260, `screen` 1,032, `app` 223 | 2,108 |
| Ported Blood it uses: the forward half of `balance` 658, `format`, `money` and `currency` of `money` 350 | 1,008 |
| Rails: 28 model files 1,869, 10 controller files 533, 38 view and component files 1,447, 3 Stimulus controllers 693 | 4,542 |

Read this with care. The Rails files also do things this app does not: categories, valuations,
several currencies, linked accounts, sparklines, background syncs and Turbo updates. The
Rails count leaves out the schema, the `DS` components, styles, login and the servers it runs on. It
shows the order of magnitude, not a ratio. The file list is in [`notes/skeleton-size.md`](notes/skeleton-size.md).

## Contents

| Path | What it is | How it was checked |
|---|---|---|
| `fixtures/money.json` | 64 cases for the `Money` type (47 from Ruby tests, 17 from reading the implementation, marked `"origin"`) | Every case run against the real `lib/money*.rb` in plain Ruby: 0 mismatches. Ruby 4.0.7 was used, not the app's 3.4.4 |
| `fixtures/currencies.json` | USD, EUR, GBP, JPY, CAD from `config/currencies.yml` | Compared field by field |
| `fixtures/balance_forward.json` | 14 cases (19 runs with account variants) from `forward_calculator_test.rb` | Compared mechanically against the Ruby test file; an independent BigDecimal port passes all runs. Later reproduced case for case by `tools/oracle/balance_transcribe.rb` while the Ruby tests ran and passed |
| `fixtures/balance_reverse.json` | 10 cases (13 runs) from `reverse_calculator_test.rb` | Recorded while the Ruby tests ran and passed |
| `fixtures/balance_forward_oracle.json`, `fixtures/balance_reverse_oracle.json` | 337 ledgers through each calculator | Calculated by Rails, stored and read back from Postgres (`tools/oracle/balance_oracle.rb`) |
| `anchor/`, `spec/anchor.md`, `fixtures/anchor.json`, `fixtures/anchor_oracle.json` | Opening and current anchors, reconciliations, valuation names: 19 tests, 52 cases from the Ruby tests and 951 from Rails | Replayed and generated by `tools/oracle/anchor.rb`; see `anchor/README.md` |
| `income/`, `fixtures/income.json`, `fixtures/income_oracle.json`, `spec/income.md` | Income statement and category rules; 22 cases from the Ruby tests, 741 from Rails; 29 tests | Written and checked by Rails (`tools/oracle/income.rb`) |
| `fixtures/sheet.json`, `fixtures/sheet_oracle.json` | 14 cases from the balance sheet and chart tests, 644 from Rails, for `sheet/` (balance sheet and balance charts, 32 tests) | Written by `tools/oracle/sheet.rb`, which stops if Rails disagrees with a transcribed value |
| `rules/`, `fixtures/rules.json`, `fixtures/rules_oracle.json`, `spec/rules.md` | The transaction rules engine, 25 tests | 13 cases from the Ruby tests and 1,664 from running Rails (`tools/oracle/rules.rb`) |
| `fixtures/budget.json` | 1,056 cases for `budget/`: 6 from `budget_test.rb`, 1,050 from running Rails | Generated by `tools/oracle/budget.rb`, which stops if Rails disagrees with a transcribed test |
| `rates/`, `tools/currencies.rb`, `fixtures/currency_formats.json` | Exchange rates for the app (not a port): one service, SQLite and memory stores, all 179 currencies, fetching over TLS, adapters for the ported calculators; 60 tests | Laws and contract tests; the currency table and formatting against the running Rails app (`tools/oracle/currencies.rb`); see `rates/README.md` |
| `spec/money.md` | Behaviour a `Money` port must reproduce | Corrected against the code |
| `spec/balance_forward.md` | Forward calculator algorithm and the Postgres generated-column formulas | Corrected against the code |
| `spec/balance_reverse.md` | Reverse calculator algorithm, its undefined cases, how to regenerate the fixtures | Every rule has an oracle case |
| `spec/budget.md` | Budgets: allowed months, figures, donut segments, twelve surprises in the original | Every rule has an oracle case unless it says otherwise |
| `notes/blood-*.md` | What the Blood docs say about traps, FFI, decimal/pg/sql/json, and project workflow | Read from the docs only |

## Known gaps

- **The fixtures alone are weak for arithmetic.** `money.json` has no add, subtract, multiply or compare case with a fractional amount; those are covered only by the hand-written tests in `money/money_tests.blood`.
- **Blood's `decimal` rounds silently** (half-even) when a result needs more than 96 bits, about 28 significant digits.
- **`balance == end_balance` does not hold on every row** in Ruby or the port, despite `spec/balance_forward.md` (see `balance/README.md`).

- **Same-date valuations** have no tie-break in Ruby; its model refuses to create them, so no fixture
  covers them.
- **Division precision:** `Money / n` is cut at BigDecimal's working precision, which
  Blood's 96-bit `Decimal` (scale up to 28) cannot match digit for digit.
- **Dates are offsets from "today"** in the balance fixture; the harness supplies today.

Settled by running Rails (`fixtures/balance_forward_oracle.json`): each converted entry and holding
amount is rounded to 4 decimal places before summing, half away from zero; an opening anchor in a
foreign currency opens the account at its unconverted amount, and its day closes at the converted one.

## Trial steps

1. Done: read the Blood `traps` and `ffi` guide pages (`notes/`).
2. Done: export and verify test cases (`fixtures/`, `spec/`).
3. Done: `Money` (`money/`) and the forward calculator (`balance/`) ported and audited with mutation checks.
4. Done: `store/` round-trips `numeric(19,4)`, `date`, `uuid`, `jsonb`, timestamps and NULL through Blood's `sql.pg`, and writes balances the way the Rails materializer does.
5. Done: `money/` and `balance/` reworked to idiomatic Blood (services, refined types, contracts, property tests) and re-audited.
