# store

Reads and writes this app's money data in PostgreSQL with exact decimals, and syncs an account the
way the Rails materializers do: load its ledger, calculate its holdings and balances with the
`holding` and `balance` packages, save both. It uses Blood's own `sql`, `sql.pg`, `pg` and `decimal`
packages (blood 0.0.19) against PostgreSQL 16.16.

Specification of the materializers: `../spec/materialize.md`. This README has two parts: the
materializers first, then what the first version of the package found out about Postgres from Blood
(its test and toolchain numbers are of that version).

## Materializers

```blood
provide { sql.pg.Open(config), money.Currencies.File("currencies.json"), balance.Calendar.Utc } {
    let report = store.sync_account(account_id, now)?
    report.holdings.upserted   // rows written; report.balances.purged, ...
}
```

| Item | What it is |
|---|---|
| `sync_account(id, now) -> Report` | `Account::Syncer#perform_sync` without the market data import: picks the strategy from the account's link |
| `materialize_account(id, strategy, now) -> Report` | `Balance::Materializer`: holdings, balances and, forward only, the account's two amounts, in one transaction |
| `materialize_holdings(id, strategy, now) -> Materialized` | `Holding::Materializer` alone |
| `materialize(id, rows, now) -> Materialized` | The saving half for balance rows you already have, forward |
| `Strategy` | `Forward`, `Reverse`; `account.strategy()` |
| `Report { holdings, balances }`, `Materialized { upserted, purged }` | How many rows |
| `LedgerError` | `NoAccount { id }`, `Missing { column }`, `UnknownKind { column, name }`, `UnusableRate { from, to, date, rate }` |
| `Holding`, `Holding.for_account(id)` | The table's rows, every currency, oldest first |
| `Holding.upsert_all(id, currency, rows, now)`, `Holding.purge_stale(id, first_day)` | One statement each |

They need `sql.Db`, `balance.Calendar` (asked once per sync) and `money.Currencies`, and fail
`sql.Error`, `std.Overflow`, `LedgerError` or `money.UnknownCurrency`. After a failure nothing has
changed. Inside a caller's transaction they take part in it.

The ledger is loaded before anything is calculated, because the calculators' price and rate services
cannot fail and a query can. A sync sends 13 statements and one per day of balances, the latter in one
round trip, however many entries, securities or prices there are. (Rails sends one query per security for prices and
one per foreign amount for rates.) Ten years of ten securities, 5,000 trades and 36,410 prices, all
in a foreign currency, take 1.1 to 1.5 s in an unoptimised build, most of it saving 36,410 holdings.

Files: `materialize.blood` (the steps), `ledger.blood` (loading), `holdings.blood`, `balances.blood`,
`accounts.blood`, `entries.blood` (tables), `types.blood` (column types), `schema.blood`.

### Tests

- `materialize_fixture_tests.blood`: 581 accounts and 917 syncs run by Rails, in two files. After each
  sync every column of every row of both tables is compared as text, generated columns included, with
  which rows were kept, which were written and whether the account was: 5,681 balances, 8,421 holdings,
  183,724 values, all pinned. `materialize_edges.json` (239 of the accounts) came later, from a review:
  spelling and blankness of codes and names, prices no day uses, rounding ties, long rates, extreme
  amounts, leap days and year ends, up to four syncs in a row. An account next door and all other tables must not change; a failed sync must leave
  nothing behind. Also the 4 cases of the Ruby tests, and a comparison of `schema.blood` with what
  Postgres says of the Rails tables: 104 columns, their types, defaults and generated expressions,
  unique indexes and foreign keys.
- Five cases are refused here and not by Rails; they are listed with reasons, and must fail as listed
  and change nothing (differences 1, 2 and 9).
- `materialize_tests.blood`: what each failure carries, the number of statements, a sync inside a
  caller's transaction, ties, and three laws over generated ledgers: a forward sync does not depend on
  what was saved before and repeats exactly; after it the account equals its newest balance and nothing
  stale is left; a reverse sync writes no account and loses no holding.
