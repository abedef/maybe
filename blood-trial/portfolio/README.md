# portfolio

What an investment account holds: securities, trades, prices, and the holdings, cost and value that
follow from them. Quantities and prices per day come from the [`holding`](../holding/README.md) package,
which is used as it is; its known Rails bugs are corrected or kept out here (see "Differences from Rails").

| Package | Holds |
|---|---|
| `portfolio` | types and `Refusal`, `Book` (every decision), `service Portfolio` and its `Memory` layer, `History`, `Request`/`Reply`, `service Prices` and `refresh` |
| `portfolio.file` | `Sqlite`, the same service in the ledger's file, and `migrations()` (version 600) |
| `portfolio.online` | `Yahoo`, daily closes over Blood's TLS; a command to try it |
| `portfolio.panel` | `State`, `Msg`, `update`, `draw` of the holdings table, the trade form, the price form and the security form; `Desk` for tests |
| `portfolio.pictures` | `scenes()`, what the panel shows in four pictures, and a command that draws them into PNG files (macOS) |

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
  `.Known`.
- **A day the market was shut** has no close of its own. `refresh` keeps such a day at the close before it
  once a later close shows that it was one: a weekend or holiday between two closes is `.Known`. The days
  after the last close fetched are not filled (today on a Saturday is an estimate until Monday's close is
  in), and with typed prices only, every day without one is missing.
- **Value** is shares times price, exact to eight places. `Known` and `Estimate` totals are exact sums.
- **Cost** is the average cost: buys add what they cost, a sale takes away its share of the cost so far,
  rounded to eight places, and selling everything leaves nothing.
- **Cash.** Trades are not ledger transactions, so the ledger's balance of an investment account ignores
  them. `DayHoldings.cash(balance)` takes off what the trades cost up to that day. It may be negative.
- **Too large.** Changes are refused (`TooLarge`) once the most shares ever held times the highest price
  ever recorded, summed over an account's securities, or the sum of all its trades, would pass
  922,337,203,685,477. Up to and including that, a product has at most 23 digits and is exact; a `Decimal`
  rounds without a word only past 28. The one product that could get there is refused first: selling part
  of a holding is refused when its cost times the shares sold reaches 70,000,000,000,000,000 (7 * 10^16).
  Selling all of it needs no product and is always possible.
- **One currency.** A trade in a security priced in another currency than the account's is refused.
- **No fees.** Rails has no fee on a trade: it is an ordinary transaction, and so it is here.
- **A deleted account takes its trades with it**, in the file (`ON DELETE CASCADE`) and in memory (the
  `Memory` layer asks the ledger which accounts there are before it reads or weighs trades). Securities and
  prices belong to no account and stay.

## Prices from the network

Checked from a Mac on 2026-12-24 by the builder, and from a Linux container the same day in review:

| Source | Result |
|---|---|
| Stooq CSV | answers with a page that makes a browser prove itself with JavaScript. Not used, and not worked around |
| Yahoo's chart endpoint | works without a key, over Blood's TLS; `429` to `curl`, `200` to ours. **Used** |
| Alpha Vantage with its `demo` key | works, for IBM only |

Yahoo's endpoint is unofficial and may stop at any time; `portfolio.Prices` is the seam to replace it.
Tests use answers recorded that day (`online/tapes/`) and cannot go online. By hand:

```
blood run portfolio.online.main -- AAPL USD 2026-12-10 2026-12-23    # closes and splits
blood run portfolio.online.main -- refresh NVDA 2024-06-03 2024-06-14   # portfolio.refresh into a portfolio in memory
blood run portfolio.online.main -- record EURUSD=X 2026-07-06          # Yahoo's answer as it came, for a tape
```

All three were run against the live service on 2026-12-24: AAPL kept 14 days (ten closes, two weekends
filled, the unfinished session of the 24th left out), NVDA stopped at its split of 2024-06-10.

- Yahoo sends 32-bit floats printed in full (`341.42999267578125`); closes are rounded to four places,
  halves away from zero. A price above about a thousand has float noise in its fourth place.
- The running price of a session that has not ended is left out, and so is a day without a close.
- **Splits.** Yahoo divides every close before a split by the split's ratio; trades here are in the shares
  and prices of their day. So each close is multiplied back by the ratio of every later split (asked for
  with `events=split`, always up to the present, since a split after the last day wanted still counts):
  `Closes.prices` are **as traded**. NVDA's closes before 2024-06-10 come back as 1,150 to 1,224, not 115
  to 122.
- **A split is not recorded.** Nothing here turns ten shares into a hundred. When shares were held on the
  day before a split, `refresh` keeps the closes before the split, keeps none from its day on, and answers
  `Outcome.Split`: the holding then shows its last price before the split, as an estimate that names its
  day, never old shares at a new price. Until splits are records of their own, the way out is by hand: a
  sale of everything on the last day before the split and a purchase of the new number of shares on its
  day. That resets the cost to what the shares were worth then.
- **Days.** A bar belongs to the exchange's calendar day. Yahoo gives one offset, today's, for all of
  history; a share's bar is stamped with its session's opening, far from midnight, but a currency's
  (`EURUSD=X`) is stamped with midnight in London, which in summer is 23:00 UTC. The day is therefore taken
  an hour after the stamp. Before the review, every summer price of a currency was kept a day early.
- **429.** `http.Client.Retry` tries three times in all, honouring `Retry-After`; after that the security's
  outcome is `Failed(Refused { status: 429 })` and the others go on. A body that is not a chart, in any
  way tried, is `Unreadable`.
