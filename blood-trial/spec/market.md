# Market data import

How the Ruby app fills `exchange_rates` and `security_prices` from its market data provider. Sources: `ExchangeRate::Importer`, `ExchangeRate::Provided`, `Security::Price::Importer`, `Security::Provided`, `MarketDataImporter`, `Account::MarketDataImporter`, `Provider::Response`. The case that shows a rule in a run of the Ruby code is named in brackets; what has no case was read in the code.

## One window

An importer is given a pair or a security, a first and a last day, and `clear_cache`. Both importers follow the same steps.

1. **No provider configured:** do nothing, answer 0. [`rates-no-provider`]
2. **Last day** = the earlier of the given last day and today. [`rates-future-end`]
3. **Read** what is stored from the first to the last day. A day with several prices (in different currencies) is one day.
4. **Nothing missing:** unless clearing, stop if every day is stored. The provider is not asked. A window whose first day is after its last has no days, so nothing is missing. [`rates-all-stored`, `rates-start-after-end`]
5. **First day to fill:** the first day with nothing stored; the first day of the window when clearing.
6. **Ask the provider** once, from 5 days before the first day to fill until the last day.
7. **It fails, or answers with an empty list:** write nothing. A failure is reported; an empty list is only logged. [`rates-error`, `rates-empty`]
8. **Opening value:** the provider's latest value on or before the first day **of the window** (not of the gap); else the value stored on exactly that day; else report an error and write nothing. A value stored on an earlier day, or the provider's first later value, is never used. [`rates-starts-late`, `rates-starts-late-stored`, `rates-stored-before-window`]
9. **Fill** from the first day to fill to the last. Each day takes the stored value, else the provider's; the other way round when clearing. A day with neither repeats the day before it, and the first repeats the opening value. [`rates-hole`, `rates-clear-hole`]
10. **Write** one row for each of those days, also for days that were stored already, in batches of 200, over any row with the same key. The answer is the number of rows.

Zero is a value like any other. If the provider lists a day twice, the last counts. Its answer may be in any order and may hold days outside the range; a day before the range can be the opening value. [`rates-zero`, `rates-twice`, `rates-unordered`, `rates-buffer-out-unfiltered`]

### Rates

- Key: from, to, date. The column has no fixed precision, so rates are stored exactly.
- **When the opening value comes from the provider it is stored as 0.** See finding 1. [`rates-weekend-start`]
- When nothing is written the answer is null, or 0 with no provider.

### Prices

- Key: security, date **and currency**. The column is `decimal(19,4)`: a price is rounded half away from zero [`prices-ties`], and one of 10^15 or more after rounding raises [`prices-too-large`]. Batches written before the failing one stay. [`prices-too-large-second-batch`]
- Currency of a row: what the provider gives for that day; else that of the day the provider lists first; else that of the earliest stored day in the window; else USD. It does not depend on where the price came from. [`prices-currency-carried`, `prices-currency-first-listed`, `prices-currency-stored-only`, `prices-currency-none`]
- When nothing is written the answer is 0.

## Name and logo of a security

Asked for when the name or the logo is blank (Unicode spaces count as blank), or when clearing. The answer replaces both, also with nothing. A failure is reported and changes nothing. [`details-*`]

## Which windows

### One account (`Account::MarketDataImporter`, part of every account sync)

Never clears; the last day is today.

- Rates, for each currency among the account's entries that is not the account's: into the account's currency, from the first such entry.
- Rates from the account's currency into the family's when they differ: from the day before the oldest entry, or yesterday with no entries.
- Then prices and details of each security the account traded, from its first trade in this account. `offline` is not looked at. [`account-offline`]

### Everything (`MarketDataImporter`, the daily job)

Last day today. `full` or `snapshot`; any other mode raises.

