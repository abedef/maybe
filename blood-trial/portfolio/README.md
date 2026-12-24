# portfolio

What an investment account holds: securities, trades, prices, and the holdings, cost and value that
follow from them. Quantities and prices per day come from the [`holding`](../holding/README.md) package,
which is used as it is; its known Rails bugs are corrected or kept out here (see "Differences from Rails").

| Package | Holds |
|---|---|
| `portfolio` | types and `Refusal`, `Book` (every decision), `service Portfolio` and its `Memory` layer, `History`, `Request`/`Reply`, splits, `service Prices` and `refresh` |
| `portfolio.file` | `Sqlite`, the same service in the ledger's file, and `migrations()` (versions 600 and 601) |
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
- **A split** is a record of its own (`keep_splits`): from its day on, every account's shares of the
  security are counted times its numerator, by its denominator, to four places, halves away from zero
  (a broker pays a lost fraction in cash; that is for the user to record). What the shares cost does not
  change, unless the split leaves no share at all (0.0004 of a share, one for ten): then nothing is held,
  and its cost is no part of what is bought later, as after a sale of everything. Trades on the day of a
  split are in the new shares. On a day without a price of its own, the price carried across a split is
  the last one said before it, times the denominator, by the numerator, to four places, halves away from
  zero, and it is still reported as a price of the earlier day. The holding is then worth what it was up
  to that rounding of shares and price: ten at 10 through three for one and one for two are 15 at 6.6666,
  99.999. A split is weighed against every account that holds the security: one that would leave a
  later sale short in any of them is refused, and so is taking back one that a later sale depends on.
- **Value** is shares times price, exact to eight places. `Known` and `Estimate` totals are exact sums.
- **Cost** is the average cost: buys add what they cost, a sale takes away its share of the cost so far,
  rounded to eight places, and selling everything leaves nothing.
- **Cash.** Trades are not ledger transactions, so the ledger's balance of an investment account ignores
  them. `DayHoldings.cash(balance)` takes off what the trades cost up to that day. It may be negative.
- **Too large.** Changes are refused (`TooLarge`) once the most shares ever held times the highest price
  ever recorded, summed over an account's securities, or the sum of all its trades, would pass
  922,337,203,685,477. "Ever" is meant: after a split the most shares are the new number and the highest
  price may still be an old one, so ten trillion shares at 50 cannot split two for one. Only what can
  price an account's shares counts toward its limit: its own trades and the prices typed or fetched, and
  what a split left it at the price the split carried, where that is more (a reverse split can round
  shares and price up together). Up to and including the limit, a product of shares and a price has at
  most 23 digits and is exact; a `Decimal` rounds without a word only past 28. Three products could get
  there, and each is refused first, never rounded: selling part of a holding is refused when its cost
  times the shares sold reaches 70,000,000,000,000,000 (7 * 10^16), and selling all of it needs no
  product and is always possible; a split is refused when an account's shares times its numerator, or
  the price it would carry times its denominator, reaches 10^18, and also when the carried price is more
  than an amount can say. Carried prices are worked out when a change is made, not when the account is
  read: the split is refused, and so is any later change that would bring such a price about, which
  includes taking back the typed or fetched price a split carries (`delete_price` can answer `TooLarge`).
- **One currency.** A trade in a security priced in another currency than the account's is refused.
- **No fees.** Rails has no fee on a trade: it is an ordinary transaction, and so it is here.
- **A deleted account takes its trades with it**, in the file (`ON DELETE CASCADE`) and in memory (the
  `Memory` layer asks the ledger which accounts there are before it reads or weighs trades). Securities,
  prices and splits belong to no account and stay. The ledger never gives an account's number out again, so
  an account opened later starts with no trades. A trade's own number is the one after the highest left,
  and so can come round again once the trades that had it went with their account.

## Known defects in stock splits

Found by the second independent check of the split code on 2026-12-24 and **not fixed**. The package is
not wired into the app, so nothing shows these to a user yet. Each was reproduced on both stores.

- **A fetched day with no close, on a split's own day, is priced at the old close.** `fetch.blood`
  `filled` gives a day without a close the close before it, also on the split day, where the shares are
  already multiplied. Buy 10 at 101; closes 101, 102, then 52, 53 after a 2 for 1 split on a day the
  source has no close for: that day shows 20 at 102 = 2040, where 1020 is right.
- **A carried price below a ten-thousandth becomes 0.** `arithmetic.blood` `split_price` rounds to four
  places with no floor. Buy 1 at 0.0001, split 3 for 1: 3 at 0, value 0. Buy 1,000,000 at 0.0001, split
  2 for 1: 2,000,000 at 0.0001 = 200 where 100 was held. Neither is refused.
