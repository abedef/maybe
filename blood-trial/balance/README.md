# balance

> **After the merge into the workspace** (supersedes anything below that says otherwise):
> `../ci.sh` now lints our own packages by name (`blood lint money money.laws balance store`),
> so dependencies that fail Blood's lint (`verify`, `tls`) no longer block the gate. `ci.sh`
> passes with 161 tests across the workspace. `verify` is a test dependency again and `forward/model_tests.blood` is loaded and runs in `ci.sh`.

The forward balance calculator (`Balance::ForwardCalculator#calculate` in the Ruby app) in Blood:
one balance row per day, walking forward from an account's opening date to its last entry or
holding. Amounts are `decimal.Decimal`. Dates are day numbers (`i64`) in any numbering the caller
likes, as long as consecutive days differ by 1.

Specification: `../spec/balance_forward.md`. Test cases: `../fixtures/balance_forward.json`.

Everything from outside the program is a service: today's date is `Calendar`, exchange rates are
`ExchangeRates`. `forward` names both in `needs`; a `provide` block supplies a layer for each.
`forward_at` is the same calculation from data alone.

## Layout

| File | What it holds |
|---|---|
| `account.blood` | `AccountKind`, `Classification`, `Composition`, `FlowsFactor`, `Account` |
| `ledger.blood` | `EntryKind`, `Entry`, `Holding`, `Scale`, `SCALE` |
| `rates.blood` | `Rate`, `Quote`, the `ExchangeRates` service and its layers |
| `calendar.blood` | the `Calendar` service and its layers |
| `row.blood` | `Row` and the Postgres generated columns |
| `forward/forward.blood` | `forward`, `forward_at` |
| `forward/bench.blood` | benchmarks for `blood bench` |
| `*_tests.blood`, `forward/*_tests.blood` | tests (see below) |

## Public API

```blood
let account = balance.Account { kind: balance.AccountKind.from_name("Depository")?, currency: "USD" }

// With services: the caller's layers say what day it is and where rates come from.
provide { balance.Calendar.Utc, balance.ExchangeRates.Memory(quotes) } {
    let rows = balance.forward(account, entries, holdings)?
}

// From data alone.
let rows = balance.forward_at(account, entries, holdings, quotes, today)?
```

- `balance.forward(account: Account, entries: [Entry], holdings: [Holding]) -> Vec<Row> needs { Calendar, ExchangeRates } fails { std.Overflow } ensures { rows => is_daily(rows) }`
  returns one `Row` per day, in date order. The `ensures` clause checks on every call that each
  row is dated the day after the one before it.
- `balance.forward_at(account, entries, holdings, quotes: [Quote], today: i64) -> Vec<Row> fails { std.Overflow }`
  is `forward` under `Calendar.Fixed(today)` and `ExchangeRates.Memory(quotes)`.
- `service Calendar { fn today() -> i64 }`. Layers: `Calendar.Fixed(day)` (every day is `day`) and
  `Calendar.Utc` (the UTC date of `std.sys.Clock`, in days from 1970-01-01, as
  `std.time.days_from_civil` counts). `forward` asks at most once, and only when the ledger has
  no entries.
- `service ExchangeRates { fn find(from: str, to: str, date: i64) -> Option<Rate> }`. Layers:
  `ExchangeRates.Memory(quotes)` (the first quote for the pair on exactly that date; codes
  compare without regard to ASCII case) and `ExchangeRates.Empty` (no rate for anything).
- `Rate` is a rate that is more than zero. `Rate.new(value: Decimal) -> Rate fails { NonPositiveRate }`
  is the only way to make one; its field is `priv`. `rate.value()` reads it and
  `rate.convert(amount)` multiplies and rounds once to `SCALE` places, half away from zero.
  `Quote { from, to, date, rate: Rate }` is a rate for one pair on one day.
- `Account { kind: AccountKind, currency: str }` with `classification()`, `composition()` and
  `flows_factor()`.
