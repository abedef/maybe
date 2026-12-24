# Blood porting trial

> **Experimental. Do not deploy this for anyone else or expose it to the internet.** It is a
> personal experiment built on Blood, a pre-alpha language. It deliberately uses Blood's TLS,
> cryptography and other packages that the Blood project itself calls unaudited and not for
> production, and it has had no security review. See [DECISIONS.md](DECISIONS.md).

A time-boxed test of whether the financial core of this app can be ported to
[Blood](https://blood-lang.org) (repository: `anomalyco/blood`, pre-alpha).

Status: eight Blood 0.0.19 packages pass 309 tests: `money/` with `money/laws/` (78), `balance/` forward and reverse calculators (71), `store/` PostgreSQL layer (33), `holding/` holdings engine (31), `transfer/` transfer matching (28), `series/` periods, trends and series (37) and `csvimport/` CSV import up to database writes (31). Fixtures in `fixtures/` come from the Ruby tests and from running the real Rails code through the scripts in `tools/oracle/` (`bin/dx rails`). Each package has its own README listing its API, the Blood features it uses and the differences from Ruby; each `spec/` file lists what was found in the Ruby original. Run `./ci.sh` here, or `bin/dx test` from the repository root, which also starts PostgreSQL; the `store` tests need `DATABASE_URL`.

[`serverproof/`](serverproof/README.md) (17 more tests) is not a port: it is the first Blood server and client run on Linux, with SQLite, TLS, login and a background job in one process, and its README holds the measurements.

## Contents

| Path | What it is | How it was checked |
|---|---|---|
| `fixtures/money.json` | 64 cases for the `Money` type (47 from Ruby tests, 17 from reading the implementation, marked `"origin"`) | Every case run against the real `lib/money*.rb` in plain Ruby: 0 mismatches. Ruby 4.0.7 was used, not the app's 3.4.4 |
| `fixtures/currencies.json` | USD, EUR, GBP, JPY, CAD from `config/currencies.yml` | Compared field by field |
| `fixtures/balance_forward.json` | 14 cases (19 runs with account variants) from `forward_calculator_test.rb` | Compared mechanically against the Ruby test file; an independent BigDecimal port passes all runs. Later reproduced case for case by `tools/oracle/balance_transcribe.rb` while the Ruby tests ran and passed |
| `fixtures/balance_reverse.json` | 10 cases (13 runs) from `reverse_calculator_test.rb` | Recorded while the Ruby tests ran and passed |
| `fixtures/balance_forward_oracle.json`, `fixtures/balance_reverse_oracle.json` | 337 ledgers through each calculator | Calculated by Rails, stored and read back from Postgres (`tools/oracle/balance_oracle.rb`) |
| `spec/money.md` | Behaviour a `Money` port must reproduce | Corrected against the code |
| `spec/balance_forward.md` | Forward calculator algorithm and the Postgres generated-column formulas | Corrected against the code |
| `spec/balance_reverse.md` | Reverse calculator algorithm, its undefined cases, how to regenerate the fixtures | Every rule has an oracle case |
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
