# holding

The daily holdings of an investment account (`Holding::ForwardCalculator`,
`Holding::ReverseCalculator` and the classes around them in the Ruby app) in Blood: for each
security, one row per day with the quantity, price and value, forward from the trades or
backwards from what the account holds now.

Specification: `../spec/holding.md`. Cases: `../fixtures/holding.json` (25, from the Ruby tests)
and `../fixtures/holding_oracle.json` (390, from running the Ruby code).

Dates are day numbers counted from 1970-01-01, as in `balance`. Amounts are `decimal.Decimal`.

## Public API

```blood
let account = holding.Account { currency: money.Code.of("USD")? }

// With services: what day it is, market prices and exchange rates come from the caller's layers.
provide { balance.Calendar.Utc, holding.SecurityPrices.Memory(quotes), money.Rates.Memory(move rates) } {
    let rows = holding.forward(account, trades)?
    let linked = holding.reverse(account, trades, held)?
}

// From data alone.
let rows = holding.forward_at(account, trades, quotes, move rates, today)?
```

| Item | What it is |
|---|---|
| `forward(account, trades)` | From nothing, adding each day's trades |
| `reverse(account, trades, held)` | From the snapshot of `held`, undoing each day's trades |
| `reverse_from(account, trades, held, portfolio)` | The same from a portfolio you give; fails `UnknownSecurity { security }` for one in neither `trades` nor `held` |
| `forward_at`, `reverse_at` | The first two with `quotes`, `rates` and `today` as arguments |
| `snapshot(trades, held) -> Vec<Position>` | The latest quantity on record of each security |
| `gapfill(rows, today) -> Vec<Row>` | Repeats the row before on days with none |
| `PriceBook.load(account, trades, held, today)` | Every known price in the account currency; `book.price(security, date, source)`, `book.securities()` |
| `Source` | `Market`, `Trade`, `Holding`, in order of preference |
| `Account { currency, first_entry }` | `first_entry` is the earliest entry of any kind; `account.first_day(trades, today)` |
| `Trade { security, date, qty, price: money.Money }` | `qty` is negative for a sale |
| `Row { security, date, qty, price, amount, currency }` | One security-day; also the shape of holdings on record |
| `row.weight(balance)`, `row.avg_cost(trades, account_currency)`, `row.trend(avg_cost)` | The figures the holdings page shows |
| `Trend` | `value()`, `direction()`, `percent()` (`.None` when infinite) |

All calculations fail `std.Overflow` when a number does not fit a `Decimal`.

Services in `needs`:

- `SecurityPrices { between(security, from, to) -> Vec<Price> }`, defined here. Layers: `Memory(quotes)`
  and `Empty`. It takes a range because a database layer then needs one query per security.
- `money.Rates`: asked once per foreign currency, for today. `avg_cost` asks for each buy's day.
- `balance.Calendar`: asked once per calculation.

`balance.forward` takes its rates from `balance.ExchangeRates`, a different service with
validated positive rates and `str` codes. A program that runs both calculators must provide both.

## Files

`ledger.blood` (inputs, rounding), `prices.blood` (the price service), `book.blood` (`PriceBook`),
`portfolio.blood` (`snapshot`), `calculate.blood` (the calculators), `row.blood` (`Row`,
`gapfill`), `metrics.blood` (weight, cost, trend), `bench.blood`.

## Running

```sh
bin/dx test                     # the whole gate, from the repository root
cd blood-trial
blood test holding              # 31 tests
blood test holding/laws_tests.blood --seeds 0:300
blood bench -k holding
```

Regenerating the fixtures: see the end of `../spec/holding.md`.

## Tests

- `fixture_tests.blood` runs 412 of the 415 cases; the other three are on the skip list with their
  reasons (difference 2 below). Oracle rows are compared in order and in every field. The number of
  cases of each kind, of rows (46 and 3,031) and of other values (30 and 1,788) is asserted, so
  nothing can drop out unseen, and a field nobody compares fails the test. `forward_at` and `reverse_at`
  must give the same rows as the calls that use services.
- `holding_tests.blood`: how often and for what range the services are asked, failures and their
  payloads, ties, `gapfill` and `snapshot` alone, rounding of inputs with more than 4 places, and
  a zero-allocation budget on a price lookup.
- `laws_tests.blood`: twelve laws on generated accounts. Series have no gaps from first price to
  today; quantity is the sum of trades on a priced day and the row repeats on others; amount is
  quantity times price rounded once; reverse from where forward ends retraces forward; going back,
  quantity is today's less the trades since; trade order across days, splitting a trade, and (with
  full market prices) the price paid do not matter; `gapfill` is idempotent; a rate of 1 is no
  rate; weights add up to 100; an average lies between its extremes.
