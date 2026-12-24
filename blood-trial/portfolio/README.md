# portfolio

What an investment account holds: securities, trades, prices, and the holdings, cost and value that
follow from them. Quantities and prices per day come from the [`holding`](../holding/README.md) package,
which is used as it is; its known Rails bugs are corrected or kept out here (see "Differences from Rails").

| Package | Holds |
|---|---|
| `portfolio` | types and `Refusal`, `Book` (every decision), `service Portfolio` and its `Memory` layer, `History`, `Request`/`Reply`, `service Prices` and `refresh` |
| `portfolio.file` | `Sqlite`, the same service in the ledger's file, and `migrations()` (version 600) |
| `portfolio.online` | `Yahoo`, daily closes over Blood's TLS; a command to try it |
| `portfolio.panel` | `State`, `Msg`, `update`, `draw` of the holdings table and the trade form; `Desk` for tests |
| `portfolio.pictures` | a command that draws the panel into PNG files (macOS) |

They are separate because each brings something the others can do without: SQL, the network, a window.

```blood
provide { sql.sqlite.Open(path, .{}), db.Sqlite, portfolio.file.Sqlite } {
    db.prepare()?
    sql.migrate(portfolio.file.migrations())?
    let trade = portfolio.Portfolio.add_trade(portfolio.NewTrade { account, security: .Ticker("AAPL"), day, side: .Buy, shares, price })?
    let h = portfolio.Portfolio.history(account, today, 90)?
    let days = h.worth(ledger.Ledger.statement(account, today, 90)?.history)?   // cash and holdings, a day each
}
```

## Rules

- **A trade** is a buy or a sale of more than no shares at more than nothing, on or after the day the
  account opened, in an investment account. Shares and prices have at most four decimals.
- **A ticker nobody has used** adds a security in the account's currency, in the same write as the trade.
- **Nothing is sold that is not held.** At the end of no day may an account have sold more than it had
  bought. A day's buys count before its sales, in whatever order they were typed. An edit or a deletion that
  would break a later sale is refused too, and the refusal names that sale's day.
- **A refused operation changes nothing**, in memory or in the file.
- **A price of the day** is the typed or fetched one, else that of the day's first trade in that account. A
  fetched price never replaces a typed one.
- **A missing price is said, never assumed.** On a day without one, `Holding.priced_on` is the earlier day
  its price is from, `missing()` lists the security and day, and `worth` answers `.Estimate` in place of
  `.Known`. Weekends and holidays are such days: no source has a price for them.
- **Value** is shares times price, exact to eight places. `Known` and `Estimate` totals are exact sums.
- **Cost** is the average cost: buys add what they cost, a sale takes away its share of the cost so far,
  rounded to eight places, and selling everything leaves nothing.
- **Cash.** Trades are not ledger transactions, so the ledger's balance of an investment account ignores
  them. `DayHoldings.cash(balance)` takes off what the trades cost up to that day. It may be negative.
- **Too large.** Changes are refused (`TooLarge`) once the most shares ever held times the highest price
  ever recorded, or the sum of all trades, would pass 922,337,203,685,477. Selling part of a holding is also
  refused when its cost times the shares sold passes about 79 octillion (7.9 * 10^28), which a `Decimal` cannot hold.
- **One currency.** A trade in a security priced in another currency than the account's is refused.
- **No fees.** Rails has no fee on a trade: it is an ordinary transaction, and so it is here.

## Prices from the network

Checked from this machine on 2026-12-24:

| Source | Result |
|---|---|
| Stooq CSV | answers with a page that makes a browser prove itself with JavaScript. Not used, and not worked around |
| Yahoo's chart endpoint | works without a key, over Blood's TLS; `429` to `curl`'s own user agent, `200` to ours. **Used** |
| Alpha Vantage with its `demo` key | works, for IBM only |

Yahoo's endpoint is unofficial and may stop at any time; `portfolio.Prices` is the seam to replace it.
`blood run portfolio.online.main -- AAPL USD 2026-12-10 2026-12-23` shows whether it still works. Tests
use an answer recorded that day (`online/tapes/`) and cannot go online.

- Yahoo sends 32-bit floats printed in full (`341.42999267578125`); closes are rounded to four places.
- The running price of a session that has not ended is left out, and so is a day without a close.
- **Yahoo's history is adjusted for later splits; trades here are not.** After a split, fetched prices
  before it do not fit the shares recorded for those days. Splits are not handled.
