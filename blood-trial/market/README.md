# market

Fills the tables of exchange rates and security prices from a market data provider
(`ExchangeRate::Importer`, `Security::Price::Importer`, `MarketDataImporter`,
`Account::MarketDataImporter` and the `Provided` concerns of the Ruby app) in Blood. It works out
which days are missing, asks the provider for them, closes the gaps at weekends and holidays, and
returns the rows to save. It writes nothing itself, and has no HTTP client.

Specification, with the bugs found in the Ruby original: `../spec/market.md`. Cases:
`../fixtures/market.json` (18, from the Ruby tests) and `../fixtures/market_oracle.json` (949, from
running the Ruby code).

Dates are day numbers from 1970-01-01, as in `balance`.

> **Before using this for real:** it reproduces a Ruby bug that stores exchange rates of **0** when
> a window opens on a day the provider skips (finding 1 in the specification). The fix is one line
> in `rates.blood`: open with the provider's rate instead of `zero_rate()`.

## Public API

```blood
provide {
    balance.Calendar.Utc, market.StoredRates.Memory(rates), holding.SecurityPrices.Memory(prices),
    MyRates, MyPrices,      // the caller's RateProvider and PriceProvider layers
} {
    let report = account.import_all(entries, securities)       // on every sync of an account
    let report = market.import_all(accounts, entries, securities, .Full, false)   // the daily job
    save(report.new_rates(), report.new_prices())

    // One pair or one security.
    let done = market.import_rates(eur, usd, market.Window { first, last })
    let done = market.import_prices(security, market.Window { first, last, clear_cache: true })?
}
```

| Item | What it is |
|---|---|
| `Window { first, last, clear_cache }` | The days that must have a value. Days after today are left out |
| `import_rates(from, to, window) -> Import<money.Quote>` | Save by from, to and date |
| `import_prices(security, window) -> Import<holding.Quote> fails { PriceTooLarge }` | Save by security, date and currency |
| `Import<Row>` | `NoProvider`, `UpToDate`, `ProviderFailed { message }`, `NoData`, `NoStartValue` or `Filled { rows }` |
| `import_details(security, clear_cache) -> DetailsImport` | Name and logo: `NoProvider`, `Known`, `ProviderFailed { message }` or `Fetched { details }` |
| `account.import_all(entries, securities) -> Report` | What one account lacks |
| `import_all(accounts, entries, securities, mode, clear_cache) -> Report` | What everybody lacks |
| `Report { rates, securities, stopped }` | One outcome for each pair and security; `new_rates()`, `new_prices()` |
| `account.rate_needs(entries, today)`, `rate_needs(accounts, entries, mode, today)` | `RateNeed { from, to, first }` for each pair, without fetching |
| `Mode` | `Full` or `Snapshot`; `Mode.parse(text) fails { InvalidMode }` |
| `find_or_fetch_rate(from, to, date, cache) -> RateLookup fails { AlreadyStored }` | One stored or fetched rate; `save` is a row to keep |
| `find_or_fetch_price(security, date, cache) -> PriceLookup fails { AlreadyStored, NoCurrency, PriceTooLarge }` | The same for a price |
| `Account`, `Entry`, `Security`, `Details`, `DayRate`, `DayPrice`, `Listing` | Plain data. An `Entry` with a `security` is a trade |

The rows are the types other packages read: `money.Quote` goes into `money.Rates.Memory`, and
`holding.Quote` into `holding.SecurityPrices.Memory`.

Services in `needs`:

- `RateProvider { is_configured, between, on }` and `PriceProvider { is_configured, between, on, details }`,
  defined here; both fail `ProviderError { message }`. Layers: `Memory` and `Absent` (nothing is configured).
- `StoredRates { between(from, to, first, last) }`, defined here. Layers: `Memory`, `Empty`. It takes
  a range because `money.Rates.find` answers one day at a time.
- `holding.SecurityPrices` for the stored prices, and `balance.Calendar`, read once by each window.

Rules for whoever writes a provider layer: a rate below zero, or an answer without a value, must be
a `ProviderError`; numbers should be exact decimals.

## Files

`provider.blood` (services, layers and their data), `window.blood` (which days, and closing gaps),
`rates.blood`, `prices.blood`, `details.blood`, `lookup.blood`, `needs.blood` (which pairs and from
when), `sync.blood` (the two runs), `bench.blood`.

## Running

```sh
bin/dx test                     # the whole gate, from the repository root
cd blood-trial
blood test market               # 31 tests
blood bench -k market
```

Regenerating the fixtures: see the end of `../spec/market.md`.

## Tests

- `fixture_tests.blood` runs all 967 cases. It compares what was asked of the provider, the outcome,
  the errors reported, the rows to save and the tables afterwards. The number of cases of each kind,
  of members (36 and 3,844) and of rows (40 and 34,319) is pinned, and a member nobody compares
  fails the test. The provider in these tests writes each request to a captured standard error.
- Seven oracle cases are on the skip list. They still run, and must differ in exactly the members
  listed there:

  | Case | Why |
  |---|---|
  | `rates-negative` | difference 2 |
  | `rate-lookup-no-rate`, `rate-lookup-uncached-no-rate` | difference 3 |
  | `rates-sixteen-digits` | difference 4 |
  | `prices-too-large-second-batch` | difference 5 |
  | `account-edge-letter-case`, `rate-lookup-edge-letter-case` | difference 10 |

