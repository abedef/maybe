# balance

The balance calculators of the Ruby app in Blood. Both give one balance row per day, in
`decimal.Decimal`:

- `forward` (`Balance::ForwardCalculator`) walks from an account's opening date to its last entry or
  holding. It is for accounts kept by hand.
- `reverse` (`Balance::ReverseCalculator`) walks back from the current balance to the opening date. It is
  for accounts linked to a bank.

Dates are day numbers (`i64`) in any numbering the caller likes, as long as consecutive days differ by 1.

Specifications: `../spec/balance_forward.md`, `../spec/balance_reverse.md`. Test cases:
`../fixtures/balance_{forward,reverse}.json` from the Ruby tests and
`../fixtures/balance_{forward,reverse}_oracle.json` from running Rails.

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
| `daily.blood` | what the two calculators share: anchors and dates, sorting a ledger into days, conversion, flows, the row of a day (all `priv`) |
| `forward/forward.blood` | `forward`, `forward_at` |
| `reverse/reverse.blood` | `reverse`, `reverse_at` |
| `forward/bench.blood`, `reverse/bench.blood` | benchmarks for `blood bench` |
| `*_tests.blood`, `forward/*_tests.blood`, `reverse/*_tests.blood` | tests (see below) |

## Public API

```blood
let account = balance.Account { kind: balance.AccountKind.from_name("Depository")?, currency: "USD" }

// With services: the caller's layers say what day it is and where rates come from.
provide { balance.Calendar.Utc, balance.ExchangeRates.Memory(quotes) } {
    let rows = balance.forward(account, entries, holdings)?
}

// From data alone.
let rows = balance.forward_at(account, entries, holdings, quotes, today)?

// Backwards, for a linked account: also takes the cached `accounts.balance`.
let rows = balance.reverse_at(account, cached_balance, entries, holdings, quotes, today)?
```

- `balance.forward(account: Account, entries: [Entry], holdings: [Holding]) -> Vec<Row> needs { Calendar, ExchangeRates } fails { std.Overflow } ensures { rows => is_daily(rows) }`
  returns one `Row` per day, in date order. The `ensures` clause checks on every call that each
  row is dated the day after the one before it.
- `balance.forward_at(account, entries, holdings, quotes: [Quote], today: i64) -> Vec<Row> fails { std.Overflow }`
  is `forward` under `Calendar.Fixed(today)` and `ExchangeRates.Memory(quotes)`.
- `balance.reverse(account: Account, cached_balance: Decimal, entries: [Entry], holdings: [Holding]) -> Vec<Row> needs { Calendar, ExchangeRates } fails { std.Overflow } ensures { rows => is_daily_newest_first(rows) }`
  returns one `Row` per day, **newest first**, as Rails does. It starts from the first current
  anchor in `entries`; `cached_balance` is used, and `Calendar` asked, only when there is none. Its
  rows never carry adjustments.