- First prices and details of every security that is not offline, traded or not: from its first trade in any account, or 31 days ago when never traded. Snapshot: 31 days ago.
- Then rates over all accounts of all families. An entry in a foreign currency needs its pair from the entry's day. An account in a currency foreign to its family needs its pair from its oldest entry or 31 days ago, whichever is earlier. A pair needed more than once is fetched once, from the earliest day. Snapshot: all from 31 days ago.

A provider failure affects only its own pair or security. A price too large raises, and nothing after it runs. The account sync rescues that; the daily job does not. [`account-one-error`, `all-full-too-large`]

## One value for one day (`find_or_fetch_rate`, `find_or_fetch_price`)

A stored value for the day wins (a price in any currency). Else the provider is asked for the day; no provider or a failure gives nothing. The answer is returned as it came. With `cache` it is also saved, for the pair and day **the provider names**:

- a row with the same key and value exists: nothing happens;
- one with the same key and another value: the uniqueness rule raises [`rate-lookup-answers-stored-day-differs`];
- no currency on a price, or no rate: raises [`price-lookup-no-currency`, `rate-lookup-no-rate`].

## Where Ruby touches the outside

| What | In the port |
|---|---|
| `Date.current` in both importers, both planners and `Account#start_date` | `balance.Calendar` |
| `ExchangeRate.where(pair, days)`, `find_by` | service `StoredRates` |
| `Security::Price.where(security, days)`, `prices.find_by` | service `holding.SecurityPrices` |
| `provider.fetch_exchange_rates`, `fetch_exchange_rate` | service `RateProvider` |
| `provider.fetch_security_prices`, `fetch_security_price`, `fetch_security_info` | service `PriceProvider` |
| `Provider::Registry` (is there a provider) | `is_configured()` of those two |
| Entries, trades, accounts, families, securities | arguments |
| `upsert_all`, `find_or_create_by!`, `security.update` | the returned rows and details |
| `Rails.logger`, Sentry | the returned outcome |

`Provider::Response` (success, data, error) is a typed failure, `ProviderError`. A provider that raises instead of answering would end the Ruby run; `with_provider_response` prevents that.

## Left undefined by Ruby or SQL

- **Two prices of a day in different currencies.** The query orders by date only and the last row wins. The fixtures list stored prices in the order Postgres gave. In a lookup the first row found wins.
- **Order of pairs and of an account's securities**: from `GROUP BY` and an unordered association. It decides only which imports have run when one raises.
- **NULL currency or date on an entry.** The columns allow it, the model does not. SQL drops an entry with no currency from both comparisons, but its date still counts as the account's oldest.
- **Floats.** The provider's JSON numbers are Ruby Floats. On the way into a rate column a Float is cut to 16 significant digits. [`rates-sixteen-digits`]

## Text

Currency codes are compared letter by letter: `usd` is another currency than `USD`, and gets rates of its own. [`account-edge-letter-case`, `rate-lookup-edge-letter-case`] Tickers and exchanges are capitals because `Security` turns them into capitals when it is saved.

## Findings in the Ruby code

