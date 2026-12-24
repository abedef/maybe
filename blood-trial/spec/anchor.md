# Anchors and reconciliations

Source: `app/models/account/opening_balance_manager.rb`, `current_balance_manager.rb`, `reconciliation_manager.rb`, `anchorable.rb`, `reconcileable.rb`, `app/models/valuation.rb`, `valuation/name.rb`, `app/models/account.rb` (`create_and_sync`, `start_date`), and the validations of `app/models/entry.rb`. Fixtures: `fixtures/anchor.json` (from the Ruby tests), `fixtures/anchor_oracle.json` (from running Rails).

A **valuation** is an entry that states what an account is worth on a day. Its kind is `opening_anchor`, `current_anchor` or `reconciliation`.

## Inputs (plain values in the port)

- `account`: type, currency, cached `balance`, linked or not (`plaid_account_id` is set).
- `entries`: id, kind (a valuation kind, `transaction` or `trade`), date, name, amount, currency.
- `balances`: day, currency, `end_balance`, `end_cash_balance`.
- `today`.

## Reading

| Value | With the anchor | Without |
|---|---|---|
| opening date | its date | the earlier of: oldest valuation's date, oldest other entry's date less one day; today if there are no entries |
| opening balance | its amount | 0 |
| current balance | its amount | cached balance |
| current date | its date | today |

`start_date` is the oldest entry's date (any kind), or today, less one day.

## Saving an entry

Checked in this order; all broken rules are reported as `Validation failed: a, b`.

| Rule | Message |
|---|---|
| date is set | Date can't be blank |
| name is not blank | Name can't be blank |
| amount is set | Amount can't be blank |
| currency is not blank | Currency can't be blank |
| a valuation is alone on its day in the account | Date has already been taken |
| date is set (again, by the comparison rule) | Date can't be blank |
| date > today - 30 years | Date must be greater than YYYY-MM-DD |

"Blank" is empty or nothing but Unicode white space. The rules hold for a change to an existing entry too, so one stored without a name (only possible past the model) cannot be changed. An anchor keeps its own currency, which is checked; a reconciliation puts the account's in its place first.

Then the amount is rounded to 4 places, half away from zero. At 10^15 or more PostgreSQL refuses it (`numeric field overflow`). "n years ago" keeps month and day; February 29 becomes February 28.

An anchor is saved only if its rounded amount or its date differs, so an unchanged one is not validated. A reconciliation is always validated.

## Setting the opening balance: `set_opening_balance(balance, date or nothing)`

```
oldest = date of the oldest entry, the opening anchor included
if date given and oldest exists and date >= oldest: error "Opening balance date must be before the oldest entry date"
no anchor:  create opening_anchor at (date or default), amount balance, account currency; changes_made = true
anchor:     amount = balance; date = date if given; currency and name stay
            changes_made = stored amount != balance as given (not rounded), or date differs
default = min(oldest - 1 day, today - 2 years), or today - 2 years without entries
```

Validation and database errors are **raised**, not returned.

## Setting the current balance: `set_current_balance(balance)`

1. **Linked account.** The current anchor gets `balance` and today's date, or is created on today. `changes_made` as above.
2. **Manual cash account (Depository, CreditCard) without a reconciliation, on any day.** `set_opening_balance(opening balance + (balance - cached balance))`, no date. `changes_made` is always true.
3. **Any other manual account.** Reconcile on today. `changes_made` is always true.

Then the cached balance becomes `balance`, rounded. `cash_balance` is not touched. Every error is caught and returned with `success? = false`; the cached balance is then unchanged, except in way 3: the reconciliation returns its error instead of raising it, so the cached balance is set all the same (see surprise 16).

## Reconciling: `reconcile_balance(balance, date, entry or nothing, dry_run)`

```
target = entry, or the valuation on date (of any kind), or a new reconciliation
old    = calculated balance on entry's date if an entry was given, else on date      (account currency only)
target gets date, balance and the account's currency; its kind and name stay
unless dry_run: save
new_balance      = the rounded amount
new_cash_balance = new_balance - (end_balance - end_cash_balance on the NEW date); nothing if no balance is calculated there
```

Errors are caught and returned, with every figure empty. A dry run validates nothing: a day that is taken, a date that is too old or missing and an amount that is too large all preview as a success. A dry run without an amount succeeds too, unless there is a calculated balance on the day; then it fails with `undefined method '-' for nil`.

## Account methods

`set_opening_anchor_balance`, `set_current_balance`, `create_reconciliation` and `update_reconciliation` call the managers and queue a sync if the result is a success (never for a dry run), even when nothing changed.

`create_and_sync`: check name, balance and currency (`Name can't be blank, Balance can't be blank, Currency can't be blank`), save the account with `cash_balance = balance`, set the opening balance to `initial_balance` or else the balance, queue a sync. Account and anchor are saved together or not at all.