- **Six one-line faults pass every test**, so the behaviour they break is held by nothing: a trade on a
  split's own day carried as if said the day before (`book.blood`); a typed or fetched price weighed
  against one account only (`book.blood` `put`); `refresh` not keeping a split after the last day wanted
  (`fetch.blood`); Memory not forgetting a deleted account's trades before `delete_split`
  (`memory.blood`); `delete_split` of an unknown security answering NoSuchSplit (`book.blood`); a
  split's day taken in UTC, which is a day early for an exchange that opens more than an hour before
  UTC midnight (`online/yahoo.blood`).

Two rounds of independent checking each found new wrong results in this code after the round before was
fixed. Whether to keep splits as a feature or cut back to "prices as traded, no split support" is the
owner's decision.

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

All three were run against the live service on 2026-12-24, before splits became records: AAPL kept 14
days (ten closes, two weekends filled, the unfinished session of the 24th left out) and NVDA's closes
before its split of 2024-06-10 came back as traded. `refresh` as it now is, which records the split and
asks from the first trade, has been run on recorded answers only.

- Yahoo sends 32-bit floats printed in full (`341.42999267578125`); closes are rounded to four places,
  halves away from zero. A price above about a thousand has float noise in its fourth place.
- The running price of a session that has not ended is left out, and so is a day without a close.
- **Splits.** Yahoo divides every close before a split by the split's ratio; trades here are in the shares
  and prices of their day. So each close is multiplied back by the ratio of every later split (asked for
  with `events=split`, always up to the present, since a split after the last day wanted still counts):
  `Closes.prices` are **as traded**. NVDA's closes before 2024-06-10 come back as 1,150 to 1,224, not 115
  to 122.
- **`refresh` records the splits the source reports** before it keeps any close, so the closes after a
  split meet shares already counted as the split left them. It always asks from the security's first
  trade in any account: a source says only the splits within the days asked for, and one that was missed
  would leave old shares at new prices. (It used to resume from the last fetched day; the independent
  check showed a split slipping through that way.) Closes fetched before come again and are replaced.
- **What is still open about splits.** A purchase recorded later with a date before a split that nobody
  has recorded (because every refresh so far began after it) is counted in old shares until the next
  `refresh`, which then asks from that purchase and learns of the split. Until it runs, the holding's
  value is wrong and nothing says so. Without the network, splits have to be kept by hand through the
  service; the panel has no form for it. Yahoo's ratios are kept to four decimals; one it gives with
  more is refused as unreadable. Three more things follow from the code and have no test: until that
  `refresh` runs, a sale of shares only the split made is refused as oversold; a split is known by its
  day alone, so one kept by hand a day off the source's is not recognised and both are applied; and when
  the source reports a reverse split that would leave a recorded sale short, `refresh` answers
  `NotKept(Oversold)` for that security every time and keeps no close for it until the sale is put right.
- **Days.** A bar belongs to the exchange's calendar day. Yahoo gives one offset, today's, for all of
  history; a share's bar is stamped with its session's opening, far from midnight, but a currency's
  (`EURUSD=X`) is stamped with midnight in London, which in summer is 23:00 UTC. The day is therefore taken
  an hour after the stamp. Before the review, every summer price of a currency was kept a day early.
- **429.** `retry_policy()` asks `http.Client.Retry` for three tries in all; nothing tests that, or how the
  client treats `Retry-After`. A 429 that reaches `Page.text` makes the security's outcome
  `Failed(Refused { status: 429 })`, and the others go on. A body that is not a chart, in any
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
11. **Splits.** Rails has none: a holding's quantity is the sum of its trades. Here a split is recorded and
    shares follow it.
12. **Same-day trades.** Rails prices a day at its first trade and so does this. Rails takes a sale typed
    before the day's purchase; here the purchase has to be recorded first, after which the order within
    the day no longer matters.

Interest, deposits and withdrawals, which Rails offers in the trade form, are ledger transactions.

## Tests

`bin/dx test`, or `blood test portfolio portfolio.file portfolio.online portfolio.panel portfolio.pictures`:
70 tests (portfolio 27, file 14, online 9, panel 19, pictures 1).

- `file/contract_tests.blood`: one body of expectations worked out by hand, against both layers; 25
  generated sessions that both must answer alike; one session across the deletion of an account, done
  through the ledger itself (`ledger.Ledger.Memory` and `db.Sqlite`), which both must answer alike too; an
  account opened after one with trades was deleted, the last opened and an earlier one, which has none of
  them in either; splits kept by hand, on both; and, on both, splits where they round (a half in shares, a
  half in a carried price), leave nothing, meet two accounts or two securities on one day, or would carry
  a price that is rounded, too large or past the limit. `file/file_tests.blood`: reopening, columns, constraints, a write that fails
  half-way.
