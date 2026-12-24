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
| `rate.blood` | `Rate`: positive, at most 13 significant digits; `is_quotable`; `convert` |
| `quote.blood` | `Quote`, `Pair`, `Refusal`, `Span`, the `Quotes` store (quotes, and the days a source was asked about) and `Quotes.Memory` |
| `sqlite.blood` | `Quotes.Sqlite` and `migrations` (versions 700 and 701, tables `rate_quotes` and `rate_asked`) |
| `rates.blood` | `Answer`, the `Rates` service and its rules, `Rates.Over(pivot)` |
| `convert.blood` | `convert` for one amount, `convert_series` for a daily series |
| `import.blood` | the `Source` service, `Source.Memory`, `import`, waiting for a busy source |
| `adapters.blood` | the ported packages' rate services on top of `Rates`, and `Gaps` |
| `currencies.blood`, `currencies_data.blood` | `AllCurrencies`: all 179 currencies, compiled in. The data is written by `tools/currencies.rb` |
| `frankfurter/` | `Frankfurter`, a `Source` over HTTPS, and a small program to try it by hand (`run`, `explain`) |

## Rules

- **Same currency:** exactly 1, whatever is stored.
- **One quote per pair and day.** USD to EUR and EUR to USD are the same row, which remembers which
  way round it was quoted, so the two directions cannot contradict each other.
- **Which rate counts:** the pair's own latest quote on or before the day, or the cross through the
  pivot (EUR) if that is from a later day. On the same day the pair's own goes first. A cross is as
  old as the older of its two quotes. Nothing after the day is ever looked at.
- **Carrying forward** has no limit, but the answer says how old it is. `answer.within(7)` turns
  anything older into `.Missing`. An age of more days than an `i64` counts is `std.i64.MAX`.
- **Days.** `Rates.rate` answers for any day at all. `Rates.daily`, and so `convert_series` and
  `quotes_into`, are refused with `Refusal.BadDay` when a day of the range lies outside `FIRST_DAY` to
  `LAST_DAY` (1900 to 2199, the days the ledger accepts), also for a currency against itself: an answer
  never has more than 300 years of days. A range whose last day is before its first is empty, not
  refused. Quotes are stored only for days within the same bounds.
- **Missing is `.Missing`**, never 1.
- **Rounding.** A quote is kept exactly. An inverse is 1 divided by the quote; a cross is one quote
  (or inverse) divided by the other. Divisions are done to 28 decimal places and the result is
  rounded once more, half away from zero, to 13 significant digits. A rate times its inverse is
  therefore within about 1e-12 of 1. A converted amount is rounded once, half away from zero, to the
  ledger's 4 places. There and back again is off by at most `0.00005 x rate back + 0.00005` plus
  about 1.1e-12 of the amount.
- **Bounds.** A quote lies between 0.00000001 and 100,000,000, so that every cross keeps its 13 digits.
  An inverse stays within these bounds, but a cross may leave them by a factor of up to 100,000,000:
  it is still an answer, `Rate.is_quotable` says it is not a quote, and typing it back in
  (`Rates.enter`) or storing it (`Quotes.put`) is refused with `Refusal.Unquotable`, in both stores,
  leaving them unchanged. Zero and negative rates are refused everywhere (`BadRate.OutOfBounds`).
- **Typed rates** (`Rates.enter`) replace what was there; importing never replaces them;
  `Rates.forget` takes one back, and the next import fetches that day again.
- **Importing** stores only what the source says: a gap has no row, and reading carries over it. It
  asks from a week before the first day, only for the span with missing days plus the last week (which
  sources revise), 366 days at a time, each stored before the next is asked for. Doing it again changes nothing
  unless the source changed its mind. A currency the source does not know is listed in
  `Report.unserved`.
