# Transfers

Source: `app/models/family/auto_transfer_matchable.rb`, `app/models/transfer.rb`, `app/models/transfer/creator.rb`, `app/models/rejected_transfer.rb`, `app/models/transaction.rb`, `app/models/transaction/transferable.rb`. Fixtures: `fixtures/transfer.json` (from the Ruby tests), `fixtures/transfer_oracle.json` (from running Rails).

A transfer joins two transactions: the **inflow** (negative amount, money arriving) and the **outflow** (positive amount, money leaving).

## Inputs (plain values in the port)

- `accounts`: id, family, name, type, status (`active`, `draft`, `disabled`, `pending_deletion`), currency.
- `transactions`: id, account, date, amount, currency, kind. Only entries whose type is Transaction; trades and valuations never match. The list order stands for `created_at` order.
- `transfers`: inflow id, outflow id, status (`pending`, `confirmed`). `rejected`: inflow id, outflow id.
- `rate(from, to, date)`: a row of `exchange_rates`, or nothing.

## Candidates

```
candidate(i, o) when
  i.amount < 0 and o.amount > 0
  i.account != o.account, both in the family, both active or draft
  |i.date - o.date| <= 4
  no transfer has i as its inflow, and none has o as its outflow
  i.currency == o.currency:  i.amount == -o.amount
  otherwise:                 r = rate(o.currency, i.currency, o.date) exists,
                             o.amount * r != 0,
                             0.95 <= round(|i.amount / (o.amount * r)|, s) <= 1.05

order by |i.date - o.date|
```

- Currency codes are compared exactly, letter case included.
- The rate is the one for the **outflow's** day and direction. No other day, no inverse, no fetching from a provider.
- Signs are dropped from the ratio, so a negative rate matches by size.
- `round(x, s)` is half away from zero. `s` is PostgreSQL's quotient scale (`select_div_scale`): write each number in base 10000, with `w` the place and `d` the value of its leading digit. Then `q = w(a) - w(b) - (1 if d(a) <= d(b) else 0)` and `s = max(16 - 4q, decimal places of a, decimal places of b)`. An amount always counts 4 places, its column's, however it is written; a rate counts its own without trailing zeros, as Rails stores it; a product counts the sum. So `s` is above 16 once a rate has 13 or more places. Near the bounds that is 16 or 20 places, more for a long rate. `105000000000000.0002 / 100000000000000.0001` is over 1.05 but rounds to it, and matches.
- A rejected pair is still a candidate. The list for picking a match by hand shows it; automatic matching skips it.

The candidates **of one transaction** are those with it as the inflow if its amount is negative, else as the outflow.

## Automatic matching

```
used = {}
for (i, o) in candidates, in order, not rejected:
  skip if i or o is in used
  create transfer(i, o), status pending
  i.kind = funds_movement
  o.kind = kind_for(account of o)
  add i and o to used
```

It is greedy: it can leave transactions unmatched that another choice would have paired. Running it again finds nothing.

`kind_for(account)` = `loan_payment` for a Loan, `cc_payment` for any other liability (CreditCard, OtherLiability), else `funds_movement`.

Existing kinds are overwritten, `one_time` included.

## Validity

Checked in this order; all broken rules are reported.

| Rule | Message |
|---|---|
| inflow exists | Inflow transaction must exist |
| outflow exists | Outflow transaction must exist |
| inflow is not the inflow of another transfer | Inflow transaction has already been taken |
| outflow is not the outflow of another transfer | Outflow transaction has already been taken |
| different accounts | Must be from different accounts |
| one currency: amounts add up to 0; two currencies: inflow < 0 and outflow > 0 | Must have opposite amounts |
| at most 4 days apart | Must be within 4 days |
| same family | Must be from same family |

The last four are skipped when either transaction is missing or has no entry. Not checked: which side is negative in one currency (reversed signs, or 0 and 0, are valid), the size of the difference in two currencies, account status, rejection, and whether a transaction already plays the other role in another transfer.

## Creating a transfer

Input: family, source account id, destination account id, date, amount.

1. Find the source, then the destination, in the family. Not found: `RecordNotFound`. Status is not checked.
2. Look up both currency codes (letter case ignored). Unknown: `UnknownCurrencyError`.
3. `converted = |amount|` when the codes are the same, else `||amount| * (rate(source code, destination code, date) or 1)|`.
4. Outflow: source account, its currency, `|amount|`, kind `kind_for(destination)`, name `"{noun} to {destination name}"`. Inflow: destination account, its currency, `-converted`, kind `funds_movement`, name `"{noun} from {source name}"`. `noun` is `Payment` when the destination is a liability, else `Transfer`.
5. Both amounts are rounded to 4 places, half away from zero. The conversion uses the unrounded amount.
6. Check validity. If valid, save with status `confirmed` and queue a sync of both accounts. An amount of 10^15 or more is a `RangeError` from the database.

## Describing and changing a transfer

- type: from the outflow's kind: `loan_payment`, `cc_payment` -> `liability_payment`, anything else -> `transfer`.
- name: `"Payment to X"` or `"Transfer to X"` by the inflow's account; date and size are the inflow's; it can carry a category when the inflow's account is a Loan.
- confirm: the rules under Validity are checked again, leaving the transfer itself out of the "taken" ones. If one is broken (a transaction was edited, or is in a second transfer), `RecordInvalid` and nothing changes, even when the status is `confirmed` already. Otherwise the status becomes `confirmed`.
- destroy: both kinds become `standard`, the transfer is deleted.
- reject: record the rejection unless it exists, then destroy.
- deleting a transaction deletes its transfers and rejections, but the **other** transaction keeps its kind.
- a transaction that is the inflow of two or more rejected pairs, or the outflow of two or more, cannot be deleted: Rails removes one rejection per role (`has_one ... dependent: :destroy`) and the foreign key of the next refuses, `ActiveRecord::InvalidForeignKey`. Nothing changes.

## What touches the outside

| Ruby | Here |
|---|---|
| PostgreSQL: accounts, entries, transactions, transfers, rejected_transfers | plain inputs |
| PostgreSQL: `exchange_rates`, joined in the matching query | rates service, stored rates only |
| PostgreSQL and network: `ExchangeRate.find_or_fetch_rate` in the creator, which asks the Synth provider for a missing rate and saves the answer | the same service; whether it fetches is up to the layer |
| `config/currencies.yml` in the creator | the currency table service of `money` |
| Clock: an entry must be dated after 30 years ago (`Entry.min_supported_date`) | not part of this piece (see below) |
| Sidekiq: `sync_later` for both accounts after creating | left to the caller |

## Left undefined by Ruby

1. **The order of equally close pairs.** `ORDER BY date_diff` has no second key, so the query plan decides. This changes which pairs are made and even how many: of the oracle's 120 generated ledgers, 16 give other pairs and 3 another number of pairs under other tie orders. The port orders ties by the inflow's position in the input, then the outflow's. The oracle asks Rails for the same order by appending `created_at` sort keys to the query, and changes nothing else.
2. **A transaction with two entries.** Nothing in the schema forbids it; the query would then return it twice. The port takes transaction ids to be unique.
3. **Two runs at once.** The uniqueness of an inflow or outflow is a validation, not a database constraint (the only unique index is on the pair), so concurrent runs can use a transaction twice.
4. **Creating a transfer dated 30 or more years ago.** The entries are invalid and silently not saved, but the transfer and its two transactions are: `create` reports success and leaves a transfer with no entries. Not reproduced; whoever saves entries must apply the date rule.