1. **Rates are stored as 0 at the start of a window that opens on a day the provider skips.** `ExchangeRate::Importer#start_rate_value` ends in `&.last`, which is the provider's rate *object*; the price importer has `&.last&.price`. The object goes into the row, and Rails turns it into 0. All days until the provider's first rate in the window get 0, so amounts in that currency convert to nothing. Those days then count as stored, so only `clear_cache` can repair them, and it writes 0 again if the window still opens there. If the provider has no weekend rates, a foreign account opened on a Monday hits this: its window starts on the Sunday. No Ruby test sees it: the one that runs this path only checks that rows were added. [`rates-weekend-start`, `account-nothing-foreign`]
2. **A gap late in the window is filled with the value of the window's first day**, not of the day before the gap. With 2 stored on the first day and 2.9 on Friday, the missing Saturday becomes 2, even if the provider's answer includes Friday. The daily job meets this each time today has no value yet. Like finding 1 it is permanent, as the day is then stored. [`rates-stale-start`, `rates-stale-start-asked`, `prices-stale-start`]
3. **With finding 1, the same gap becomes 0** when the window is short enough for the 5-day buffer to reach its first day. [`rates-start-short-of-gap`]
4. **A stored price is copied under another currency.** The price is the stored one and the currency the provider's. 22 EUR stored on a day after the gap also becomes 22 USD, as a second row. [`prices-currency-relabel`]
5. **The conversion to New York time does nothing.** `Date.current.in_time_zone("America/New_York").to_date` takes midnight *in* New York on the app's date and returns the same date. Between midnight UTC and midnight in New York the provider is asked for tomorrow, which the comment says cannot happen. [`rates-early-hours`]
6. **Values the provider publishes later are never picked up.** Today is filled with yesterday's value if today's is missing, and is then stored.
7. **The two planners disagree by a day.** For a foreign account the account sync starts the day before the oldest entry, where the balances start; the daily job starts at the entry. [`account-foreign-account`, `all-full-foreign-account`]
8. **`clear_cache` cannot remove a price in another currency**, because the currency is part of the key. [`prices-clear-currency-stored-other`]
9. **Name and logo are fetched again on every sync** for a security whose logo the provider does not know, and a known name can be replaced with nothing. [`details-forgets`]
10. **`ExchangeRate.import_provider_rates` says it returns an Integer** but returns nil when it writes nothing.
11. **`get_first_required_exchange_rate_date` is never called.**

## Fixture format

`fixtures/market.json` holds 18 cases, one for each test of the five Ruby test files; `expected` has only what the test asserts, and `calls` is what its mock demands. `fixtures/market_oracle.json` holds 949 cases produced by running the Ruby code; the 340 with `edge` in their id were added when the port was audited.

A case has the tables it starts from (`families`, `accounts`, `entries`, `securities`, `stored_rates`, `stored_prices`), a `provider`, the `kind` with its arguments, and `expected`. Dates are `date_offset`, days from today; today is the UTC date of `now`, or 2026-06-15. An entry with a `security` is a trade. Numbers are strings.

`kind` is `rates` or `prices` (one window: `start`, `end`, `clear_cache`), `details`, `account`, `all` (`mode`, `clear_cache`), `mode`, `rate_lookup` or `price_lookup` (`cache`).

`provider` is null when none is configured. `rates` (by pair) and `prices` (by ticker) list what it knows; it answers with the days asked for, or with everything if `unfiltered`. `rate_on`, `price_on` and `details` are its single answers. `{"error": ..}` is a failed request. What is not listed is an empty answer, or a failure for a single one. The Ruby side reads the numbers as the app's JSON client does, or as exact decimals if `exact`.

`expected`:

| Member | Meaning |
|---|---|
| `calls` | Requests: `rates FROM TO first last`, `prices TICKER MIC first last`, `details TICKER MIC`, `rate`/`price` with one day |
| `reported` | Class names of the errors sent to Sentry |
| `result` | What the importer returned (one window) |
| `error` | What it raised: `out_of_range`, `invalid_record`, `invalid_mode` |
| `found` | What a lookup returned |
| `upserted_rates`, `upserted_prices` | Rows given to `upsert_all`, as their columns store them |
| `table_rates`, `table_prices`, `securities` | The tables afterwards |
| `grown`, `prices_on` | Test layer only: a table has more rows than before; how many prices a day has |

In the oracle layer a list that is not there is empty.

To regenerate (the output is the same every time) and to check the transcribed cases:

```sh
bin/dx oracle test/models/exchange_rate/importer_test.rb test/models/security/price/importer_test.rb \
  test/models/market_data_importer_test.rb test/models/account/market_data_importer_test.rb test/models/exchange_rate_test.rb
bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/market.rb verify
bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/market.rb
```

The first command also loads the schema, once per database. Each case is built from truncated tables inside a transaction that is rolled back.