- **Days the source has nothing for** (a weekend at a bank, the years before a currency existed) are
  not asked about again. The store remembers the days of every answered request (`Quotes.asked`,
  `Quotes.note_asked`; table `rate_asked`), per pair, as spans. A day counts as settled when it has a
  quote or was asked about, and is more than `SETTLING_DAYS` old. Taking a typed rate back
  (`Rates.forget`) makes its day one that was never asked about, so the next import fetches it.
  `Order { refresh: true }` asks for everything regardless. Before this, an import from 1999 asked for
  all 28 years again every time, because bitcoin has no rates before 2010.
- **A busy source** (`SourceError.Busy`, status 429) is waited for and asked again: for as long as it
  says (`Retry-After`), or 60 seconds when it does not say, at most 3 times for one request. After
  that, or when it asks for more than 300 seconds, the import fails with `Busy` and keeps the years
  it has; doing it again continues from there. The wait is `std.sys.Clock.sleep`, so `import` needs
  `std.sys.Clock` and a test's clock (`std.sys.Clock.Test`) does not really wait. `Report.requests`
  counts the refused requests too, and `Report.waited` the seconds. Only requests for rates are
  repeated, not the list of currencies.

## The source

`https://api.frankfurter.dev/v2`: keyless, blended central bank rates. On 2026-12-24 it knew
164 of our 179 currencies (not BGN, BYR, CLF, CUC, GBX, SKK, SLL, STD, XBA, XBB, XBC, XBD, XFU, XTS,
ZMK). Things to know: its v1 is marked deprecated; one unknown currency fails a whole request with status 422, so the importer
asks what is served first; today's rate is there but changes during the day; its blended rate is not
the ECB's reference rate (1.0692 against 1.0678 dollars on 2026-12-23).

**It limits old ranges.** Ranges that start before 2021 are limited to 10 requests a minute for one
address (its own message, seen on the Mac on 2026-12-24 during a 2015 to 2026 import, which takes 12
requests). The importer waits and asks again (see Rules), so that import now takes a minute longer
instead of failing. The limit could not be provoked again from the cloud machine (60 old ranges in
under a minute were all answered, probably because requests leave it from many addresses), so
`recorded/rate_limited.json` is the body rebuilt from the message that was seen, in the form of the
recorded 422, and not a byte-for-byte recording; whether the server sends `Retry-After` is not known.
Later that day, from the cloud machine, the program met the real limit and got through it: a 1999 to
2026 import of four currencies took 30 requests, was refused twice, waited 60 seconds each time and
finished (36,663 rates, 2 minutes 8 seconds). Run again at once it made 1 request, for the last week, in
half a second. The 2015 to 2026 import (17,531 rates in 12 requests, 4 seconds) was not refused there.
A 429 could still not be recorded with its headers: requests made with curl from the same machine were
never refused. Each wait was the 60 seconds used when no `Retry-After` is given, so the server either
sends none or sends 60. Answers come with `cache-control: public, max-age=86400`.

**It revises its rates, and not only the last week's.** The recording `recorded/rates.json` was
fetched again a few hours later on 2026-12-24: 21 of its 31 rates had changed (22 at 10:15 UTC, when
the dollar of the 24th had moved from 1.0689 to 1.0687). Twenty changed by
about 0.001% to 0.01% (the last digit), on every day from the 17th to the 24th; bitcoin on the 23rd
changed by 1.41% (0.000023323 to 0.000022994), a day for which few of its sources had reported yet.
The rates of 2026-12-10 had not changed between two fetches hours apart. The reason is the blend:
`/v2/providers` lists 133 sources, and some deliver daily rates late (on 2026-12-24 FBIL had reached
the 17th and FRED, which publishes weekly, the 18th) or a month at a time (HKMA, SBP and BOU had
reached 2026-11-30). When such a source reports, the blended rate of each day it covers changes. So
a day can change weeks later, by a little; `SETTLING_DAYS` (7) asks again only for the last week,
and the 17th, which changed, was already outside it. `Order { refresh: true }` asks again for
everything in a range. No test depends on live values: all of them read `recorded/`, and none uses
the network.

    blood build rates.frankfurter.main -o /tmp/fetch-rates
    /tmp/fetch-rates /tmp/rates.db 2025-12-01 2026-12-24 USD GBP JPY BTC

