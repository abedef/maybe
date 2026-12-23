# Blood porting trial

A time-boxed test of whether the financial core of this app can be ported to
[Blood](https://blood-lang.org) (repository: `anomalyco/blood`, pre-alpha).

Status: `Money`, the forward balance calculator and a PostgreSQL layer are written in Blood 0.0.19 and pass 161 tests (`money/` with `money/laws/`: 78, `balance/`: 50, `store/`: 33). Each package has its own README listing its API, the Blood features it uses and the differences from Ruby. Run `./ci.sh` here, or `bin/dx test` from the repository root, which also starts PostgreSQL; the `store` tests need `DATABASE_URL`.

## Contents

| Path | What it is | How it was checked |
|---|---|---|
| `fixtures/money.json` | 64 cases for the `Money` type (47 from Ruby tests, 17 from reading the implementation, marked `"origin"`) | Every case run against the real `lib/money*.rb` in plain Ruby: 0 mismatches. Ruby 4.0.7 was used, not the app's 3.4.4 |
| `fixtures/currencies.json` | USD, EUR, GBP, JPY, CAD from `config/currencies.yml` | Compared field by field |
| `fixtures/balance_forward.json` | 14 cases (19 runs with account variants) from `forward_calculator_test.rb` | Compared mechanically against the Ruby test file; an independent BigDecimal port passes all runs. The Rails suite itself was not run |
| `spec/money.md` | Behaviour a `Money` port must reproduce | Corrected against the code |
| `spec/balance_forward.md` | Forward calculator algorithm and the Postgres generated-column formulas | Corrected against the code |
| `notes/blood-*.md` | What the Blood docs say about traps, FFI, decimal/pg/sql/json, and project workflow | Read from the docs only |

## Known gaps

- **The fixtures alone are weak for arithmetic.** `money.json` has no add, subtract, multiply or compare case with a fractional amount; those are covered only by the hand-written tests in `money/money_tests.blood`.
- **Blood's `decimal` rounds silently** (half-even) when a result needs more than 96 bits, about 28 significant digits.
- **`balance == end_balance` does not hold on every row** in Ruby or the port, despite `spec/balance_forward.md` (see `balance/README.md`).

- **Per-item rounding is unconfirmed.** Converted entry and holding amounts appear to be
  rounded to 4 decimal places before summing (`sync_cache.rb:24`, `:37`). No fixture
  exercises this, and confirming it needs a real Rails run.
- **Same-date entry order** has no tie-break in Ruby and no fixture covers it.
- **Division precision:** `Money / n` is cut at BigDecimal's working precision, which
  Blood's 96-bit `Decimal` (scale up to 28) cannot match digit for digit.
- **Dates are offsets from "today"** in the balance fixture; the harness supplies today.

## Trial steps

1. Done: read the Blood `traps` and `ffi` guide pages (`notes/`).
2. Done: export and verify test cases (`fixtures/`, `spec/`).
3. Done: `Money` (`money/`) and the forward calculator (`balance/`) ported and audited with mutation checks.
4. Done: `store/` round-trips `numeric(19,4)`, `date`, `uuid`, `jsonb`, timestamps and NULL through Blood's `sql.pg`, and writes balances the way the Rails materializer does.
5. Done: `money/` and `balance/` reworked to idiomatic Blood (services, refined types, contracts, property tests) and re-audited.