- `laws_tests.blood`: shares are the signed sum of the trades and value their exact product with the last
  price said; cost; refusals change nothing; an edit or deletion equals recording it that way from the start.
- `oracle_tests.blood`: 152 ledgers run through Rails' `Holding::ForwardCalculator`
  (`../tools/oracle/portfolio.rb`), 5,448 rows of shares, price and value compared. In review the file was
  written again by Rails and came out the same, byte for byte.
- `rails_tests.blood`: five ledgers made by hand in review (a day's buy and sale, sizes, fractions, an edit,
  a deletion), with Rails' rows copied as it printed them.
- `portfolio_tests.blood`: worth, requests, the largest numbers, refreshing, shut days, splits from a
  source, splits without prices, an older purchase recorded after a split, the order within a day, and
  that the stand-in source (`Prices.Memory`) tells of a split after the last day asked for.
- `panel/panel_tests.blood`: every action by clicks and keys; the account on show deleted from the ledger,
  before a refresh and while a change is on its way. `online/online_tests.blood`: three recorded
  answers (AAPL; NVDA across its split; EURUSD=X from summer into winter).
  `pictures/pictures_tests.blood`: what is in each picture.
- Fault injection (`bin/dx mutate`), in five rounds after the builder's 53 faults:
  1. 193 one-line faults in all five packages. 174 were caught. Of the 19 that got past, 17 showed a
     missing test, each now written and each of those faults caught on a second run; one showed a rule
     wider than it had to be (another account's trade price counted toward an account's limit), which was
     narrowed and is tested both ways; one, the height of the pictures, changes nothing a test can see.
  2. The independent check ran 25 more of its own: 16 caught, 9 not. One of the nine was a documented
     rule no test held (a day's purchases count before its sales); six others were smaller gaps. Seven
     now have tests, or their code is gone; the retry policy has none, and one only a picture shows.
  3. After splits became records, the list was brought up to the code: 19 faults on code that is gone were
     dropped and 45 added, six of them from the check. Those 45 and the six older ones in `fetch.blood`
     were run: 47 caught, 4 not. Three of the four got tests and are caught; the fourth cannot change a
     result (a price of the split's own day always outranks a carried one).
  4. When the ledger learned to delete accounts, 31 faults were made in what changed for it and what it
     leans on (the panel closing, `Memory` forgetting, `Book.keep_accounts`, the file's `trades` and
     `history`). One did not compile and counts for nothing. The first run was cut off after 27 of
     them: 19 caught, 7 past. One of the seven showed a refusal still written into a form that is no longer
     drawn, the others that only `delete_trade` was ever the first call after a deletion. Tests were added,
     and the 7 and the 4 not yet tried were run: 9 caught, so 28 of the 30. The two left cannot change an answer: `trades` and `history` of an account that
     is still there never read another account's trades, forgotten or not. These 31 are not in
     `faults.json`.
  5. A second independent check found two wrong results and seven faults of its own that no test saw.
     The wrong results: a carried price whose product had 29 digits was rounded, not refused, and the
     cost of shares a split had rounded to nothing was put on a later purchase. Both are corrected at
     their cause, and carried prices are now weighed when a change is made (see "Too large"). The seven
     faults (halves in split shares and in a carried price; a split recorded, or taken back, weighed
     against the first account only; every security's split of a day taken back, in memory and in the
     file; the stand-in source silent on a split after the last day) showed missing tests, now written.
     Those seven, the two corrections undone, and ten faults in the new code were run: 19 of 19 caught.
     They are in `faults.json`, and two older faults there were rewritten for lines that changed.

  `faults.json` is the list as it stands, 238 faults (core 129, file 31, online 24, panel 47, pictures 7).
  The whole list was then run on that code (`bin/dx mutate portfolio/faults.json -j 2 -- portfolio
  portfolio.file portfolio.online portfolio.panel portfolio.pictures`, about 70 minutes on four cores):
  236 caught, each by a failing test. One of the two that got past, a price of the split's own day
  carried as if it were of the day before, used to change nothing; since carried prices are weighed it
  can, and a test written for it catches it. The other is the height of the pictures, which only a
  drawing shows.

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
   that order on one file. There are two steps, 600 and 601 (`security_splits`). `trades.account_id` refers to `accounts(id)` with `ON DELETE CASCADE`, so deleting an
   account in the file deletes its trades, and the `Memory` layer forgets them as soon as the ledger no
   longer lists the account. The ledger deletes accounts now (`ledger.Ledger.delete_account`), and the
   tests delete through it: nothing else has to be called, in memory or in the file. `db.Sqlite` deletes the
   `accounts` row inside its own write, and the trades go in that same write. This rests on SQLite checking
   foreign keys, which `sql.sqlite` turns on; with them off the trades would stay, belonging to no account
   that can be shown. Account numbers are never given out again (`Book.last_account`, `last_ids`), which is
   what makes forgetting late, as `Memory` does, safe.
   **Trade numbers can be.** `Book.add_trade` gives the number after the highest trade left. A request
   still on its way for a deleted account's trade could then delete another account's trade that has since
   been given the number: `Request.DeleteTrade` deletes by number alone and uses `account` only for what to
   show next (a test holds it to that). One panel cannot do this, since it sends nothing new while an answer
   is awaited; two windows on one file could. The cure is a highest-number-ever for trades, as the ledger
   keeps for accounts (a field of `Book` and a migration 602). Not done here.
2. **Layers.** `portfolio.file.Sqlite` needs `sql.Db` and `ledger.Ledger`: provide it beside `db.Sqlite`.
3. **Panel.** Show `portfolio.panel.draw` for accounts of kind `Investment`. Its messages are its own, so the
   app wraps `portfolio.panel.Msg`, or runs `update` itself. On selecting an account send `.Open(id)`, then
   `.Balance(.Some(today's ledger balance))`, again after any ledger change; carry out `State.outbox` with
   `portfolio.answer(request, today)` and hand back `.Answered(reply)`. Set `State.dark` with the theme.
   It was drawn 830 points wide, what the app leaves beside its sidebar.
   **When the account on show is deleted,** send `.Refresh` (or `.Open` of another account). On the first
   answer that says the account is unknown the panel closes itself: `State.account` and `shown` are none,
   the forms are emptied, nothing is drawn but the notice "That account is not in the ledger.", and until
   the next `.Open` it sends no request whatever arrives. A price or security sent just before is still
   kept, for those belong to no account; the notice then begins "Your change was saved." Until an answer
   arrives the panel cannot know, and shows what it last read.
4. **Balances (ledger change).** The ledger's overview, net worth and chart still count an investment account
   as its cash before trades. They need `History.worth(statement.history)`: `cash` plus holdings for each
   day. An `.Estimate` should be shown as one. The ledger should also refuse to move an account's opening day
   past its first trade, or to change the kind of an account that has trades. It can now edit accounts
   (`edit_account`) and guards its own transactions that way, but knows nothing of trades, so today both go
   through. Tried by hand, not held by a test: an investment account made a checking account keeps its
   trades (`trades` lists them, `delete_trade` works), while `history` and new trades are refused with
   `NotInvestment` until the kind is put back; an opening day moved past a purchase leaves the purchase
   counted, held from the new opening day on.
5. **Fetching.** `portfolio.refresh(account, today)` under `http.Client.Host`, then
   `http.Client.Retry(portfolio.online.retry_policy())`, `Web.Live` and `Yahoo`, as in `online/main.blood`. It blocks for as long as
   the network takes, so run it off the window's thread and send `.Refresh` after. Whatever builds it needs
   the capabilities in `online/package.blood`. Nobody calls it yet. Run it after a trade is recorded with a
   date older than any before in its security: only then is a split before the earlier fetches learned of.
   `Outcome.Kept { days, splits }` says how many splits were new; a split is worth telling the user.
6. **What the panel can and cannot do.** It can record, edit and delete trades, type a price for a day
   (`Request.SetPrice`), and add a security with a name, exchange and currency (`Request.AddSecurity`).
   It cannot yet: delete a typed price (`delete_price` is in the service, with no request or button); list
   the prices of a security; record, list or take back a split (`keep_splits`, `splits`, `delete_split`
   are in the service); start `refresh` or show its outcomes. Not in the service at all: renaming a
   security, changing its exchange or currency, and deleting one.
7. `panel/look.blood` repeats colours that `screen` keeps private (`screen/look.blood`), value for value.
   One of the two should go: `screen` should export its `Look`, and the panel use it. Not done from this
   branch, which leaves `screen` alone; until then a change of colour in one is not seen in the other.
8. **`Prices.between` answers `Closes`**, prices and splits, not a list of prices. A new source has to give
   prices as traded and say which splits fell in or after the days asked for; one that cannot know says
   none, and then its prices must not be adjusted ones.
9. **`service Portfolio` grew four operations** (`splits`, `keep_splits`, `delete_split`, `first_traded`),
   and `Refusal` two cases (`NoSuchSplit`, `BadSplit`): another layer or an exhaustive `match` on `Refusal`
   elsewhere has to follow. `delete_price` can be refused (`TooLarge`) when a split would then carry an
   older price that does not fit; before, it could only fail to find the price.