- `laws_tests.blood`, with `verify.property`: the outcome and each price are what a second,
  day-by-day reading of the specification gives; rows run without a gap; importing again finds nothing to do; without clearing no
  stored value changes; rates and prices agree except for the zeros; the order of the lists does not
  matter; needs cover every conversion once; a snapshot needs the same pairs. One test counts that the
  generator reaches every outcome.
- `market_tests.blood`: contents of failures, the layers, one provider without the other, tables that
  answer in no order, runs that stop early, the clock, 29 digits.
- **Mutation check** (by the audit): 183 one-line breaks of the library. 170 failed a test at once, 12 now do,
  and one changes nothing: a price that overflows while being rounded is too large in any case.
- **More of the same:** 2,290 further generated cases (not kept) were run through Rails and this
  package, and all agreed.

## Differences from Ruby

1. **Nothing is saved.** The rows are returned. A caller that saves in batches decides what one failed
   batch means.
2. **No negative rates.** `money.Rate` cannot hold one. Ruby stores what it gets.
3. **No rate or price without a value.** Ruby's single-rate request answers with an empty rate when the
   provider does not know one, and then raises while saving it. Here nothing is found.
4. **No floats.** Ruby cuts a provider's number to 16 digits on the way into a rate column. Here a
   decimal keeps its digits, up to the 28 or so of `Decimal`.
5. **A price too large refuses the whole series** of that security. Ruby has saved the batches of 200
   rows before it. Earlier pairs and securities are kept in both: the run ends and `Report.stopped`
   says why, where Ruby raises.
6. **Order is defined.** Pairs come in the order the entries first need them, then those of the
   accounts; securities in the order given. Ruby's daily job goes by id, the rest is up to SQL.
7. **Ties.** Of two stored prices on a day the last given counts, and in a lookup the first.
8. **Only listed records count.** An entry of an account that is not in `accounts`, or a trade in a
   security that is not in `securities`, is passed over. Ruby's foreign keys rule that out.
9. **Logging is the caller's.** Outcomes carry what Ruby logs or sends to Sentry.
10. **Letter case of a currency does not matter.** `money.Code` reads `usd` as `USD`; to Ruby they are two
    currencies with rates between them.
11. **Tickers are taken as given.** Ruby turns them into capitals when a security is saved, so stored ones
    already are.
12. **Not ported:** `Security.search_provider` (a search box), `Security#current_price`, the registry
    of providers and the Synth client, and the unused `get_first_required_exchange_rate_date`.

The task description says that the start falls back to the provider's first value. The Ruby code does
not do that: it writes nothing (`NoStartValue`).

## Ruby behaviour kept on purpose

Findings 1 to 9 of the specification are reproduced and have cases. The worst: rates of 0 at the start
of a window (1); a late gap filled with the value of the window's first day (2); a stored price copied
under another currency (4); and an end date that is not the date in New York (5).

## Blood features used

- **Services** for everything outside, with a yes-or-no operation for "is there a provider", because
  Ruby decides that before it reads anything.
- **A generic enum**, `Import<Row>`, in place of nil, 0, a count and log lines.
- **Typed failures** with the day and value; `?` and `catch` turn a `ProviderError` into an outcome.
- **A generic function**, `carry_forward<V>`, shared by rates and prices.
- **Contracts** on the window helpers; `verify.property` in native tests; `std.sys.Stdio.Capture` to
  record requests; `blood bench`.

Not used: `series.Period`, because a window may end before it starts and a period may not; refined
types of its own (`money.Rate` and `balance.SCALE` do the work); `balance.ExchangeRates`, which refuses
the rate 0 that Ruby stores.

## Blood problems met

1. **A contract cannot convert an integer.** `ensures { days => days.len() == day_count(w) }`, where
   `day_count` calls `.to_u64()` on an `i64`, is refused with `totality_violation: a definition held to
   totality returns on some path: make every path diverge (...) or let it return a value`. Written in
   the clause itself, `(..).to_u64()` gives `unsupported construct: requires`. Subtracting and comparing
   are fine. The contract now says only when the list is empty; the length is covered by a law. *Converting in the clause itself works in Blood 0.0.22.*
2. **A layer that needs a host service cannot be provided in a helper** unless the helper holds the
   service. The message asks for the wrong one: "cannot provide layer `market.RateProvider.Scripted` ...
   without holding its service: declare `needs { market.RateProvider }`". Declaring the host service the
   layer needs (`std.sys.Stdio`) is what works.
3. **`std.Copy` on a type parameter does not allow a copy out of a slice** (`view_escapes`), as `series`
   found. `std.Clone` and `.clone()` work.
4. **A `priv fn Type.method` cannot be used from a sibling file** (`no method .until on market.Window`),
   as other packages found; `without_future` is a free function.
5. **`??` has no form that keeps the `Option`**: `a ?? b` with two options is a `type_mismatch`. End the
   chain with a value, or branch on `is_some()`.
6. **`append_copy` and `append_cloned` take a `Vec`, not a slice.**

## Toolchain

| Command | Result |
|---|---|
| `blood lint market` | 0 findings |
| `blood lint --dead market` | 2, the benchmarks. 65 definitions are used by tests only, as no program calls the package yet |
| `blood map --smells market` | Highest complexity 13, `import_prices` |
| `blood test market --guard`, `--asan`, `--release` | all 31 pass |
| `blood test market --slowest 5` | The oracle fixture, 0.13 s |
| `blood bench -k market` | Ten years of prices for one security: 0.06 ms. Needs of 1,000 accounts with 100 entries each: 0.7 ms |
