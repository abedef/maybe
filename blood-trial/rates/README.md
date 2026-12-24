# rates

What a currency was worth on a day, from stored quotes: one service for every rate lookup in the
app. It depends on `money`, `balance`, `transfer` and `sql`, not on `ledger`, so that `ledger` can
use it. Fetching is a package of its own, `rates.frankfurter`, so that nothing else needs network
access.

```blood
provide { rates.AllCurrencies, rates.Quotes.Sqlite, balance.Calendar.Utc, rates.frankfurter.Frankfurter } {
    let eur = money.Code.of(rates.PIVOT)?
    rates.import(rates.Order { base: eur, wanted: [usd, gbp], first, last: today })?
    provide { rates.Rates.Over(eur) } {
        rates.Rates.rate(usd, gbp, day)?        // .OnDay, .Carried (from which day, how old), .Missing or .Same
        rates.convert(amount, gbp, day)?        // fails NoRate when nothing is known
        rates.Rates.enter(usd, gbp, day, rate)? // typed by hand
    }
}
```

| File | Holds |
|---|---|
| `rate.blood` | `Rate`: positive, at most 13 significant digits; `convert` |
| `quote.blood` | `Quote`, `Pair`, `Refusal`, the `Quotes` store and `Quotes.Memory` |
| `sqlite.blood` | `Quotes.Sqlite` and `migrations` (version 700, table `rate_quotes`) |
| `rates.blood` | `Answer`, the `Rates` service and its rules, `Rates.Over(pivot)` |
| `convert.blood` | `convert` for one amount, `convert_series` for a daily series |
| `import.blood` | the `Source` service, `Source.Memory`, `import` |
| `adapters.blood` | the ported packages' rate services on top of `Rates`, and `Gaps` |
| `currencies.blood`, `currencies_data.blood` | `AllCurrencies`: all 179 currencies, compiled in. The data is written by `tools/currencies.rb` |
| `frankfurter/` | `Frankfurter`, a `Source` over HTTPS, and a small program to try it by hand |

## Rules

- **Same currency:** exactly 1, whatever is stored.
- **One quote per pair and day.** USD to EUR and EUR to USD are the same row, which remembers which
  way round it was quoted, so the two directions cannot contradict each other.
- **Which rate counts:** the pair's own latest quote on or before the day, or the cross through the
  pivot (EUR) if that is from a later day. On the same day the pair's own goes first. A cross is as
  old as the older of its two quotes. Nothing after the day is ever looked at.
- **Carrying forward** has no limit, but the answer says how old it is. `answer.within(7)` turns
  anything older into `.Missing`.
- **Missing is `.Missing`**, never 1.
- **Rounding.** A quote is kept exactly. An inverse is 1 divided by the quote; a cross is one quote
  (or inverse) divided by the other. Divisions are done to 28 decimal places and the result is
  rounded once more, half away from zero, to 13 significant digits. A rate times its inverse is
  therefore within about 1e-12 of 1. A converted amount is rounded once, half away from zero, to the
  ledger's 4 places. There and back again is off by at most `0.00005 x rate back + 0.00005` plus
  about 1.1e-12 of the amount.
- **Bounds.** A quote lies between 0.00000001 and 100,000,000, so that every cross keeps its 13 digits.
- **Typed rates** (`Rates.enter`) replace what was there; importing never replaces them;
  `Rates.forget` takes one back, and the next import fetches that day again.
- **Importing** stores only what the source says: a gap has no row, and reading carries over it. It
  asks from a week before the first day, only for the span with missing days plus the last week (which
  sources revise), 366 days at a time, each stored before the next is asked for. Doing it again changes nothing
  unless the source changed its mind. A currency the source does not know is listed in
  `Report.unserved`.

## The source

`https://api.frankfurter.dev/v2`: keyless, blended central bank rates. On 2026-12-24 it knew
164 of our 179 currencies (not BGN, BYR, CLF, CUC, GBX, SKK, SLL, STD, XBA, XBB, XBC, XBD, XFU, XTS,
ZMK). Things to know: its v1 is marked deprecated; one unknown currency fails a whole request with status 422, so the importer
asks what is served first; today's rate is there but changes during the day; its blended rate is not
the ECB's reference rate (1.0692 against 1.0678 dollars on 2026-12-23).

    blood build rates.frankfurter.main -o /tmp/fetch-rates
    /tmp/fetch-rates /tmp/rates.db 2025-12-01 2026-12-24 USD GBP JPY BTC