- `AccountKind`: `Depository`, `CreditCard`, `Property`, `Vehicle`, `OtherAsset`, `Loan`,
  `OtherLiability`, `Investment`, `Crypto`. `AccountKind.from_name(str)` reads the Ruby
  `accountable_type` name and fails `UnknownAccountKind { name }` for anything else.
  `Classification` is `Asset` or `Liability`. `Composition` (Ruby's `balance_type`) is `Cash`,
  `NonCash` or `Investment`.
- `FlowsFactor` is `i64 where self == 1 || self == -1`: `1` for an asset, `-1` for a liability.
- `Entry { kind: EntryKind, date: i64, amount: Decimal, currency: str }`. `EntryKind` is
  `OpeningAnchor`, `CurrentAnchor`, `Reconciliation` (valuations: the amount is the balance),
  `Transaction` or `Trade` (the amount is quantity times price, positive for a buy).
  `EntryKind.from_name(str)` reads the snake_case names and fails `UnknownEntryKind { name }`.
- `Holding { date, amount, currency }`.
- `Row` has `date`, `currency`, `balance`, `cash_balance`, `start_cash_balance`,
  `start_non_cash_balance`, `cash_inflows`, `cash_outflows`, `non_cash_inflows`,
  `non_cash_outflows`, `net_market_flows`, `cash_adjustments`, `non_cash_adjustments` and
  `flows_factor: FlowsFactor`. It derives `Eq` and `Show`.
- The Postgres generated columns are methods of a row, each failing `std.Overflow`:
  `row.start_balance()`, `row.end_cash_balance()`, `row.end_non_cash_balance()`,
  `row.end_balance()`.
- `Scale` is `u8 where self <= decimal.Decimal.MAX_SCALE`; `balance.SCALE: Scale` is 4, the
  number of decimal places kept.

Names changed from the first port: `calculate(account, entries, holdings, rates, today)` is now
`forward_at(account, entries, holdings, quotes, today)`; the old `Rate { from, to, date, rate }`
is `Quote`, and `Rate` is the validated number inside it; `BalanceType` and `balance_type()` are
`Composition` and `composition()`; `UnknownAccountType {}` and `UnknownEntryType {}` are
`UnknownAccountKind { name }` and `UnknownEntryKind { name }`.

## Running

```sh
cd blood-trial
./ci.sh                         # check, lint with zero findings, every test: passed=88 failed=0
blood test balance              # this package only: passed=47 failed=0
blood test balance/forward/laws_tests.blood --seeds 0:400   # the laws on 400 seeds each
blood test --replay 'bt1_...' --engine vm                   # rerun a failing ledger from its token
blood bench                     # bench_forward_year, bench_forward_decade
```

## Tests

- `fixture_tests.blood` reads the fixture through `std.sys.Fs` (provided as `std.sys.SystemFs`),
  runs all 14 cases (19 runs with the account variants) and asserts those two counts, so a
  dropped case fails the suite. Its skip list is empty. It runs the whole fixture at three values
  of today. Each run is calculated twice, by `forward` under `Calendar.Fixed` and
  `ExchangeRates.Memory` and by `forward_at`, and the two must give equal rows. For each expected
  row it asserts what the Ruby helper asserts: only the fields the row lists, the generated
  columns recomputed from the calculated row, `flows_factor`, the two row invariants, and the
  exact set of dates. It pins how much it compared: 48 expected rows and 664 expected amounts per
  pass. It fails if an expected row has a field it does not know, if a row lists only one of a
  pair of flows, or if the fixture header's `schema_version` or `row_invariants` change.
- `forward/forward_tests.blood` covers what the fixture leaves out: per-item rounding of
  converted and unconverted amounts, missing, duplicate and same-currency rates, the date range,
  same-date valuations and opening anchors, Crypto and a sale, a trade on a cash account, a sum
  too large for a `Decimal` (it fails `std.Overflow`), and the allocation budget of a
  calculation.
- `forward/laws_tests.blood` holds ten laws checked on generated ledgers (`std.Tape`). The
  runner tries seeds 0 to 7 by default, shrinks a failing ledger and prints a replay token.
  One amount in eight is drawn as zero and two in eight as an exact tie at the fifth decimal
  place, because rounding modes differ only on ties and evenly drawn amounts almost never hit
  one. The laws: `forward` gives the same rows as the day-by-day reference
  (`forward/reference_tests.blood`, the first port kept as an oracle) on 24 ledgers per seed,
  so 192 per run; one row per day with no
  gaps from the opening date to the end date; each row starts from the balances the row before
  ended with; every row carries the account's currency and flows factor and no flow is negative;
  `cash_balance == end_cash_balance` on every row, and `balance == end_balance` on accounts with
  no cash side; with no entries after the anchor the balance never changes; the order entries
  and holdings are supplied in does not matter when entry dates differ; moving every date and
  today by the same number of days only moves the rows; today only matters to a ledger with no
  entries; a rate of exactly 1 is the same as no rate.
- The same file ends with one test that is not a tape test: `forward_at` against the reference
  on 300 ledgers, with rates from `ExchangeRates.Memory`. It makes its own tapes with
  `std.tape.fresh(seed)`, so it runs natively. That is the only way a generated ledger meets the
  real rate layer (see "Features considered and not used"), and the only generated test that
  `blood test --guard` and `--asan` run. It names the failing seed but does not shrink.
- `rates_tests.blood`, `calendar_tests.blood`, `row_tests.blood`, `account_tests.blood` and
  `ledger_tests.blood` test the pieces: rate validation and rounding (two of them laws, on
  sixteen amounts per seed), the two rate layers, the two calendar layers (the UTC one on
  `std.sys.Clock.Fixed` and `std.sys.Clock.Test`), how often the calendar is asked, the
  generated-column formulas and their zero-allocation budget, every account and entry type
  name, storing an amount with 4 places, the rules of the two refined types
  (`FlowsFactor.check`, `Scale.check`), and `is_daily`, the rule in the contract of `forward`,
  on rows that break it.
- `forward/model_tests.blood` is a model check written with the `verify` package. It is **not
  loaded** (see "Features considered and not used"), so nothing compiles or runs it.

## Differences from the Ruby behaviour

1. **Account input.** Ruby reads `accountable_type` and the `classification` column. Here the
   account carries an `AccountKind`, and classification, composition and flows factor are
   derived from it with the same tables. An unknown type name fails in `AccountKind.from_name`
   (before the calculation) where Ruby raises inside `balance_type`.
2. **Rows.** A row has no `account_id`, id or timestamps. `flows_factor` is a `FlowsFactor`.
3. **Rounding of inputs.** Every entry and holding amount is rounded to 4 places, half away from
   zero, whether or not it was converted, and so is the opening anchor's amount. In Ruby these
   values come from `decimal(19,4)` columns, so this changes nothing for stored data; it only
   matters for a caller that passes more than 4 places. The rounding of converted amounts on
   assignment is what the spec describes; it is Rails behaviour that no Ruby run has confirmed.
4. **Number range.** `decimal.Decimal` has a 96-bit mantissa and at most 28 decimal places;
   Ruby's `BigDecimal` and the `numeric` rate column are unbounded. A rate with more than 28
   places cannot be given exactly. Arithmetic that does not fit fails `std.Overflow`; Ruby would
   carry on and Postgres would reject the row on save. The decimal package says `checked_add`
   and `checked_sub` reduce scale with half-even rounding when a result needs it; with 4-place
   amounts that never happens within the `decimal(19,4)` range.
5. **Exchange rates.** A rate comes from whatever layer provides `ExchangeRates`, for the exact
   date. Ruby's `find_or_fetch_rate` may also ask a rate provider and save the answer; a layer
   that does that can be written without touching the calculator. A missing rate counts as 1 in
   both. `ExchangeRates.Memory` uses the first of two quotes for a pair and date (Ruby has a
   unique index). Every entry and holding is looked up, in or out of the date range, as the Ruby
   sync cache converts them all.
6. **A rate must be more than zero.** `Rate.new` fails `NonPositiveRate` for zero and for
   negative values. The Ruby `ExchangeRate` model only requires the rate to be present. The
   first port accepted any rate.
7. **Currency codes** are compared ignoring ASCII case and are not checked against a currency
   table. Ruby raises `UnknownCurrencyError` for a code missing from `config/currencies.yml`.
   This package does not depend on the sibling `money` package.
8. **Ties.** When several valuations share a date, the first in `entries` is used, and the first
   opening anchor in `entries` is the anchor. Ruby leaves both to the database's row order.
9. **Dates** are day numbers. `Calendar.today()` replaces `Date.current`, and is asked at most
   once per calculation (the Ruby code reads `Date.current` in two places). `Calendar.Utc` gives the UTC date;
   Ruby uses the application time zone, so an app needs its own layer for that. An earliest
   entry dated at the smallest `i64` would trap on the "day before" step.
10. **Zeroes.** Ruby returns the Integer `0` for some fields and `BigDecimal` for others; here
    every amount is a `Decimal`, and its scale (the digits `to_str` prints) is not normalised to
    4 places. Compare amounts with `==`, which is numeric.
11. **Result order.** Rows are in ascending date order, as in Ruby. When the opening date is
    after the end date (no entries, and the last holding is before today) both return no rows.

### The row invariants

`cash_balance == end_cash_balance` holds on every row, and a law tests it.
`balance == end_balance` does **not** hold on every row, in Ruby or here, so no contract or law
asserts it in general. Two cases break it, and each has a test: an investment account with
holdings on the opening date and no valuation that day, and a trade on a cash account (the buy is
counted as a non-cash inflow although a cash account has no non-cash balance). It does hold on
accounts with no cash side (loans, property, vehicles, other assets and liabilities), where the
non-cash adjustment absorbs every difference; the law asserts it there.

One Ruby quirk is kept on purpose and has a test: the opening balance is the anchor's amount
before conversion, while the anchor day's valuation is the converted amount.

## Blood features used and why

- **Services and layers.** `Calendar` and `ExchangeRates` are services in the `needs` row of
  `forward`; the first port passed `today` and a list of rates down through four functions.
  Tests provide `Calendar.Fixed(n)` with `ExchangeRates.Memory(quotes)` or `ExchangeRates.Empty`.
  `Calendar.Utc` is itself a layer that `needs { std.sys.Clock }`, so one `provide { std.sys.Clock.Test, Calendar.Utc, ExchangeRates.Empty }`
  tests it end to end, and the test clock's step counter shows how often the calendar is asked.
  `forward_at` provides both layers itself, which is how a pure function is made from one that
  needs services. The fixture test's file access is `needs { std.sys.Fs }` on the helper and
  `provide { std.sys.SystemFs }` at the test, in place of the whole `std.sys.Host`.
- **Refined types.** `Scale = u8 where self <= decimal.Decimal.MAX_SCALE` makes `SCALE` a scale
  the decimal package accepts; the checker proves the literal `4` at compile time
  (`29` is refused with `contract_violation_static`). It is the type of that one constant, and
  `decimal` still takes a `u8`, so `Rate.convert` keeps a catch arm for `InvalidScale` that
  never runs.
  `FlowsFactor = i64 where self == 1 || self == -1` is the type of `Row.flows_factor`; it is
  built in one place (`Classification.flows_factor`).
- **A `priv` field with a validating constructor.** `Rate { priv value }` with `Rate.new`
  failing `NonPositiveRate`. A refined type cannot do this yet (see below).
- **An enum in place of flag combinations.** The first port branched on `balance_type`,
  `is_loan` and `is_asset` in combination. `forward.blood` has one private `Regime` (`Cash`,
  `Holdings`, `Principal`, `Appraised`), and every `match` on it names every variant.
- **Contracts.** `forward` has `ensures { rows => is_daily(rows) }`. Stepping the date by 2 in
  the loop makes every calculation of two or more days trap with `ensures_violation`. No
  `balance == end_balance` contract exists, because that identity is not always true.
- **Typed failures.** `UnknownAccountKind { name }`, `UnknownEntryKind { name }` and
  `NonPositiveRate { value }` each mean one thing and carry the offending value. Arithmetic
  fails `std.Overflow`.
- **Seeded tape tests.** `test "..." (seed: u64, mut t: std.Tape)` draws ledgers, with
  `@derive(std.Draw)` on `AccountKind` and `EntryKind`. The runner shrinks failures and prints
  replay tokens. Planting two bugs in `forward.blood` made the laws fail on the default 8 seeds,
  each with a shrunk token.
- **A reference implementation as oracle.** The algorithm changed (below), so the first port is
  kept in `forward/reference_tests.blood` and a law compares the two on generated ledgers.
- **`blood bench`.** `forward/bench.blood` has two benchmarks. The first port scanned every
  entry and holding for every day. `forward` now puts each entry in its day's slot once. On this
  machine (-O3, median): one year of daily activity 325 µs before, 32 µs now; ten years 32.5 ms
  before, 0.32 ms now.
- **`@budget`.** `@budget(max_heap_allocs: 2)` on a test wrapper pins a calculation to two
  allocations (the days and the rows) for 3,000 entries as for 3. Writing it found that a
  comprehension grew the days buffer by pushing; `Vec.filled` allocates it once.
  `@budget(max_heap_allocs: 0)` covers the generated columns.
- **Style.** `match` on names in `from_name`; `|` alternatives; `is` patterns; `let ... else`;
  field defaults (`Activity {}`, `Flows {}`); struct update (`Span { end, ..a }`);
  comprehensions in the tests; `pub` or `priv` on every item; `@derive(Eq, Show)` on the public
  records; `forward_*` files folded into `forward/`. `blood lint` with the opt-in `lexicon` rule
  flagged `balance.BalanceType` as stutter, hence `Composition`.

## Features considered and not used

- **The `verify` package (property tests and model checks).** `blood pkg add verify --test`
  works, and so do tests written with it: `forward/model_tests.blood` explores a five-day
  passbook model (87 states, 216 edges), proves that `forward` conforms to it on every path,
  catches a planted sign error, and runs a `verify.property` that compares `forward_at` with the
  reference under `ExchangeRates.Memory` and shrinks a failure natively. But
  with verify 0.1.0 in the workspace, a bare `blood lint` reports 12 advice findings in verify's
  own source (`unmarked_copy`, `swappable_str_params`, `reverse_pop_drain`, `manual_for_else`),
  and `ci.sh` requires zero. The only switch found is a `blood-lint.json` at the workspace root
  with `{"allow": [...]}`, which turns those rules off for this code too; one in the package
  folder is not read. A lint run that names the package (`blood lint balance`) reports zero. That is a decision about the
  workspace, so the dependency was removed, the model check is listed under `unloaded` in
  `package.blood`, and the laws run as seeded tape tests. To switch the model check on: run
  `blood pkg add verify --test` here and `blood pkg lock` in the workspace, delete the
  `unloaded` line, and either add the root `blood-lint.json` or lint by package in `ci.sh`.
- **A layer holding a list, in tape tests.** Tape tests run on the VM engine, which refuses a
  layer whose state is a `Vec` or a slice: `host effects require native execution`. So the laws
  cannot provide `ExchangeRates.Memory(quotes)` and use `ExchangeRates.Made(salt)`, a test layer
  that makes rates up from the pair, the date and a number. A test that makes its own tapes
  (`std.tape.fresh(seed)` in a loop) runs natively and can provide `ExchangeRates.Memory`; the
  300-ledger test does that, at the price of no shrinking and no replay token. The fixture and
  the example tests also cover `ExchangeRates.Memory`.
- **Trap tests.** `std.test.expect_trap_kind` could show that `FlowsFactor(2)` traps, but it
  needs `provide { std.test.TrapChild }`, which is refused here: `package does not declare
  capability .Ffi`. A calculation package should not ask for FFI, so the rules of the refined
  types are tested through `FlowsFactor.check` and `Scale.check`.
- **A refined type for a positive rate.** `type Rate = decimal.Decimal where self.is_positive()`
  is refused: `unsupported_type: an aggregate base cannot carry a law yet: aggregate checks are
  not built`. Hence the `priv` field and constructor.
- **A refined type for dates.** `type Day = i64 where self >= std.time.CIVIL_MIN_DAY && ...`
  compiles, but `the checker proves a refined type's rule only over an unsigned base`, so every
  literal date needs `Day(10)`: in each test entry, each `Calendar.Fixed(...)` and each
  `today + offset`. That cost more than the range check gave, so dates stay `i64`.
  `FlowsFactor` has the same limit and is kept because it is built in one place.
- **`requires` clauses.** No public function has a precondition: every ledger is a valid input.
- **A currency table service.** The calculator never reads the currency table (difference 7).
- **`@derive(std.Json)` for the fixture.** The fixture test walks the JSON by hand because it
  must tell a field an expected row lists from one it omits, and fail on a field it does not
  know. Its structure is unchanged from the first port.
- **`std.time.Date` for dates.** The fixture's dates are offsets from today, and the tests run
  the whole fixture at day 20810 and day -3. Day numbers keep that direct. `Calendar.Utc` shows
  the bridge from `std.time`.
- **A `Map` keyed by date.** Days in a calculation are consecutive, so a `Vec` indexed by
  `date - start` does the same job with no hashing.