- `../tools/oracle/materialize_interop.sh` (needs the Rails container, not part of the gate): Rails makes
  36 ledgers in its own tables, twice; each side syncs one copy, the results are equal, Rails reads
  Blood's rows through its models, then each syncs the other's copy. Equal again, 2,810 rows, none replaced.

### Differences from Ruby

1. **Rates of zero or less are refused** (`UnusableRate`) where Rails multiplies by them: `balance.Rate`
   must be positive and `money.Rate` not negative. A zero rate for a price is used, as in Rails. Only
   stored rates between a currency of the ledger and the account's, on the days in question, are read;
   but a bad rate of today for a trade or holding whose price is hidden by a market price still stops the
   sync, where Rails never looks at it.
2. **Every trade's currency is checked**, also when a market price hides the trade's own.
3. **No rate or price is fetched** from a provider, and no market data import runs first.
4. **`created_at` of a new row is `now`**, like its `updated_at`. Rails leaves it to Postgres's clock. The
   account's `updated_at` is `now` too, where Rails reads the clock again.
5. **Today is asked for once.** Rails asks many times, and a sync over midnight can mix two days.
6. **Ties** that Rails leaves to Postgres go to the row saved first (two prices or two holdings of a
   security on one day in different currencies).
7. **`materialize`**, for given rows, does not check the account's name; the others do, as `update!` does.
8. An overflow while adding up (beyond 28 digits) is `std.Overflow`; one in a column is
   `sql.Error.Decode`, Postgres's 22003. Rails has one error for both.
9. **A rate with more than 28 significant digits** is `sql.Error.Decode`: `decimal.Decimal` cannot hold it
   and nothing here rounds what it reads. `exchange_rates.rate` has no limit, and Rails uses every digit.
10. **Of what `account.update!` validates only the name and the currency are checked** (not NULL, not
    white space alone). Rails also refuses to save a forward sync of an account whose `accountable_id` is
    NULL or whose `status` is not one of the four it knows.

The surprises in the Ruby itself, all reproduced, are in the specification: foreign holdings counted
twice, reverse syncs that feed on their own output, stale holdings that no sync removes.

### Blood features used and not used

Used: services for the clock, currencies and database; private layers (`StoredPrices`, `StoredRates`)
that serve loaded rows to the calculators; typed failures with payloads; `sql"..."` parameters,
`@derive(sql.Row)`, `sql.tx` with `sql.InTx`; `sql.QueryBudget` to count statements in a test; seeded tests.

Not used: `sql.insert_many` (no `ON CONFLICT`); tape tests and `verify` (they run on the VM, which has no
network, so the laws are plain seeded tests without shrinking); refined types and contracts of its own (the
rows arrive with those of `balance` and `holding`).

### Blood problems met

1. **A service that cannot fail cannot be backed by a database.** `balance.ExchangeRates.find` has no `fails`
   row and a layer may not widen one, so a layer cannot run a query and pass on `sql.Error`. Hence the
   loading up front. A service meant for a database layer should declare a failure.
2. **`for` and comprehensions do not walk a `view Vec`.** `[p for p in found if ...]` with `found` from
   `Map.get_view`: ``found `view std.Vec<holding.Price>`; a `for` walks an array, a slice, a `Vec` or an
   `Iter` ``. `found.view_of()` works.
3. **A `main` turns a library into an application for the linter.** With `pub fn main` in this package,
   `blood lint` reported eight public functions as `unwired_export` ("built and never wired in"). The
   command-line tool was dropped and the interop script drives a test instead.
4. **No way to skip a test.** The interop test must do something useful when its database is not there, so
   it runs the same steps in the sandbox.
5. **No array parameters.** `pg` encodes `int[]` and `text[]` only. Dates, numbers and UUIDs go as a `text[]` that the
   statement casts (`$days::date[]`); see `List` in `types.blood`.
6. **A `catch` pattern cannot name an error type as a whole**: `sql.Error => ...` for an enum error is
   ``a bare `sql.Error` is no variant of the matched type``. List the variants or use `_`.
7. `sql.Error.Decode` stands for "number too large" and "cannot read this value" (item 8 below); the
   fixture test asks `last_server_error()` for the code.

### Toolchain

