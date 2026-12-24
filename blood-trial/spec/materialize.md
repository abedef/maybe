# Materializers

Source: `app/models/balance/materializer.rb`, `app/models/holding/materializer.rb`,
`app/models/account/syncer.rb`, and the tables in `db/schema.rb`.
Fixtures: `fixtures/materialize.json` (4 cases from the Ruby tests), `fixtures/materialize_oracle.json`
(342 accounts, 469 syncs run by Rails), `fixtures/materialize_edges.json` (239 more accounts, 448
syncs, in the same format) and `fixtures/materialize_schema.json` (what Postgres says of the nine tables
Rails made).

A sync recalculates an account's whole history and makes the `holdings` and `balances` tables say it.
The calculations are `holding.md`, `balance_forward.md` and `balance_reverse.md`; this is what
surrounds them.

## Steps

```
strategy = reverse if the account has a plaid_account_id, else forward     (Account::Syncer)

in one transaction:
  # holdings
  rows = forward: from the trades;  reverse: from the trades and all saved holdings
  upsert rows by (account, security, date, currency)
  forward only: delete the account's holdings
      dated before (first entry of any kind, or today) - 1 day,
      or of a security in none of its trades (all of them when it has no trades)

  # balances: they read the holdings table as the step above left it
  rows = the strategy's calculator, from the entries and every saved holding
  upsert rows by (account, date, currency)
  delete the account's balances dated before the first row or after the last
      (any currency; nothing when there are no rows)

  # account
  forward only:
      newest = the account's balance with the latest date in the account's own currency
      account.balance, cash_balance = newest.end_balance, newest.end_cash_balance   (0, 0 without one)
      written, and updated_at moved, only if one of the two changes
```

Upsert: a new row gets both timestamps; an existing one keeps `id` and `created_at` and has every
amount and `updated_at` overwritten, whether or not anything changed. No model validation runs, so
negative holdings are saved.

Rows are labelled with the account's currency exactly as the account spells it (`usd` stays `usd`);
rates are looked up in capitals.

## Failures

Any failure undoes the whole sync, holdings included. The fixtures name them:

| `error` | Ruby | When |
|---|---|---|
| `unknown_currency` | `Money::Currency::UnknownCurrencyError` | an entry, a holding still saved after the purge, or a price that a day uses, in a currency not in the table; or the account itself, once there is something to convert |
| `numeric_overflow` | `ActiveRecord::RangeError` | a stored or generated column over `numeric(19,4)` |
| `nil_amount` | `NoMethodError` | reverse, no current anchor and `accounts.balance` NULL |
| `no_currency`, `not_null` | `ArgumentError`, `NotNullViolation` | `accounts.currency` NULL, with and without entries |
| `invalid_account` | `RecordInvalid` | forward, and the account's name or currency is blank (NULL, empty, or Unicode white space alone): `update!` validates even when nothing changes |

Also seen in Rails, but not in the fixtures: a forward sync fails with `RecordInvalid` when
`accounts.accountable_id` is NULL ("Accountable must exist") or `status` is unknown, and any sync fails with
`NoMethodError` when a trade entry has no `trades` row. A valuation entry without its `valuations` row counts
as a reconciliation.

Going back, today is priced by today's saved holdings only. A market price dated today is never looked at,
so one in an unknown currency does not matter [`edge-price-today-linked`]; one of yesterday does
[`edge-price-yesterday-linked`].

An account in an unknown currency with no entries and no holdings is synced: nothing looks at it.

## Consequences worth knowing

Ids of the cases that pin them are in brackets.

- **Holdings in another currency are counted twice.** The currency is part of the key, so a holding
  the bank reported in EUR for a USD account stays, and the calculated USD row is added beside it.
  The balances sum every holding of the day. Ten shares worth 300 USD count as 600, and the account's
  cash is 300 too low [`hold-reverse-foreign`]. Changing an account's currency does the same to its
  whole history [`seq-currency-changed`]: neither strategy ever deletes the old rows.
