# sheet

The balance sheet and the balance charts of the Ruby app (`BalanceSheet`, `Balance::ChartSeriesBuilder`, `Account::Chartable`) in Blood. The Ruby is SQL with `generate_series` and `LATERAL` joins; here it is functions over accounts, balance rows and rates held in memory. Nothing in this package reads a database.

Specification: [`../spec/sheet.md`](../spec/sheet.md), including the bugs found in the original. Fixtures: `../fixtures/sheet.json`, `../fixtures/sheet_oracle.json`.

## Public API

```blood
provide { money.Currencies.File(path), balance.Calendar.Utc } {
    let now = sheet.BalanceSheet.current(accounts, "USD", quotes)?
    now.net_worth()?                                // money.Money
    for group in now.assets.account_groups {
        sheet.presentation(group.kind).name         // "Cash"
        group.total
        group.weight                                // percent of all assets
    }

    let period = series.Period.of(.Last30Days)
    sheet.net_worth_series(histories, period, "USD", quotes)?.to_json()?
    histories[0].series(period, .Balance, .None, quotes)?
}
```

| Item | What it is |
|---|---|
| `Account { id, kind, status, currency, balance, syncing }` | An account as the sheet sees it |
| `BalanceSheet.on(today, accounts, currency, quotes)` | The sheet at the rates of the day `today` |
| `BalanceSheet.current(accounts, currency, quotes)` | The same for today; `needs { balance.Calendar }` |
| `BalanceSheet { assets, liabilities }` | `net_worth()`, `is_syncing()` |
| `ClassificationGroup { classification, total, account_groups }` | `name()`, `icon()`, `is_syncing()`, `weight_of(amount)` |
| `AccountGroup { kind, total, weight, accounts }` | `is_syncing()`, `dom_id(tab, mobile)` |
| `AccountRow { account, converted }` | An account and its worth in the family's currency |
| `presentation(kind)`, `KINDS`, `favorable(kind)` | Name, color and key of a type; the display order; which way is good |
| `History { account, rows }` | An account and its stored `balance.Row`s, in any order |
| `Chart { currency, period, interval, favorable }` | `series(view, histories, quotes)` adds up any set of accounts |
| `History.series(period, view, interval, quotes)` | One account's chart (`Account#balance_series`) |
| `net_worth_series(histories, period, currency, quotes)` | The family's chart |
| `chart_days(period, interval)` | The days a chart shows |
| `View` | `Balance`, `Cash`, `Holdings`; `View.from_name(text)` fails `InvalidView` |

Everything that makes money `needs { money.Currencies }` and fails `money.UnknownCurrency` or `std.Overflow`. A chart is a `series.Series<money.Money>`, so trends and JSON come from `series`. Account status and `Quote` are `transfer`'s: its rates are raw text and any number, which is what these queries join on. Currencies are `str` for the same reason.

For a sparkline use `History.series` over `series.Period.of(.Last30Days)`.

## Running

```sh
bin/dx test                              # the gate, from the repository root
cd blood-trial && blood test sheet       # this package: 32 tests
blood test sheet/laws_tests.blood --seeds 0:100
blood bench sheet
```

Regenerating the fixtures: see the end of the specification.

## Tests

- **Fixtures.** 14 cases from 10 Ruby tests, and 644 from Rails: 192 balance sheets, 340 charts (each in all three views), 57 charts of one account, 7 view names, 48 net worth charts. 638 are run and compared in every field; the tests pin the numbers of cases and of fields (18 and 18,302, also counted by a separate script). The last 192 cases came from an audit: crumbs that round to nothing, ties, month and century ends, odd currency codes, nine more currencies, statuses. An expected field nobody knows fails the test.
- **Skipped**, six, each checked to differ as listed: a null balance, a null currency and an unknown account type, which the types cannot hold, and three amounts longer than a `Decimal` (34 digits, 30 decimal places, and a chart value of 30 digits just under a half).
- **Negative zero.** 20 of the JSON texts have `"-0.0"` where the port writes `"0.0"`; they are compared with that one replacement, and a test counts them.
- **`chartable_test.rb`** only checks, with mocks, that builders are remembered between calls. There is nothing to remember here. What it says about the arguments is covered by the `account_series` cases.
- **Laws** (`laws_tests.blood`): a chart agrees with the query written as nested loops; charted days run evenly from first to last; groups split a side completely and weights add up to 100; account order and hidden accounts change no total; the favorable direction flips every sign; a family's chart is the sum of its accounts' charts, and an asset's balance is cash plus holdings; weekly and monthly charts show the daily chart's points; with today's balances and rates stored, the net worth chart ends at the sheet's net worth. One more test checks that the generated families contain hidden accounts, conversions, late balances and debts.
- **By hand**: ties, failures with their contents, the calendar, defaults, the 34-digit case.
- **Mutation check.** 125 one-line breaks, run on a copy. 124 failed a test at once; the other, a default of `syncing: true`, has a test now. Each law, the contract and `FlowsFactor` was seen to fail for a break of its own kind.