Run on macOS on 2026-12-24 over Blood's own TLS: 1,979 rates in 2 requests; again, 34 unchanged and none
written. In the Linux container: 1,094 rates in 1 request. TLS here is unaudited; a wrong rate from a tampered connection would not be noticed.

## The ported calculators

They cannot be told "missing": their services answer `.None`, and most then use 1. So every adapter
notes what it could not answer in `Gaps`, and the caller must finish with `Gaps.check()?` before
using the result.

| Package | How |
|---|---|
| `balance` | `ForBalance` provides `balance.ExchangeRates` |
| `money`, `holding` | `ForMoney` provides `money.Rates` |
| `transfer`, `income` | `ForTransfer` provides `transfer.ExchangeRates` |
| `sheet` | `quotes_into(target, sources, first, last)`: a quote for every day, since `sheet` looks for the exact day |

`market` is not adapted: `rates.import` replaces its rate half. `holding` still converts every past day at
today's rate, as Rails does; that is decided inside it.

## Differences from Rails

| Rails | Here |
|---|---|
| A missing rate counts as 1 in the balance sheet, the income statement and balances | `.Missing`, `NoRate` or a `Gap` |
| Reports look for the exact day, charts for the latest before it | One rule for all |
| The importer writes gap days as rows, so a later correction leaves the copies wrong | Gaps have no rows |
| `ExchangeRate::Importer#start_rate_value` takes a record for a number, so a start day without a rate is stored as 0 (see `market/README.md`) | A rate is more than zero |
| USD to EUR and EUR to USD are unrelated rows; no inverses, no crosses | One row, both derived |
| The end day is clamped to today in New York | Clamped to `balance.Calendar`'s today (UTC) |
| No rates by hand | `Rates.enter` |

## Tests

39 (34 here, 5 in `frankfurter/`). None uses the network: `frankfurter/recorded/` holds real answers from
2026-12-24. The contract runs against both stores, and 60 generated sessions compare them. Laws
(`verify`): the answer against a scan of all quotes checked by multiplication, same currency, inverses,
nothing from the future, a range against its days, there and back, importing twice and in halves.
`fixtures/currency_formats.json` is written by the running Rails app (`tools/oracle/currencies.rb`): every
field of every currency, and three amounts formatted in each. Fault injection (`bin/dx mutate`, 54 one-line
faults) caught 53; the last, storing currencies nobody asked for, was caught once a test was added for it.

## Integration notes

1. **Migrations.** Add `rates.migrations()` (700) to the list the app migrates with. It touches no other table.
2. **Layers.** At the root: `rates.AllCurrencies`, `rates.Quotes.Sqlite`, `rates.Rates.Over(EUR)`. The app needs
   network capabilities only where it provides `Frankfurter`.
3. **`ledger`.** `ledger.CURRENCY` goes: `NewAccount` gets a currency, and the ledger one reporting currency (a
   setting). `Book.overview` adds balances up as they are; it has to convert each with
   `convert(balance, reporting, today)`. `Standing` should carry both amounts, and `Overview` the accounts that
   could not be converted and the age of the oldest rate. `Refusal` needs no "missing rate" variant:
   an overview with one unknown currency should still show the rest and say the total is incomplete. `Book` is
   plain data, so either `overview` gets `needs { rates.Rates }` or the rates are read first and passed in; the second
   keeps `Book` free of services.
4. **Entries** are in their account's currency today and need no change. If an entry may have its own, `balances.blood`
   must provide `ForBalance` instead of the empty rates of `balance.forward_at`, and check `Gaps`.
5. **`Amount` keeps 4 places.** That is too coarse for bitcoin (8) and exact for all others.
6. **Screens.** Currency picker when an account is opened (`money.Currency.options()`); amounts written with
   `money.Money.format`; the account list shows its own currency and the converted amount; net worth shows "rate from
   3 days ago" or "2 accounts not included"; a small form for `Rates.enter`, for currencies that are not served.
   This package has no panel.
7. **Importing** should run when the app starts and once a day, off the UI thread, for the currencies of all accounts,
   from the oldest entry. Wrap the client in `http.Client.Retry`. Without a network everything works on what is stored.
8. **Net-worth history:** `convert_series` per account, then add up; do not draw days in `missing`.
9. **Speed is not measured.** One lookup is up to three indexed queries. For a calculator that asks thousands of
   times, load `quotes_into` once and give it to the package's own `Memory` layer.

Open questions: whether a carried rate should have an age limit in reports, and whether to prefer the ECB's own
rates (`&providers=ECB`, fewer currencies, no weekends) to the blended ones.