| Command | Result |
|---|---|
| `blood lint store` | 0 findings |
| `blood lint --dead store` | 2, the two `bench_*` functions; everything else is used by tests only, since no app calls this package yet |
| `blood map --smells store` | Highest complexity 8, `calculate_holdings` |
| `blood test store --guard`, `--asan`, `--release` | 51 passed each |
| `blood test store/materialize_tests.blood --seeds 0:60` | the three laws pass |
| `blood test store --slowest 5` | The three oracle tests, 15 to 18 s each on a machine with a load of 65; all 342 cases took about 10 s together on a quieter one. They are split because the runner stops a test at 60 s (30 s with `--release`) |
| `blood bench store` | The two codec benchmarks, unchanged. The sync itself waits on Postgres; its time is above |

Mutation check: 104 one-line changes to `materialize.blood`, `ledger.blood`, `holdings.blood`,
`balances.blood`, `accounts.blood` and `schema.blood` (each
condition, sort order, `SET` line, purge bound and rate or price lookup). Every one fails at least one test.

# The Postgres layer

## Public API

Everything that touches the database declares `needs { sql.Db }` and `fails { sql.Error }`. The
caller supplies the database with a `provide` block; nothing in this package opens a connection.

```blood
provide { sql.pg.Open(config) } {
    let account = store.Account.insert(store.NewAccount { family_id, name: "Checking", accountable_type: "Depository", currency: "USD" }, now)?
    let rows = balance.calculate(ledger, entries, holdings, rates, today)?
    let done = store.materialize(account.id, rows, now)?
    let stored = store.Balance.for_account(account.id, "USD")?
    stored[0].end_balance.value   // decimal.Decimal, computed by Postgres
}
```

Column types (`types.blood`). Each is a one-field wrapper that implements `sql.FromVal`,
`sql.ToVal` and `sql.Param`, so it works as a `@derive(sql.Row)` field, inside `Option<T>`, and as
a `$name` hole in `sql"..."`:

| Type | Field | Constructors |
|---|---|---|
| `store.Numeric` | `value: decimal.Decimal` | `Numeric.parse(str)` |
| `store.Date` | `value: pg.Date` | `Date.from_ymd(y, m, d)`, `Date.from_days(i64)`, `Date.parse(str)`; `d.days()` |
| `store.Uuid` | `value: pg.Uuid` | `Uuid.parse(str)` |
| `store.Jsonb` | `value: pg.Jsonb` | `Jsonb.parse(str)` |
| `store.Timestamptz` | `value: pg.Timestamptz` | `Timestamptz.parse(str)` |
| `store.Timestamp` | `micros: i64` | `Timestamp.parse(str)`; `t.to_text()` |

Every constructor fails `sql.Error.Decode` on bad input, except `Date.from_days`, which fails
`sql.Error.Usage` outside the years 1 to 9999. `Timestamp` and `Timestamptz` have public fields, so
one outside those years can be built; binding it as a parameter fails `sql.Error.Usage`, because
Postgres would store it and nothing here could read it back.

Rows and queries:

- `store.migrate() -> u64`: creates the nine tables of `schema.blood` through `sql.migrate`. Returns 9
  the first time and 0 after. For tests only: Rails owns the real schema.
- `store.Account`, `store.NewAccount`, `Account.insert(new, now) -> Account`,
  `Account.find(id) -> Option<Account>`.
- `store.Entry`, `store.NewEntry`, `Entry.insert(new, now) -> Entry`,
  `Entry.for_account(account_id) -> Vec<Entry>` (oldest first; same-day entries by `created_at`,
  then by `id`, which is random).
- `store.Balance` (includes the four generated columns),
  `Balance.for_account(account_id, currency) -> Vec<Balance>`,
  `Balance.upsert_all(account_id, rows: [balance.Row], now) -> i64`,
  `Balance.purge_outside(account_id, oldest, newest) -> i64`. `upsert_all` is all or nothing even
  outside a transaction. It overwrites every amount and `updated_at` of an existing row and keeps
  its `id` and `created_at`.