- Mutation check, repeated by a second reader: 110 small changes to the library. All fail at
  least one test but one, in an arm that never runs (`reverse`'s `UnknownSecurity`).

## Differences from Ruby

1. **Nothing is saved.** What the materializer writes and deletes is in the specification.
2. **Unknown currencies fail earlier.** `money.Code` can only be made from a known code, so the
   caller gets `UnknownCurrency` when building a trade. Ruby raises when it first uses the price,
   and never if the price is outside the days covered or only `avg_cost` reads it. A `money.Code` is
   also always in capitals: for a trade saved in `eur`, which a CSV import allows, Ruby's `avg_cost`
   finds no rate and counts it at 1, and this one uses the EUR rate.
3. **Prices are converted when the book is loaded**, not at each lookup. The results are the same.
   A rate is looked up once per currency (Ruby looks it up for every price, see below), and a price
   too large to convert fails even if no day uses it.
4. **Ties Ruby leaves to the database** are decided by the order given: the first price or holding
   for a day wins. `snapshot` lists traded securities in the order of `trades`.
5. **A portfolio** is a list, not a hash. Two positions in one security add up.
6. **Inputs with more than 4 places** are rounded in the output. Ruby's columns cannot hold them.
7. **Number range.** `Decimal` has about 28 significant digits. Within the `decimal(19,4)` columns
   prices and amounts are exact. `weight` is a 28-digit quotient where Ruby's has 32 (compared to
   26 digits in the fixtures). In `avg_cost` and `trend`, a product of more than 28 digits, such as
   a rate with 25 decimals, is rounded silently by `checked_mul`.
   An average that PostgreSQL gives more digits than fit keeps as many places as do fit.
8. **`Trend`** has no colours or icons. `percent` takes Ruby's steps in `f64`, the only float here:
   ties between two tenths must fall as they do in Ruby.
9. **Not ported:** `Holding#name`, `#ticker`, `#trades`, `#destroy_holding_and_entries!`,
   `Trade.build_name`, `Trade#unrealized_gain_loss` and the price fetching in `Security::Provided`.

## Ruby behaviour kept on purpose

These look like bugs or surprises. Each is reproduced and has a case.

- **History is converted at today's rate.** `PortfolioCache#get_price` does not pass the price's
  date to `exchange_to`, so past values in a foreign currency move every day
  (`fwd-rate-of-today`). `avg_cost` does use the rate of each trade's day.
- **`avg_cost` ignores quantities.** 1,000 shares at 10 and 1 share at 40 cost 25 on average
  (`met-unweighted`). Its result carries the holding's currency although it was converted to the
  account's (`met-foreign-holding`).
- **A zero balance gives a weight of 1**, which the page shows as 1% (`met-zero-balance`).
- **Without a holding today, today's trades are lost.** Reverse carries yesterday's row forward,
  quantity included. A purchase today with no holding on record shows as a negative quantity on
  every day, today too (`rev-no-holding-today`).
- **Negative holdings.** Selling more than was bought gives negative rows (`fwd-oversold`). The
  model forbids them, but saving skips validation.
- **A holding dated after today sets the snapshot** (`rev-future-holding`).
- **A stale holding is taken as today's quantity**, and trades made since are undone from it
  (`rev-stale-holding-traded-since`).

## Blood features used

- Services and layers for the clock, prices and rates; a contract (`ensures is_daily`) on every
  function that returns a series; typed failures with payloads; `priv` fields on `PriceBook`;
  `money.Money` and `money.Code` for prices, so a price cannot lose its currency.
- Seeded tape tests with shrinking, test layers that count calls through `std.sys.Clock.Test`,
  `@budget`, `blood bench`.

Not used: refined types of its own (`balance.SCALE` is reused), the `verify` package (the laws
compare calculators with each other and with direct sums, which tapes do well), and
`std.time.Date` for dates (day numbers keep the arithmetic plain and match `balance`).

## Blood problems met

1. **A comprehension passed straight to a `[T]` parameter is mistyped.** With
   `priv fn order(dates: [i64]) -> Vec<u64>`, the call `order([t.date for t in items])` is refused:
   ``type_mismatch: expected `repro.Item<T0>`, found `[i64]` ``. Binding the comprehension to a
   `let` first works (`book.blood`, `calculate.blood`). *Fixed in Blood 0.0.22.*
2. **`priv fn Type.method` is visible only in its own file**, and the message says something else:
   ``no trait impl providing `new` for `holding.Portfolio` ``. Helpers shared between files are free
   functions (`price_at`, `place_of`).
3. **A `catch` covers the whole expression before it**, arguments included, so
   `Rate.new(number(r, "rate")?) catch { NegativeRate { .. } => .. }` must also handle what
   `number` raises. Bind the argument first.
4. **Tape tests run only on the VM**, which refuses a layer holding a `Vec`. The laws use
   stateless layers (`SecurityPrices.Made`, `Currencies.Any`), and `blood test holding --guard` or
   `--asan` refuses those twelve tests. Name the other test files to run them.

## Toolchain

| Command | Result |
|---|---|
| `blood lint holding` | 0 findings. It first reported a 72-byte `Copy` struct and a clone in a loop; both fixed |
| `blood lint --dead` | 5, all in `bench.blood` |
| `blood map --smells holding` | Highest complexity 14, `reverse_from`. Public functions have no production caller yet |
| `blood test --guard`, `--asan` on the 19 native tests | pass |
| `blood test --slowest 5` | The two fixture tests, about 90 ms each |
| `blood bench` | Ten securities, a price a day, a trade a week: one year 0.33 ms, ten years 3.4 ms forward and 3.5 ms in reverse |