## Names

| Account type | opening_anchor | current_anchor | reconciliation |
|---|---|---|---|
| Property, Vehicle | Original purchase price | Current market value | Manual value update |
| Loan | Original principal | Current loan balance | Manual principal update |
| Investment, Crypto, OtherAsset | Opening account value | Current account value | Manual value update |
| any other | Opening balance | Current balance | Manual balance update |

An unknown kind is named like a reconciliation.

## What touches the outside

| Ruby | Here |
|---|---|
| PostgreSQL: accounts, entries, valuations, balances | plain inputs |
| `create!`, `save!`, `update!` | a list of changes for the caller |
| Clock: `Date.current`, `2.years.ago`, `30.years.ago` | `balance.Calendar`, read once per call |
| Time zone: a web request uses the family's, a background job UTC. So "today" for a linked account, set by a job, can be another day than the user's | up to the `Calendar` layer |
| Sidekiq: `sync_later` | a change, `RequestSync` |
| Log: a warning when the current balance falls back to the cached one | not reproduced |

## Left undefined by Ruby

1. **Several anchors of one kind.** Nothing forbids them. `.first` orders by the valuation's id, a random UUID. The port takes the first in the list; the oracle gives valuations rising ids.
2. **Two valuations on one day.** The rule is a validation without a unique index, so concurrent requests can make them. `find_by` then picks either. Not ported: the port takes days to be unique.
3. **Entries without a date.** The column allows NULL, the model does not. Not ported.
4. **An account without a cached balance.** The same: the column allows NULL, the model does not. Not ported.

## Bugs and surprises in the original

Each was seen in Rails; the fixture file has a case, or an entry under `observations`.

1. **An opening anchor cannot be moved later, or be given the date it has.** The check compares with the oldest entry, which is the anchor itself. The Ruby test "when no changes made" passes only because the manager remembers an older answer: with a new manager the same call fails.
2. **A preview can be saved by accident.** The dry run builds its new entry through `account.entries`. Any later save of the same account object stores it. (`observations.valuations_after_dry_run_and_an_unrelated_save`)
3. **A failed `set_current_balance` can leave the opening anchor changed.** Its steps are not in one transaction. When the new anchor fits its column and the cached balance does not, the anchor stays. Needs a balance of 10^15.
4. **A cash account without an opening anchor is adjusted from 0.** Setting the balance to what it already is creates an opening balance of 0, and the next sync brings the account to that. In general the adjustment is right only when the cached balance is up to date. `create_and_sync` always makes an anchor, so this needs an account made another way.
5. **Three new balances through one account object go wrong.** The account keeps the first opening anchor it read, so from the third call on the difference is added to an old amount. (Cases "three new balances in a row, one account object".)
6. **The failure message is not shown.** `AccountableResource#update` and `PropertiesController#update_balances` read `result.error_message`; this Result has only `error`, so a refusal ends in `NoMethodError`.
7. **The edit preview shows the wrong old balance.** `ValuationsController#confirm_update` gives the entry its new date before asking, so "old" is read on the new day. (Cases "the entry already has its new values".)
8. **A preview does not warn.** It validates nothing, so it can promise what saving then refuses.
9. **`update_reconciliation` takes any entry.** An opening anchor can be moved past older entries, and the controller looks up entries of every kind, so a transaction's amount can be changed this way.
10. **Text that is not a number reconciles to 0.** The controllers pass form text on, and `"abc"` becomes 0.
11. **An empty `initial_balance` means 0**, not "same as the balance": `"".to_d` is 0.
12. **`account.opening_balance_money` raises `NoMethodError`.** `monetize :opening_balance` has no such method to read.
13. **`changes_made?` is not reliable.** It is always true for manual accounts, and for an anchor asked again for an amount with more than 4 places.
14. **An old anchor blocks its account.** Once an opening anchor is 30 years old its amount cannot be changed, so neither can the balance of a cash account that depends on it. The default date for a new anchor can also fall outside the limit.
15. **A linked account with another valuation on today cannot be updated:** the current anchor would share the day.
16. **A refused valuation on today still changes the cached balance.** When a non-cash account has a valuation on today without a name, `set_current_balance` returns `success? = false`, `changes_made? = true` and the error, asks for no sync, and has set `accounts.balance`. If the amount does not fit the column either, nothing is saved and that error is returned instead. (Cases "the valuation on today is named ...".) The model does not let such a valuation be made, so it takes data written past it.

## Regenerating

```sh
bin/dx oracle test/models/valuation/name_test.rb     # once per database, loads the schema
bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/anchor.rb
```

The script first replays `anchor.json` and stops if Rails disagrees. Two runs give identical files.
