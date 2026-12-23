# Reverse balance calculator

Source: `app/models/balance/reverse_calculator.rb`, `base_calculator.rb`, `sync_cache.rb`, and the reading half of `app/models/account/anchorable.rb`, `current_balance_manager.rb`, `opening_balance_manager.rb`.
Fixtures: `fixtures/balance_reverse.json` (10 cases, 13 runs, transcribed from the Ruby tests) and `fixtures/balance_reverse_oracle.json` (337 ledgers run through Rails; the `audit-*` ones were added by a second agent that checked the port).

Accounts linked to a bank use it: the bank says what the balance is now, and history is worked out backwards. Conversion, day flows, `ff`, `cash_of`, `holdings_value` and the generated columns are those of `balance_forward.md`.

## Inputs

As for the forward calculator (`account`, `entries`, `holdings`, `rates`, `today`), plus `cached_balance`: the `accounts.balance` column, rounded to 4 decimal places.

## Algorithm

```
current = the current_anchor valuation, if any
opening = the opening_anchor valuation, if any

newest = current.date   if current else today
total  = current.amount if current else cached_balance        (unconverted)
oldest = opening.date if opening
         else min(earliest valuation date, earliest non-valuation entry date - 1 day)
         else today

end_cash = cash_of(total, newest)
end_non_cash = total - end_cash

for d in newest down to oldest (inclusive, daily; no rows when newest < oldest):
  day, flows as in the forward calculator
  signed = sum(day.amount); if liability: signed = -signed

  if opening and d == opening.date:
    end_cash = cash_of(opening.amount, d)                     (unconverted)
    end_non_cash = opening.amount - end_cash
    start_cash, start_non_cash = end_cash, end_non_cash
    net_market_flows = 0
  else:
    start_cash = 0 if non_cash else end_cash + signed
    start_non_cash = end_non_cash + signed    if Loan
                   = holdings_value(d - 1)    if investment
                   = end_non_cash             otherwise
    net_market_flows = as in the forward calculator

  emit { date: d, balance: end_cash + end_non_cash, cash_balance: end_cash,
         start_cash_balance, start_non_cash_balance, flows, net_market_flows,
         cash_adjustments: 0, non_cash_adjustments: 0, flows_factor: ff }
  end_cash, end_non_cash = start_cash, start_non_cash
```

Rows come out newest first.

## Consequences worth knowing

All of these are pinned by oracle cases (ids in brackets, without the `rev-oracle-` prefix).

- Reconciliations never set a balance, but one can still be the earliest valuation and so set `oldest` [`start-reconciliation-*`].
- Without an opening anchor its balance is not taken as 0: the walk ends wherever the entries lead.
- The day after the opening anchor need not open where the anchor's day closed. The gap is not recorded as an adjustment; missing history is expected.
- The opening anchor's day lists its flows although it opens and closes at one balance, so on that day `end_balance` (generated) differs from `balance` by those flows [`opening-day-flows`: 474 against 500].
- `balance != end_balance` also after a trade on a cash account or a loan [`trade-on-depository`, `trade-on-loan`]. The forward calculator records a loan's trade as an adjustment; this one does not.
- Entries after the current anchor are ignored [`stale-current-anchor`].
- An opening anchor today and no current anchor: the cached balance is ignored [`opening-anchor-only-today`].
- An anchor in a foreign currency is never converted: 100 EUR is 100 [`foreign-*-anchor-*`]. The forward calculator converts the same anchor when it reads it as the day's valuation, so the two calculators disagree about it.

## Database, clock and network

- `account.valuations.current_anchor.first`, `.opening_anchor.first` (memoised per account object).
- `accounts.balance` when there is no current anchor; Rails logs a warning.
- Earliest valuation, earliest other entry; `account.entries.order(:date)`; `account.holdings`. Every entry counts, including those marked `excluded` (confirmed in Rails), so a loader must not leave them out.
- `ExchangeRate.find_or_fetch_rate`: table lookup, then possibly the Synth HTTP API and an insert.
- `Date.current` when there is no current anchor, or no entries.
- Nothing is written. `Balance::Materializer` saves the rows and, for this strategy, does not update the account.

The writing half (`set_current_balance`, `set_opening_balance`) is not part of this piece.

## Left undefined by Ruby

- **Several anchors of one kind.** `.first` with no order sorts by the valuation's primary key, a random UUID, so which anchor is used is random but fixed. A run with ids in both orders confirmed the smallest id wins. The oracle gives valuations rising ids in listing order, so in the fixtures it is the first one listed.
- **Several valuations on one date.** The `Entry` model refuses them; nothing in the database does.
- **Both anchors on one date.** Refused by the same validation. By the code, the opening anchor decides.
- **Negative holdings.** Refused by the `Holding` model.
- **A currency missing from `config/currencies.yml`** raises `Money::Currency::UnknownCurrencyError`, wherever the entry is dated.
- **Rates of zero or less** are accepted and multiplied by.

## Regenerating the fixtures

```sh
bin/dx oracle test/models/balance/reverse_calculator_test.rb   # once per database: loads the schema
bin/dx rails env RAILS_ENV=test PLAID_CLIENT_ID=foo PLAID_SECRET=bar \
  bundle exec ruby -Itest blood-trial/tools/oracle/balance_transcribe.rb \
  test/models/balance/reverse_calculator_test.rb rev balance_reverse.json
bin/dx rails env RAILS_ENV=test PLAID_CLIENT_ID=foo PLAID_SECRET=bar \
  bin/rails runner blood-trial/tools/oracle/balance_oracle.rb  # both *_oracle.json files
```

The transcriber records what the Ruby tests pass to their helpers while they run. Pointed at `forward_calculator_test.rb` it reproduces all 14 cases of `balance_forward.json`. The oracle script fixes today and its random seed, so its output is the same on every run (the `audit-*` ledgers have a seed of their own, so new ones can be added at the end without changing the others); it rolls everything back and checks that row counts are unchanged.