- **A reverse sync feeds on its own output.** It reads the holdings it saved last time as prices and as
  today's quantity. With a trade today that the bank has not put in a holding yet, the first sync
  says 8 shares were held yesterday and the second, on the same ledger, says 6; the truth is 10
  [`seq-drift`]. Forward syncs do not have this: they ignore saved holdings, and repeat exactly.
- **Reverse deletes no holdings.** Securities sold long ago, days before the account opened, and
  leftovers of a deleted trade all stay [`hold-reverse-keeps`].
- **Forward leaves some stale holdings.** Those after today [`hold-future-stays`], where they also
  stretch the balances to their date, and those of a traded security on days before its first price
  [`hold-purge-before`], where they distort the balances.
- **The account can end up with a balance that is not today's.** The balances run to the last entry or
  holding: the newest may be in the future [`acct-newest-is-future`] or days old
  [`acct-stops-before-today`].
- **The account gets `end_balance`, not `balance`.** They differ after a trade on a cash account: with a
  purchase of 30 today the account shows 100, and the next day 70, with nothing new in the ledger
  [`acct-end-not-balance`].
- **An account with nothing goes to zero** when synced forward, whatever its balance was
  [`fwd-empty-*`].
- **Balances in other currencies** are purged outside the new dates and kept inside them
  [`bal-purge-currency`].

## Database, clock and network

| Ruby | Here |
|---|---|
| Queries spread through the calculators, some once per security or per price | loaded once, up front |
| `Balance.transaction` | one transaction |
| `Date.current`, read many times | `balance.Calendar`, asked once. Rails syncing over midnight can mix two days |
| `Time.now` in each materializer, and again in `update!` | one `now` argument |
| `CURRENT_TIMESTAMP` for `created_at` of new rows (Postgres's clock) and `Time.now` for `updated_at` (Ruby's): a new row's two timestamps differ, and either may be the later | both `now` |
| `ExchangeRate.find_or_fetch_rate`: may call Synth and save a rate, inside the transaction | stored rates only |
| `Account::MarketDataImporter`, before the materializers; its errors are swallowed | not part of this piece |
| `auto_match_transfers!`, after them | the `transfer` package |

## Left undefined by Ruby

- Which of two market prices of a security on one day, or of two saved holdings on one day, in
  different currencies counts: no complete `ORDER BY`. The port takes the one with the earlier `created_at`,
  then the lower id.
- Several anchors of one kind: the lowest `valuations.id`, a random UUID. The port does the same.
- Trades with one date and one `created_at`.
- Two syncs of one account at once: neither side locks the account. The upserts are safe; the purge of
  one can delete what the other just wrote.

## Fixture format

`materialize_oracle.json` and `materialize_edges.json`: each case has `account` (`type`, `currency`, `balance`, `cash_balance`,
`linked`, optional `name`), what is saved at the start (`entries`, `prices`, `exchange_rates`,
`holdings`, `balances`), `securities` (their names sort as their ids do) and `syncs`. Every `day` counts
from today, 2026-06-15. Ids and `created_at` rise in the order listed.

A sync is run as the syncer would unless it says otherwise: `strategy` calls the materializer directly,
`only: "holdings"` just the holdings one, `given_rows` stubs both calculators as the Ruby tests do.
Before it runs, `currency`, `linked`, `remove_entries` (positions in the order added) and further
lists change the account; `days_later` moves today.

`expected` has one item per sync: `error` if it failed, and then the whole contents of the two tables
for the account and the account's two amounts, as Postgres prints them. `balance_columns` and
`holding_columns` name the columns. `origin` is the sync that first saved a row and `written` the last
that wrote it, 0 being the state before the first: they show which rows were kept. The script stops if
a sync touches another account or writes market data.

`materialize.json` lists what each Ruby test asserts: row counts, and columns by name.

## Regenerating

```sh
bin/dx oracle test/models/balance/materializer_test.rb test/models/holding/materializer_test.rb  # once: loads the schema
bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/materialize.rb         # the three oracle files
bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/materialize.rb verify  # materialize.json against Rails
blood-trial/tools/oracle/materialize_interop.sh   # Rails and Blood on the same tables, both ways
```

Every case starts from emptied tables in a transaction that is rolled back; the output is the same on
every run. The last script works in a database of its own and drops it.
