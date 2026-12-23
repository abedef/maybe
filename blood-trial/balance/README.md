# balance

A port of the Ruby forward balance calculator (`Balance::ForwardCalculator#calculate`) to Blood.
It is a pure function: no database, no clock. Amounts are `decimal.Decimal`; dates are integer
day numbers (`i64`) in any numbering the caller likes, as long as consecutive days differ by 1.

Specification: `../spec/balance_forward.md`. Test cases: `../fixtures/balance_forward.json`.

## Public API

Files: `account.blood` (account types), `forward.blood` (inputs and the calculator),
`row.blood` (the output row and the generated columns).

```blood
let account = balance.Account { kind: balance.AccountKind.from_name("Depository")?, currency: "USD" }
let rows = balance.calculate(account, entries, holdings, rates, today)?
```

- `balance.calculate(account: Account, entries: [Entry], holdings: [Holding], rates: [Rate], today: i64) -> Vec<Row> fails { std.Overflow }`
  returns one `Row` per day, in date order, from the opening date to the last entry or holding.
- `Account { kind: AccountKind, currency: str }` with `classification()`, `balance_type()` and
  `flows_factor()` (`1` for an asset, `-1` for a liability).
- `AccountKind`: `Depository`, `CreditCard`, `Property`, `Vehicle`, `OtherAsset`, `Loan`,
  `OtherLiability`, `Investment`, `Crypto`. `AccountKind.from_name(str)` reads the Ruby
  `accountable_type` name and fails `UnknownAccountType` for anything else.
  `Classification` is `Asset` or `Liability`; `BalanceType` is `Cash`, `NonCash` or `Investment`.
- `Entry { kind: EntryKind, date: i64, amount: Decimal, currency: str }`. `EntryKind` is
  `OpeningAnchor`, `CurrentAnchor`, `Reconciliation` (valuations: the amount is the balance),
  `Transaction` or `Trade` (the amount is quantity times price, positive for a buy).
  `EntryKind.from_name(str)` reads the snake_case names and fails `UnknownEntryType`.
- `Holding { date, amount, currency }` and `Rate { from, to, date, rate }`.
- `Row` has `date`, `currency`, `balance`, `cash_balance`, `start_cash_balance`,
  `start_non_cash_balance`, `cash_inflows`, `cash_outflows`, `non_cash_inflows`,
  `non_cash_outflows`, `net_market_flows`, `cash_adjustments`, `non_cash_adjustments` and
  `flows_factor`.
- The Postgres generated columns are methods of a row, each failing `std.Overflow`:
  `row.start_balance()`, `row.end_cash_balance()`, `row.end_non_cash_balance()`,
  `row.end_balance()`.
- `balance.SCALE` is 4, the number of decimal places kept.

## Running the tests

```sh
cd blood-trial/balance
blood check && blood lint && blood test
```

`blood test` must end with `passed=20 failed=0`. `fixture_tests.blood` reads the fixture (the
path is relative to the package folder), runs all 14 cases (19 runs with the account variants)
and asserts those two counts, so a dropped case fails the suite. Its skip list is empty. It runs
the whole fixture at three values of `today`. For each expected row it asserts what the Ruby
helper asserts: only the fields the row lists, the generated columns recomputed from the
calculated row, `flows_factor`, the two row invariants, and the exact set of dates.

A field that an expected row does not list is not compared, so the test also pins how much it
compared: 48 expected rows and 664 expected amounts per pass. It fails if an expected row has a
field it does not know (a misspelt name), if a row lists only one of a pair of flows (the Ruby
helper refuses that too), or if the fixture header's `schema_version` or `row_invariants` change.

`forward_tests.blood` covers what the fixture leaves out: per-item rounding of converted and
unconverted amounts, missing, duplicate and same-currency rates, the date range, same-date
valuations and opening anchors, Crypto and a sale, the generated-column formulas, and every
account and entry type name. Its error tests pass only when the failure itself happens.

## Differences from the Ruby behaviour

1. **Account input.** Ruby reads `accountable_type` and the `classification` column. Here the
   account carries an `AccountKind`, and classification, balance type and flows factor are
   derived from it with the same tables. An unknown type name fails in `AccountKind.from_name`
   (before the calculation) where Ruby raises inside `balance_type`.
2. **Rows.** A row has no `account_id`, id or timestamps. `flows_factor` is an `i64`.
3. **Rounding of inputs.** Every entry and holding amount is rounded to 4 places, half away from
   zero, whether or not it was converted, and so is the opening anchor's amount. In Ruby these
   values come from `decimal(19,4)` columns, so this changes nothing for stored data; it only
   matters for a caller that passes more than 4 places. The rounding of converted amounts on
   assignment is what the spec describes; it is Rails behaviour that no Ruby run has confirmed.
4. **Number range.** `decimal.Decimal` has a 96-bit mantissa and at most 28 decimal places;
   Ruby's `BigDecimal` and the `numeric` rate column are unbounded. A rate with more than 28
   places cannot be given exactly. Arithmetic that does not fit fails `std.Overflow`; Ruby would
   carry on and Postgres would reject the row on save. The decimal package says `checked_add`
   and `checked_sub` reduce scale with half-even rounding when a result needs it; with 4-place
   amounts that never happens within the `decimal(19,4)` range.
5. **Exchange rates.** A rate is found only in the `rates` argument, for the exact date. Ruby
   may also ask a rate provider and save the answer. A missing rate counts as 1 in both. If
   `rates` lists a pair and date twice, the first is used (Ruby has a unique index).
6. **Currency codes** are compared ignoring ASCII case and are not checked against a currency
   table. Ruby raises `UnknownCurrencyError` for a code missing from `config/currencies.yml`.
   This package does not depend on the sibling `money` package.
7. **Ties.** When several valuations share a date, the first in `entries` is used, and the first
   opening anchor in `entries` is the anchor. Ruby leaves both to the database's row order.
8. **Dates** are day numbers. `today` replaces `Date.current`. An earliest entry dated at the
   smallest `i64` would trap on the "day before" step.
9. **Zeroes.** Ruby returns the Integer `0` for some fields and `BigDecimal` for others; here
   every amount is a `Decimal`, and its scale (the digits `to_str` prints) is not normalised to
   4 places. Compare amounts with `==`, which is numeric.
10. **Result order.** Rows are in ascending date order, as in Ruby. When the opening date is
    after the end date (no entries, and the last holding is before today) both return no rows.

Two Ruby quirks are kept on purpose and have tests: the opening balance is the anchor's amount
before conversion while the anchor day's valuation is the converted amount; and on an
investment account with holdings on the opening date and no valuation that day, the row does not
satisfy `balance == end_balance`.