- The ticker is used as Yahoo writes it (`SHOP.TO`). `Security.exchange` is not translated.
- Blood's TLS is unaudited. What is sent is a ticker and a date.

## Differences from Rails

1. **Average cost is weighted** and sales take their share. Rails averages the prices of the buys whatever
   their size: 1,000 shares at 10 and one at 40 cost 25 each there, 10.03 here. In the 140 comparable oracle ledgers, 185 of the
   298 average costs differ; all 113 with a single buy agree.
2. **Overselling is refused.** Rails goes on with negative holdings (12 oracle cases, kind `oversold`). An
   edit or deletion of an earlier trade that would leave a later sale short is refused as well; Rails,
   given three bought and four sold, carries -1.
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
11. **Same-day trades.** Rails prices a day at its first trade and so does this. Rails takes a sale typed
    before the day's purchase; here the purchase has to be recorded first, after which the order within
    the day no longer matters.

Interest, deposits and withdrawals, which Rails offers in the trade form, are ledger transactions.

## Tests

`bin/dx test`, or `blood test portfolio portfolio.file portfolio.online portfolio.panel portfolio.pictures`:
56 tests (portfolio 21, file 9, online 9, panel 16, pictures 1).

- `file/contract_tests.blood`: one body of expectations worked out by hand, against both layers; 25
  generated sessions that both must answer alike; and one session across the deletion of an account, which
  both must answer alike too. `file/file_tests.blood`: reopening, columns, constraints, a write that fails
  half-way.
- `laws_tests.blood`: shares are the signed sum of the trades and value their exact product with the last
  price said; cost; refusals change nothing; an edit or deletion equals recording it that way from the start.
- `oracle_tests.blood`: 152 ledgers run through Rails' `Holding::ForwardCalculator`
  (`../tools/oracle/portfolio.rb`), 5,448 rows of shares, price and value compared. In review the file was
  written again by Rails and came out the same, byte for byte.
- `rails_tests.blood`: five ledgers made by hand in review (a day's buy and sale, sizes, fractions, an edit,
  a deletion), with Rails' rows copied as it printed them.
- `portfolio_tests.blood`: worth, requests, the largest numbers, refreshing, shut days, splits.
- `panel/panel_tests.blood`: every action by clicks and keys. `online/online_tests.blood`: three recorded
  answers (AAPL; NVDA across its split; EURUSD=X from summer into winter).
  `pictures/pictures_tests.blood`: what is in each picture.
- Fault injection (`bin/dx mutate -j 1`): the builder's 53 faults, then in review 193 one-line faults
  in all five packages (`faults.json`; core 95, file 24, online 23, panel 44, pictures 7). 174 were caught at
  first. Of the 19 that got past, 17 showed a missing test, each now written and each of those faults caught
  on a second run; one showed a rule that was wider than it had to be (another account's trade price counted
  toward an account's limit), which was narrowed and is tested both ways; and one, the height of the
  pictures, changes nothing a test can see. `bin/dx mutate portfolio/faults.json -j 1 -- portfolio
  portfolio.file portfolio.online portfolio.panel portfolio.pictures` runs them again, about two hours.

Not tested: killing the program during a write; a second program on the same file (as in `db`, ids clash
and one is refused, but a check made on what the other then changes is not repeated); `Web.Live` and the
retry policy, which only the commands above exercise; colours, sizes and layout, which only a picture
shows. **The pictures have not been drawn since the price and security forms were added:** drawing needs a
window host, which `ui` has on Linux only when it finds the Wayland, XCB and xkbcommon headers, and with
those Blood 0.0.19 does not compile it (see "On Linux" in [the workspace README](../README.md)). The review
ran on Linux and saw no picture. Draw and look at all four on a Mac (`blood run portfolio.pictures.main --
DIR`) before relying on the layout of the two new forms. The pictures are now 900 points high to hold them.

## Integration notes

1. **Migrations.** After `db.prepare()`, run `sql.migrate(portfolio.file.migrations())`; it was tested in
   that order on one file. `trades.account_id` refers to `accounts(id)` with `ON DELETE CASCADE`, so deleting an
   account in the file deletes its trades, and the `Memory` layer forgets them as soon as the ledger no
   longer lists the account. The ledger cannot delete an account yet.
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
   the capabilities in `online/package.blood`. Nobody calls it yet. Show an `Outcome.Split` to the user:
   it is the only word they get that a holding's prices have stopped.
6. **What the panel can and cannot do.** It can record, edit and delete trades, type a price for a day
   (`Request.SetPrice`), and add a security with a name, exchange and currency (`Request.AddSecurity`).
   It cannot yet: delete a typed price (`delete_price` is in the service, with no request or button); list
   the prices of a security; start `refresh` or show its outcomes. Not in the service at all: renaming a
   security, changing its exchange or currency, deleting one, and recording a split.
7. `panel/look.blood` repeats colours that `screen` keeps private (`screen/look.blood`), value for value.
   One of the two should go: `screen` should export its `Look`, and the panel use it. Not done from this
   branch, which leaves `screen` alone; until then a change of colour in one is not seen in the other.
8. **`Prices.between` answers `Closes`**, prices and splits, not a list of prices. A new source has to give
   prices as traded and say which splits fell in or after the days asked for; one that cannot know says
   none, and then its prices must not be adjusted ones.