## Differences from Ruby

1. **Accounts in a group keep the input's order.** Ruby leaves it to the query plan.
2. **Two balances of an account on one day**: the first listed counts. Ruby leaves it open.
3. **Number range.** `Decimal` holds 28 to 29 significant digits. Beyond that a converted amount is rounded without a signal: 999999999999999.9999 at a rate of 14 decimals needs 34. A chart value is then rounded a second time, to 4 places, so one that is a hair under a half can come out 0.0001 too high: 900000000000000 at 1.0000000000000000000555555555. An amount below 28 decimal places becomes zero, and so does its weight. A result too large fails `std.Overflow`. Weights are 28-digit quotients where Ruby's have 32; the fixtures compare them to 26.
4. **An unknown family currency fails at once.** In Ruby plain totals still work and only the money ones raise.
5. **Unknown sides and views cannot be written.** `ArgumentError` for a classification has no counterpart; `View.from_name` covers text from a URL.
6. **Intervals are `1 day`, `1 week`, `1 month`**, the only ones Rails passes. Ruby accepts any PostgreSQL interval.
7. **No negative zero.** A negative amount that rounds to zero, such as -0.0001 EUR at 0.4, is `"-0.0"` in Ruby's JSON and `"0.0"` here. The formatted text, the percentage and the color are the same.
8. **An account given twice counts twice.** Rails passes ids to `= ANY(...)`, where a repeated one counts once.
9. **Time zone.** `Date.current` follows the family's time zone in a request; `balance.Calendar.Utc` does not. See the `series` README.
10. **Not ported:** caching, `SyncStatusMonitor` (give `Account.syncing`), subtype labels, account type icons, `Accountable.balance_money` (no caller), and logging.

## Blood features used

- **Services** only where the outside is: `balance.Calendar` for today and `money.Currencies` for codes. Balances and rates are arguments.
- **Contract** on `chart_days`: ascending, not empty, ending on the period's last day.
- **Enums** for views, tabs, sides and intervals, matched exhaustively, so a new account type does not compile until it has a name.
- **Refined type** `balance.FlowsFactor` in the rows, so no third sign exists.
- **`std.slice.partition_point`** for "latest on or before", in place of the lateral joins.
- **`verify.property`**, natively, so the laws also run under `--guard`, `--asan` and `--release`.

Considered and not used: `money.Rates`, `money.Quote` and `balance.ExchangeRates` (they refuse negative rates or ignore letter case, and none can answer "latest before"); a service for rates (a chart needs whole histories, which a query should fetch once); a `verify` model (there are no state changes).

## Blood problems

1. **A borrowed `Vec` passed to a slice parameter beside a closure crashes the compiler.** In

   ```blood
   priv fn count(m: Map<str, Vec<i64>>, day: i64) -> u64 {
       let .Some(xs) = m.get_view("a") else { return 0 }
       std.slice.partition_point(xs) { x => x < day }
   }
   ```

   `blood check` says `ok`, then `blood test` refuses every test that reaches it: `[lower] rejected emit: invalid BIR: rule 4 (dev)`, with no file, line or function. `if m.get_view("a") is .Some(xs)` does the same. A `Vec` parameter works, and so does `xs.view_of()`, used in `rates.blood`. Found by testing one function at a time. *Blood 0.0.22 no longer crashes: `blood check` refuses the call with `type_mismatch` and the line. `xs.view_of()` is still needed.*
2. **A field of a loop element cannot be edited with a closure.** `for h in mut hs { h.rows.retain { .. } }` is refused: `block_expand: a mut argument that is not a place cannot be expanded yet`. Rebuilding the field from itself inside the loop is refused too (`live_view`). The test builds a new list. *The closure works in Blood 0.0.22.*
3. **`try f()` needs exactly one failure type** to make a `Result`: `` `try` wraps exactly one failure into a `Result<T, E>` and this call names 2 ``. Use `try { .. } catch { .. }`.
4. **`blood test` does not check benchmarks**, so an error in `bench.blood` shows only in `blood check`.
5. Known and met again: `assert_eq` failures print the label without the two numbers.

## Toolchain

| Command | Result |
|---|---|
| `blood check`, `blood lint sheet` | no findings. Lint first reported 11 catch-all arms in tests and benchmarks; they now name their failures |
| `blood lint --dead sheet` | 6, the benchmarks and their helpers; the rest is reached only by tests, as no application calls the package yet |
| `blood map --smells sheet` | highest complexity 9, `presentation` |
| `blood test sheet --guard`, `--asan`, `--release` | 32 passed each |
| `blood test sheet/laws_tests.blood --seeds 0:100` | 8 passed |
| `blood test sheet --slowest 5` | slowest listed 188 ms, the nested-loops law (cached tests are not timed) |
| `blood bench sheet` | net worth of ten accounts by day: one year 0.41 ms, ten years 5.3 ms; a sheet of 100 accounts 6.8 µs |