- The ticker is used as Yahoo writes it (`SHOP.TO`). `Security.exchange` is not translated.
- Blood's TLS is unaudited. What is sent is a ticker and two dates.

## Differences from Rails

1. **Average cost is weighted** and sales take their share. Rails averages the prices of the buys whatever
   their size: 1,000 shares at 10 and one at 40 cost 25 each there, 10.03 here. In the 140 comparable oracle ledgers, 185 of the
   298 average costs differ; all 113 with a single buy agree.
2. **Overselling is refused.** Rails goes on with negative holdings (12 oracle cases, kind `oversold`).
3. **Missing prices are reported.** Rails repeats the day before without a word.
4. **Values are exact.** Rails rounds each to four places; ours rounded the same way are equal.
5. **Days on which nothing is held have no row.** Rails keeps rows of zero shares.
6. **History cannot be converted at today's rate**, a Rails bug, because nothing is converted: another
   currency is refused.
7. **Zero shares and zero or negative prices are refused**; Rails takes them.
8. **A trade before the account opened is refused**; Rails moves the account's start.
9. **Trades have no name.** The list says `Buy 10 shares of AAPL at $187.25`; Rails stores a name that an
   edit leaves behind.
10. **A ticker is matched whatever its exchange** when typed, and refused if two exchanges list it.

Interest, deposits and withdrawals, which Rails offers in the trade form, are ledger transactions.

## Tests

`bin/dx test`, or `blood test portfolio portfolio/file portfolio/online portfolio/panel`: 36 tests.

- `file/contract_tests.blood`: one body of expectations worked out by hand, against both layers, and 25
  generated sessions that both must answer alike. `file/file_tests.blood`: reopening, columns, constraints,
  a write that fails half-way.
- `laws_tests.blood`: shares are the signed sum of the trades and value their exact product with the last
  price said; cost; refusals change nothing; an edit or deletion equals recording it that way from the start.
- `oracle_tests.blood`: 152 ledgers run through Rails' `Holding::ForwardCalculator`
  (`../tools/oracle/portfolio.rb`), 5,448 rows of shares, price and value compared.
- `panel/panel_tests.blood`: every action by clicks and keys. `online/online_tests.blood`: the recorded answer.
- Fault injection (`bin/dx mutate`, 53 one-line faults in all five kinds of file: rules, SQL, Yahoo, requests,
  panel): 50 were caught at first. The three that survived showed gaps, now closed by tests, and those
  three are caught as well.

Not tested: killing the program during a write; a second program on the same file (as in `db`, ids clash
and one is refused, but a check made on what the other then changes is not repeated).

## Integration notes

1. **Migrations.** After `db.prepare()`, run `sql.migrate(portfolio.file.migrations())`; it was tested in
   that order on one file. `trades.account_id` refers to `accounts(id)` with `ON DELETE CASCADE`, so deleting an
   account in the file deletes its trades. The `Memory` layer does not hear of it.
2. **Layers.** `portfolio.file.Sqlite` needs `sql.Db` and `ledger.Ledger`: provide it beside `db.Sqlite`.
3. **Panel.** Show `portfolio.panel.draw` for accounts of kind `Investment`. Its messages are its own, so the
   app wraps `portfolio.panel.Msg`, or runs `update` itself. On selecting an account send `.Open(id)`, then
   `.Balance(.Some(today's ledger balance))`, again after any ledger change; carry out `State.outbox` with
   `portfolio.answer(request, today)` and hand back `.Answered(reply)`. Set `State.dark` with the theme.
   It was drawn 830 points wide, what the app leaves beside its sidebar.
4. **Balances (ledger change).** The ledger's overview, net worth and chart still count an investment account
   as its cash before trades. They need `History.worth(statement.history)`: `cash` plus holdings for each
   day. An `.Estimate` should be shown as one. The ledger should also refuse to move an account's opening day
   past its first trade, or to change the kind of an account that has trades.
5. **Fetching.** `portfolio.refresh(account, today)` under `http.Client.Host`, then
   `http.Client.Retry(portfolio.online.retry_policy())`, `Web.Live` and `Yahoo`, as in `online/main.blood`. It blocks for as long as
   the network takes, so run it off the window's thread and send `.Refresh` after. Whatever builds it needs
   the capabilities in `online/package.blood`. Nobody calls it yet.
6. **No window for typing a price** or for adding a security with a name and exchange. The service has both
   (`set_price`, `delete_price`, `add_security`); renaming or deleting a security is not there at all.
7. `panel/look.blood` repeats colours that `screen` keeps private; one of the two should go.