Run on macOS on 2026-12-24 over Blood's own TLS: 1,979 rates in 2 requests; again, 34 unchanged and none
written. In the Linux container: 1,094 rates in 1 request; from 2015-01-01, 17,531 rates in 12 requests. TLS here is unaudited; a wrong rate from a tampered connection would not be noticed.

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
| A rate of zero or less is valid and saved (`ExchangeRate` validates presence only, and the column has no check) | Refused: `BadRate.OutOfBounds` when read, `Unreadable` from a source |
| Any rate, any day | A quote lies within the bounds and between 1900 and 2199 |
| A request that breaks off is made again twice, 50 ms apart (Faraday's retry in `Provider::Synth`); nothing waits for a rate limit (read in the code, not run) | A busy source is waited for and asked again, 3 times at most. A request that breaks off is not repeated here: wrap the client in `http.Client.Retry` |

## Tests

60 (49 here, 11 in `frankfurter/`). None uses the network or waits: `frankfurter/recorded/` holds real
answers from 2026-12-24 (and one rebuilt, see The source), the fetch program runs on a stubbed client and
captured output, and waiting is done on `std.sys.Clock.Test`. The contract runs against both stores, and
generated sessions compare them (60 ordinary, 40 at the bounds, 40 of asking and taking back checked against
a plain set of days). Laws (`verify`): the answer against a scan
of all quotes checked by multiplication, same currency, inverses, nothing from the future, a range against
its days, there and back, importing twice and in halves.
`fixtures/currency_formats.json` is written by the running Rails app (`tools/oracle/currencies.rb`): every
field of every currency, and three amounts formatted in each; `ruby tools/currencies.rb --check` says whether
`currencies_data.blood` still matches `config/currencies.yml`.

Fault injection (`bin/dx mutate`), twice. The builder's 54 one-line faults: 53 caught, and the last, storing
currencies nobody asked for, once a test was added. A later 122 across `rate`, `quote`, `convert`, `rates`,
both stores, the importer, the waiting, the adapters, the fetcher and its program: 111 caught. The 11 that
survived each changed something a caller could see, each got a test, and all 11 are caught now: the values
of `FIRST_DAY` and `LAST_DAY`, the 300 second limit, a currency wanted twice, typed rates counted over
several years, the range of `Source.Memory`, the days asked for when currencies lack different ones (three
faults), the 200 bytes kept of an answer that is not JSON, and the program's line about waiting.
A further 30 on the remembered days (joining and parting spans, both stores, the importer): all caught.
An independent check added 25 of its own: 24 caught; the one left is the arm in the fetch program that
passes `Unquotable` on to `explain`, which nothing in that program can raise.

## Integration notes

1. **Migrations.** Add `rates.migrations()` (700 and 701) to the list the app migrates with. It touches no other table.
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

Open questions, recorded here and not decided:

- Whether a carried rate should have an age limit in reports.
- Whether to prefer the ECB's own rates (`&providers=ECB`, fewer currencies, no weekends) to the blended ones.
  The ECB's are not revised; the blended ones are (see The source).
- **Rates of zero or less.** Rails accepts them: on 2026-12-24 the running app said `valid?` and saved
  `ExchangeRate` rows with rates 0 and -1.5 (`bin/dx rails`, test database, rolled back). The port refuses
  them, because a rate must have an inverse and a conversion at zero or below is never meant. If data is
  ever brought over from a Rails database, such rows would have to be left out or the rule changed. Which,
  is for the product to decide.
- How far back to ask again for revised rates (`SETTLING_DAYS`): a week misses the late sources, a longer
  span costs no more requests but rewrites more rows.