- `store.materialize(account_id, rows: [balance.Row], now) -> Materialized`: the forward path of
  `Balance::Materializer#materialize_balances` without holdings. One transaction: upsert on
  `(account_id, date, currency)`, delete balances outside the calculated date range, copy the
  newest `end_balance` and `end_cash_balance` onto the account (the newest balance in the
  account's own currency; zero if there is none).

Where `materialize` differs from the Ruby, or matches it in a way worth knowing:

- Like `account.update!`, the account row is written only when one of the two amounts changes, so
  a sync that changes nothing leaves `accounts.updated_at` alone, as Rails does.
- `updated_at` on the account is the caller's `now`, the same instant the balances get. Rails
  reads the clock a second time.
- Two rows for the same date and currency in one call are both applied and the later one wins.
  Rails sends one statement, which Postgres refuses (SQLSTATE 21000). The calculator emits one row
  per date, so this only matters to a caller that builds rows by hand.
- With no rows nothing is purged, as in Ruby (`date < NULL OR date > NULL` matches nothing).
- The purge covers every currency of the account, as in Ruby, and no other account.

Two conventions the caller must know:

- `balance.Row.date` is read as **days since 1970-01-01**. The `balance` package accepts any day
  numbering; this package fixes one.
- The current time is a parameter (`now: Timestamp`), not `std.sys.Clock`. The pool reads
  `std.sys.Clock` for its timeouts, so a test cannot fix the clock for the store alone, and the
  tests assert `created_at` and `updated_at` exactly.

## How to run

```sh
export DATABASE_URL='postgres://postgres:postgres@127.0.0.1:15708/blood_dev'
blood test store            # 51 tests; run it from `bin/dx test`, or after `eval "$(bin/dx env)"`
blood lint store            # ok: 0 lint findings
blood bench store           # two codec benchmarks
```

Without `DATABASE_URL` every database test fails with
`DATABASE_URL is not set: export the URL of the Postgres server to test against`.

Tests are safe to run beside other checkouts on the same server. Each test opens one connection
and sets `search_path` to `pg_temp`, so every table it creates is a temporary table in that
session's private schema. Postgres drops it when the connection closes, whether the test passed,
failed or crashed. Nothing is ever created in `public`. One test checks this from a second
connection.

## Postgres types

"Out of the box" means `@derive(sql.Row)` and `sql"..."` handle it with no code in this package.

| Postgres type | Blood type | Out of the box | How it maps |
|---|---|---|---|
| `numeric(19,4)` | `decimal.Decimal` in `store.Numeric` | No | Text both ways. Decoded with `Decimal.parse_exact`, sent tagged with the numeric OID. Exact, scale 4 kept. |
| `date` | `pg.Date` in `store.Date` | No | `pg.Date.parse` / `to_text`. Years 1 to 9999. |
| `uuid` | `pg.Uuid` in `store.Uuid` | No | `pg.Uuid.parse` / `to_text`. Lowercase out, either case in. |
| `jsonb` | `pg.Jsonb` in `store.Jsonb` | No | Validated text. Postgres reorders keys and respaces, so compare parsed values, not input text. |
| `timestamptz` | `pg.Timestamptz` in `store.Timestamptz` | No | Microseconds since the epoch. Correct in a non-UTC session (tested with `Asia/Kolkata`). Years 1 to 9999. |
| `timestamp` (Rails `datetime`) | `store.Timestamp` | No, and `pg` has no type for it | Appends `Z` and reuses `pg.Timestamptz.parse`; strips the `Z` to send. Microseconds kept. Years 1 to 9999; unchanged by the session zone (tested with `America/New_York`). |
| `text`, `character varying` | `str` | Yes | |
| `boolean` | `bool` | Yes | |
| `integer` | `i32` | Yes | Range-checked on decode. |
| NULL in any of the above | `Option<T>` | Yes, once `T` maps | A NULL read into a non-`Option` field fails `sql.Error.Decode`. |
| generated columns | same as the column type | Yes for reading | They cannot be written; `@derive(sql.Table)` does not know that (below). |

Each wrapper is sent as text tagged with its own type OID (numeric 1700, date 1082, uuid 2950,
jsonb 3802, timestamp 1114, timestamptz 1184). One test pins those OIDs without a database and
another asks Postgres for `pg_typeof` of each parameter. The tag matters: a `Jsonb` sent as `json`
still inserts, but `doc = $doc` then fails because `json` has no equality operator.

**Why the wrappers.** `sql.pg` returns every value that is not a bool, integer, float or bytea as
`sql.Val.Text`. `decimal.Decimal` and the `pg` value types do not implement `sql.FromVal` or
`sql.ToVal`, and the orphan rule stops this package from adding those impls. `types.blood` is
about 200 lines, written once.

**What Postgres does with more than 4 decimal places.** It rounds to the column's scale, ties
away from zero: `2.50005` is stored as `2.5001`, `-2.50005` as `-2.5001`, `0.00025` as `0.0003`.
A value that needs a 20th digit after rounding (`1000000000000000`, or
`999999999999999.99995`) is refused with SQLSTATE 22003 `numeric field overflow`; nothing is
truncated. To predict the stored value in Blood use
`round_dp_with(4, .HalfAwayFromZero)`. Plain `round_dp(4)` rounds half to even and gives `0.0002`
for `0.00025`. I verified what Postgres does with the value it receives. I did not run Rails, so
whether ActiveRecord rounds before sending is unverified.

**Decimal range.** `numeric(19,4)` always fits `decimal.Decimal` (19 digits against about 28).
An unconstrained `numeric`, such as `exchange_rates.rate`, may not. This package then fails
`sql.Error.Decode` rather than round: `NaN`, a 33-digit value and a 32-place fraction are all
refused in the tests.

## Obstacles

Exact text from blood 0.0.19.

1. **No impl for foreign types.** `impl sql.FromVal for decimal.Decimal` is refused:
   `[check] rejected orphan_impl: impl defines neither the trait nor an uncovered local type in this package (store.sql_FromVal_for_decimal_Decimal)`.
   Deriving a row with a `decimal.Decimal` field gives
   `[check] rejected trait_impl: no impl of `sql.FromVal` for `decimal.Decimal` (store.Row_for_Probe)`
   with the hint ``write `impl sql.FromVal for decimal.Decimal { ... }` ``, which is the impl the
   orphan rule refuses.
2. **`ci.sh` fails at the lint step.** See [ci.sh](#cish).
3. **A failed `assert` skips cleanup.** In a native test a failed `assert` ends the test without
   running `defer` or a layer's `defer`. My first harness created a schema per test and dropped
   it in a layer `defer`; every failing test left its schema on the shared server (15 of them
   before I noticed; I dropped them). A failure through `?` does run cleanup. This is why the
   harness now uses the session's temporary schema.
4. **No `search_path`, no connect hook.** `pg.Config` has no `options` field and
   `Config.from_url` rejects it: `Error.Config { 0: unknown PostgreSQL URL parameter 'options' }`.
   The pool has no on-connect callback. Unqualified table names can only be redirected with
   `SET search_path` on a session, which is why the tests use a pool of one connection. An app
   that needs a non-default schema on every pooled connection has no supported way to get it.
5. **A helper cannot provide a service to its closure.** `in_sandbox() { ...sql... }` with the
   `provide` inside the helper is refused:
   ``[check] rejected service_wiring: this call needs `sql.Db`, which the enclosing definition does not hold``.
   A layer argument is checked the same way, so `provide { std.sys.Host, sql.pg.Open(one_connection()?) }`
   is refused (`needs `std.sys.Env``) and each test nests two `provide` blocks.
6. **A layer `let` needs a type.** `let schema = create_sandbox()?` inside a layer:
   ``[load] rejected syntax_error: expected `:`, found `=` ``.
7. **`errdefer` cannot guard a linear value that is later moved.**
   `errdefer sql.Batch.discard(move batch)` followed by `sql.Batch.run(move batch)`:
   ``[access] rejected use_after_move: use of moved value `batch` (moved at expr 6) — `.clone()` `batch` before moving it``.
   `upsert_all` builds every statement first so nothing can fail while the batch is open.
8. **Error mapping is coarse.** `sql.Error` is a payload-free enum. Numeric overflow on a write
   (22003) arrives as `sql.Error.Decode`. A missing database (3D000) arrives as
   `sql.Error.Internal`. `sslmode=require` against this server arrives as `sql.Error.Connection`
   with no detail; only `pg.connect` directly says `Error.Tls { 0: server refused SSL/TLS connection }`.
   The server's SQLSTATE, message and constraint name are on `sql.pg.Pg.last_server_error()`,
   which is one slot per pool that concurrent errors overwrite.
9. **An uncaught failure in a test is not named.** A test that ends on `?` prints
   `returned error unknown (tag 3), propagated by '?' or 'fail'`, with no error type or variant.
10. **`@derive(sql.Table)` does not fit these tables.** It compiles with the wrapper types and
    its read helpers work (`T.cols()`, `T.find(id)`). `T.insert` writes every field including
    generated columns, which Postgres refuses with SQLSTATE 428C9, surfaced as `sql.Error.Usage`.
    There is no attribute for a generated or database-defaulted column. `T.create_table_sql`
    emits `TEXT` for every wrapper type.
11. **`sql.migrate` and Rails share a table name.** `sql.migrate` keeps
    `schema_migrations (version, name, checksum)`. Rails has `schema_migrations (version)`. I
    did not run them against one schema; do not.
12. **`sql.insert_many` has no `ON CONFLICT`.** The upsert is one statement per row, queued in a
    `sql.Batch` and sent in one round trip.
13. **A borrowed view from a helper does not pass through a non-`Copy` result.**
    `Jsonb.parse(text_of(v)?)?` in `from_val`:
    `[access] rejected view_escapes: borrowed view (borrowed at expr 3)`. The five `Copy`
    wrappers accept the same line; `Jsonb` needs `.to_owned()` first.
14. **Adding the packages needs grants.** `blood pkg add sql.pg` stops with
    `pkg: authority approval required (no files modified)` and prints the lines to paste. Pasting
    all of them fails with `pkg: ./workspace.blood: 8:9: 'grants' names 'tls' twice`; two grants
    were enough (they are in `../workspace.blood`).
15. **A tape test cannot cover these codecs, and blocks four test modes.** A
    `test "..." (seed: u64, mut t: std.Tape)` runs only on the VM, and the VM refuses
    `pg.Timestamptz.to_text`: `refused ...: host effects require native execution` (the `pg.Date`
    and `decimal` codecs do run there). Worse, with one tape test in the package,
    `blood test store --release`, `--guard`, `--asan` and `--ubsan` each end
    `refused=1` and exit 2 (`tape, search and trace require VM execution`). The two round-trip
    property tests here are therefore plain seeded tests, `test "..." (seed: u64)` with
    `std.rand.seeded(seed)`: eight seeds by default, more with `--seeds`.
16. Small ones: `blood map --sig 'sql.*'` fails with `'store/' matched no files` until the
    package has a source file. The `pg` README says `Conn.connect`; the function is `pg.connect`.
    `std.text.show(sql.Error.Decode)` is `"Error.Decode"`. `dbg(x)` on a type without `Show` is
    refused as a bare `type_mismatch` with no explanation.

Not an obstacle: connecting. `Config.from_url` plus `sql.pg.Open` connected on the first try with
SCRAM-SHA-256 over plain TCP (`sslmode=prefer` falls back when the server answers `N`).

## Not tested

- **TLS.** This server has `ssl = off`. `sslmode=require` fails as described above. No TLS
  handshake was exercised, and the `pg` and `tls` packages call their own TLS and SCRAM crypto
  "early pre-alpha and unaudited. Do not use them in production."
- More than one connection, concurrent transactions, pool exhaustion, PgBouncer.
- Large result sets and network latency. The benchmarks cover the text codec only.
- Linux. Everything ran on macOS arm64.
- IPv6. The `pg` README says it dials IPv4 only.

## Toolchain

| Command | Result |
|---|---|
| `blood check` | `ok: check` |
| `blood lint money balance store` | `ok: 0 lint findings` |
| `blood lint` (bare) | 9 advice findings, all in the `tls` dependency |
| `blood lint --fix --dry-run store` | `ok: 0 lint findings`, nothing to fix |
| `blood lint --dead store` | `total: 2 dead`, the two `bench_*` functions (0 once they are named with `--entry`); 42 definitions only tests use. |
| `blood map --smells store` | `zero_prod_callers` lists every public function: true, no app calls this package yet. `max_cc=4` (`Balance.upsert_all`). |
| `blood map --hotspots store` | Most-used definitions are `Uuid` (20 callers) and `Timestamp` (17). Highest complexity 4. |
| `blood show --callers store.materialize` | Tests only. `Balance.upsert_all` has one production caller, `materialize`. |
| `blood test store --guard`, `--asan`, `--ubsan`, `--release` | 33 passed each |
| `blood test store --slowest 5` | Slowest is the fixture test, about 320 ms; the rest are under 200 ms |
| `blood bench store` | Parse one numeric cell 6.9 ns; encode one numeric parameter 52 ns |
| `BLOOD_NO_VERDICT_CACHE=1 blood test` | `passed=94 failed=0` (money 41, balance 20, store 33) |

**Mutation check.** The tests were checked by breaking the code one line at a time: 75 changes in
all, across the codecs (parser, type OIDs, range limits, the `Z` trick), the SQL (swapped columns,
each `SET` line of the upsert, the purge condition and its account scope, sort orders, the
currency filters, the zero fallback, the transaction), the schema (a sign in a generated column,
a column's scale, the unique index, a default, the two foreign keys) and the sandbox layer. Every
one now fails at least one test.

The first version of the suite (22 tests) let 14 of the first 44 through. An independent audit
added the tests that catch them: `Date.from_days` at both ends of its range; the wire type of
each wrapper; same-day entry order; an upsert that changes every column of an existing row; a
purge that must not reach another account; an account with a newer balance in another currency
and one with none in its own; `for_account` by currency; column scales, defaults and the
`ON DELETE CASCADE` on `balances`. The same audit found three things in the code: the account row
was rewritten, and its `updated_at` moved, on every sync even when nothing changed; a timestamp
outside the years 1 to 9999 could be written but never read back; and `Entry.for_account` was
documented as returning same-day entries in insertion order, which it does not promise.

### ci.sh

`../ci.sh` exits 1 at its lint step. It requires bare `blood lint` to print
`ok: 0 lint findings`. As soon as workspace code reaches the `tls` package, which every use of
`pg` does, `blood lint` also reports that dependency's own findings:

```
tls.Cert: advice lint[large_copy_struct] (tls.Cert): `@derive(Copy)` struct `tls.Cert` is 120 bytes (limit 64 bytes)
```

There are nine, all in `tls`, none fixable from here. A two-line project that calls
`tls.TrustStore.from_pem` reproduces it. `check` and the full uncached test run pass.

Nothing outside this folder was changed to make the gate green; it needs a decision at the
workspace root. Both fixes were run end to end in a throwaway copy of the workspace, and both end
`ok listed=0 picked=94 executed=94 passed=94 failed=0 skipped=0 refused=0`:

1. Have `ci.sh` lint the members by name: `blood lint money balance store`. It prints
   `ok: 0 lint findings`, every rule stays on for our own code, and the list needs a new name
   when a package is added.
2. Add this file at the workspace root:

   ```json
   {"allow": ["large_copy_struct", "unmarked_copy", "unused_fails"]}
   ```

   The allow list is global: it also silences those three rules in `money`, `balance` and `store`.

`blood-lint.json` is only read from the workspace root (a copy in this folder is ignored), and
there is no per-package form.

## Is this layer ready to build an application on?

For the trial's question, yes: Blood can read and write this app's money data exactly, and the
code to do it is small (about 620 lines of library, 1,490 of tests).

For a production application, not yet:

- The vendor says the TLS and SCRAM code is unaudited and not for production. A managed Postgres
  that requires TLS depends on it.
- Every non-trivial column type needs a hand-written wrapper, and `timestamp` has no library type
  at all.
- Failures lose their detail on the way up (item 8), which will hurt in operations.
- Schema selection, generated columns in `sql.Table`, and upserts in bulk helpers are missing.
- Blood is pre-alpha with no compatibility promise; this was written against 0.0.19 only.

What worked better than expected: the first connection, exact decimals with no float anywhere,
`sql"..."` parameters, transactions that roll back on any failure, the `provide` layering
(the sandbox is a four-line layer that forwards `sql.Db`), and one-round-trip batches.