- `balance.reverse_at(account, cached_balance, entries, holdings, quotes: [Quote], today: i64) -> Vec<Row> fails { std.Overflow }`
  is `reverse` from data alone.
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
./ci.sh                         # check, lint with zero findings, every test: passed=182 failed=0
blood test balance              # this package only: passed=71 failed=0
blood test balance/forward/laws_tests.blood --seeds 0:400   # the laws on 400 seeds each
blood test --replay 'bt1_...' --engine vm                   # rerun a failing ledger from its token
blood test balance/reverse/laws_tests.blood --seeds 0:200
blood bench                     # bench_{forward,reverse}_{year,decade}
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
- `oracle_tests.blood` runs both `*_oracle.json` files: 337 ledgers each, of which 334 are compared
  (1463 forward rows, 1216 reverse rows, all 15 amounts of each, in Rails' row order). 36 of the
  reverse ledgers and one forward ledger have no rows in Rails, and the test pins those counts too.
  Three are on an explicit skip list: a rate of zero and a negative rate (difference 6), where the
  test checks that `Rate.new` refuses the rate, and an unknown currency (difference 7), where it
  checks that Rails raised.
- `reverse/fixture_tests.blood` runs the 10 transcribed cases (13 runs, 44 rows, 601 amounts) at
  three values of today, through `reverse` and `reverse_at`.
- `reverse/reverse_tests.blood` covers what Rails refuses to store (two valuations on one date, a
  negative holding), how often the calendar and the rates are asked, overflow, the contract's rule
  and the allocation budget.
- `reverse/laws_tests.blood` holds eight laws on 24 generated ledgers per seed: agreement with
  `reverse/reference_tests.blood`; one row per day, newest first; both ends are the anchors' own
  amounts; each day closes where the next one opened, except the opening anchor's; no
  adjustments, and flows that explain the balance; reconciliation amounts never matter; nor do
  entries outside the walk or an unused cached balance; and `reverse` retraces `forward` row for
  row from where `forward` ends. The reference comparison runs again on 300 ledgers with
  `ExchangeRates.Memory`.
- Mutation check by a second agent: 139 small changes to the implementation, one at a time. The
  suite catches all but three: removing either `ensures` clause, which changes nothing while the
  dates are right (stepping the date by 2 does trap), and the `InvalidScale` arm that never runs.
  Two got through at first and now have tests: a conversion that overflowed could return the
  amount unconverted, and entries outside the range could go without a rate lookup.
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
- `forward/model_tests.blood` is a model check written with the `verify` package.
  `reverse` has none.

## Differences from the Ruby behaviour

1. **Account input.** Ruby reads `accountable_type` and the `classification` column. Here the
   account carries an `AccountKind`, and classification, composition and flows factor are
   derived from it with the same tables. An unknown type name fails in `AccountKind.from_name`
   (before the calculation) where Ruby raises inside `balance_type`.
2. **Rows.** A row has no `account_id`, id or timestamps. `flows_factor` is a `FlowsFactor`.
3. **Rounding of inputs.** Every entry and holding amount is rounded to 4 places, half away from
   zero, whether or not it was converted, and so is the opening anchor's amount. In Ruby these
   values come from `decimal(19,4)` columns, so this changes nothing for stored data; it only
   matters for a caller that passes more than 4 places. A converted amount is rounded
   again after conversion. A Rails run confirmed both roundings and their mode. It also showed
   that this port used to round a converted amount only once, which differed for amounts given
   with more than 4 places; that is fixed.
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
   opening anchor in `entries` is the anchor (for `reverse`, the first current anchor too). Ruby
   takes the anchor whose valuation has the smallest id, a random UUID. A caller that wants the
   same choice must list entries by valuation id.
9. **Dates** are day numbers. `Calendar.today()` replaces `Date.current`, and is asked at most
   once per calculation (the Ruby code reads `Date.current` in two places). `Calendar.Utc` gives the UTC date;
   Ruby uses the application time zone, so an app needs its own layer for that. An earliest
   entry dated at the smallest `i64` would trap on the "day before" step.
10. **Zeroes.** Ruby returns the Integer `0` for some fields and `BigDecimal` for others; here
    every amount is a `Decimal`, and its scale (the digits `to_str` prints) is not normalised to
    4 places. Compare amounts with `==`, which is numeric.
11. **Result order.** `forward` rows are in ascending date order and `reverse` rows in descending
    order, as in Ruby. When the opening date is
    after the end date (no entries, and the last holding is before today) both return no rows.

### The row invariants

`cash_balance == end_cash_balance` holds on every row, and a law tests it.
`balance == end_balance` does **not** hold on every row, in Ruby or here, so no contract or law
asserts it in general. Two cases break it, and each has a test: an investment account with
holdings on the opening date and no valuation that day, and a trade on a cash account (the buy is
counted as a non-cash inflow although a cash account has no non-cash balance). It does hold on
accounts with no cash side (loans, property, vehicles, other assets and liabilities), where the
non-cash adjustment absorbs every difference; the law asserts it there.

One Ruby quirk is kept on purpose, and Rails confirms it: the opening balance is the anchor's
amount before conversion, while the anchor day's valuation is the converted amount.

In `reverse` neither identity holds on the opening anchor's day when that day has flows: the row
opens and closes at the anchor and lists the flows anyway. On other days
`cash_balance == end_cash_balance` always holds, and `balance == end_balance` holds unless an
account other than an investment has a trade.

### Findings about the Ruby code

Reproduced as they are, except where the text says otherwise.

- On the opening anchor's day `Balance::ReverseCalculator` lists flows without an adjustment, so
  Postgres stores an `end_balance` that differs from `balance` (oracle case `opening-day-flows`:
  474 and 500).
- The two calculators disagree about a foreign-currency anchor: `reverse` never converts it.
- On a loan with a trade, `forward` records an adjustment and `reverse` records nothing.
- `reverse_calculator_test.rb` writes `market_flows: -500` for a holding with no trade history.
  The helper only reads `net_market_flows`, so this is never checked, and Rails calculates
  **+500**.
- Not ported, seen while reading: `CurrentBalanceManager#set_current_balance` on a linked account
  with no current anchor fails with "Date has already been taken" when a reconciliation is dated
  today. The cached balance is not updated either.

### Using `reverse` with the `store` package

`store.Balance.upsert_all` takes rows in either order. `store.materialize` does not fit: it also
copies the newest balance onto the account, which Rails does only for the forward strategy.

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

- **Two walks over one set of parts.** `forward` and `reverse` share `daily.blood`: a `Survey` of
  the ledger's dates and anchors, the days, a `Position` (cash and non-cash) and `day_row`. Each
  walk adds one function that says how a day closes, or how it opened. On this machine (-O3,
  median) ten years take 0.31 ms forward and 0.25 ms in reverse; each calculation still allocates
  twice.

## Features considered and not used

- **More model checks with `verify`.** `forward/model_tests.blood` explores a five-day passbook
  model, proves that `forward` conforms to it on every path and catches a planted sign error.
  `reverse` has no such model: the law that it retraces `forward` covers the same ground.
- **One generic walk with a direction parameter.** The two differ in where they start, what they
  carry and what a valuation does, so one function would have branched on direction at every step.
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

## Blood problems met with `reverse`

Blood 0.0.19. Nothing blocked the work.

- **Tape tests and the native modes.** `blood test balance --guard`, `--asan` and `--release`
  refuse the 20 tape tests (`tape, search and trace require VM execution`), although the other 51
  pass. Hence the 300-ledger tests, which run natively.
- **`for today: i64 in [0, 20810, -3]`** is refused with `untyped_literal`: the loop binder's type
  does not reach the list. Write `[0i64, 20810, -3]`.
- **A `priv` companion is private to its file**, so parts shared between files are free functions
  (`split`, `market_flows`), while `Span.len` can stay a method because only `daily.blood` calls it.
- **`blood lint --dead` and `blood map --smells`** list the public API and the benchmarks as unused,
  because no program calls this package yet.
