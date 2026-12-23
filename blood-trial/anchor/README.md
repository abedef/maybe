# anchor

How an account's opening anchor, current anchor and reconciliations are created, moved and updated, and what they are called. A port of `Account::OpeningBalanceManager`, `Account::CurrentBalanceManager`, `Account::ReconciliationManager`, `Valuation::Name`, `Account.create_and_sync` and `Account#start_date`.

The Ruby managers write to the database. Here each is a function over a `Ledger` held in memory that returns the changes to make. The only service is the calendar.

Specification: `../spec/anchor.md`, with 16 bugs and surprises found in the original. Fixtures: `../fixtures/anchor.json` and `../fixtures/anchor_oracle.json`.

## Decision needed: moving an opening anchor

Rails refuses an opening date that is not before the oldest entry, and counts the anchor itself as an entry. So an anchor can only move to an earlier day; giving it a later one, or the one it has, fails with "Opening balance date must be before the oldest entry date". This port does the same. To fix it, leave the opening anchor out of `oldest` in `change_opening`; the oracle fixture would have to come from a fixed Rails.

## Files

| File | Contents |
|---|---|
| `ledger.blood` | `Ledger`, `Account`, `Entry`, `DayBalance`, and what they say about dates and balances |
| `change.blood` | `Change`, `Applied`, `Ledger.apply`, the validation of an entry |
| `opening.blood` | `set_opening_balance`, `NewAccount.open` |
| `current.blood` | `set_current_balance`, `Strategy` |
| `reconcile.blood` | `reconcile`, `preview` |
| `problem.blood` | `Problem`, `Rule`, `Refused`, Rails' messages |
| `name.blood` | `valuation_name` |
| `bench.blood` | benchmark |
| `../tools/oracle/anchor.rb` | generates the oracle fixture by running Rails |

## Public API

```blood
let ledger = anchor.Ledger { account, entries, balances }

provide { balance.Calendar.Utc } {
    let done = ledger.set_current_balance(target)?      // Applied { changes, changes_made }
    for c in done.changes { ... }                       // save them, in order, in one transaction
}
```

- `Ledger.set_opening_balance(OpeningRequest { balance, date, oldest_seen }) -> Applied needs { balance.Calendar } fails { Refused }`
- `Ledger.set_current_balance(target) -> Applied needs { balance.Calendar } fails { Refused }`; `Ledger.strategy() -> Strategy` says how: `.CurrentAnchor`, `.OpeningAdjustment` or `.Reconciliation`
- `Ledger.reconcile(Reconciliation { balance, date, entry }) -> Reconciled needs { balance.Calendar } fails { Refused, EntryNotFound }`; `Reconciled { changes, preview }`
- `Ledger.preview(Reconciliation) -> Preview fails { Refused, EntryNotFound }`: the dry run. `Preview { old_balance, old_cash_balance, new_balance, new_cash_balance }`, each an `Option`
- `NewAccount { name, kind, currency, balance, initial_balance }.open() -> Opened needs { balance.Calendar } fails { Refused }`; `Opened { account, cash_balance, changes }`
- `Ledger.opening_date()`, `opening_balance()`, `has_opening_anchor()`, `current_date()`, `current_balance()`, `has_current_anchor()`, `start_date()`, `oldest_entry()`
- `Change`: `CreateValuation { kind, date, name, amount, currency }`, `UpdateEntry { id, date, amount, currency }`, `SetCachedBalance { balance }`, `RequestSync`. `Ledger.apply(changes, new_id)` carries them out in memory
- `Refused { problem, changes }`. `Problem`: `NotBeforeOldestEntry`, `Invalid { rules }`, `TooLarge`, `NothingToPreview`; `problem.message()` and `rule.message()` are the Ruby app's texts
- `valuation_name(kind, account) -> str`

Rules for callers, also on `Ledger`:

- Entry ids are unique, no two valuations share a day, no two balances share a day and a currency, and the currency is not blank.
- Of several anchors of a kind the first in `entries` counts. List valuations in id order to agree with Rails.
- `balances` needs only the days a reconciliation reads: the new day, and that of the entry it changes.
- `Refused.changes` is what Rails saves although it fails: the opening anchor, for a balance of 10^15, or the cached balance, when the valuation on today has no name. Apply it to match Rails exactly; ignore it to change nothing.
- An entry's name or currency may be blank (pass NULL as empty text). Such an entry is refused when it is changed, as in Rails.

Dates are `series.Day`; entry kinds and account types are those of `balance`.

## Running

```sh
bin/dx test                              # the gate, from the repository root
cd blood-trial && blood test anchor      # this package: 19 tests
blood bench -k set_current
bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/anchor.rb    # regenerate the oracle fixture
```

## Tests

- **Fixtures.** 52 cases from the 24 Ruby tests of the managers (31 cases, since some hold several) and the 21 name tests, and 951 from Rails: 859 with one to five calls, 63 new accounts, 29 names. After each call the changes are applied and the whole ledger, the result and all the reading methods are compared with what Rails stored and said. The tests pin the number of cases, calls (42 and 1,624) and fields (152 and 24,823), and fail on a field they do not know.
- **Skip list.** Two cases, `o-calls-313` and `o-calls-314`, are answered differently on purpose (difference 2). They must differ in exactly the fields the list names, at the call it names. The same calls with a fresh account object each time, `o-calls-319` and `o-calls-320`, agree.
- **Laws** (`laws_tests.blood`, 600 ledgers each): setting the balance does what its strategy says and touches one entry at most; setting it again changes no entry; a new or dated opening anchor comes before every other entry, and is refused exactly when the date is not; a preview tells what the reconciliation then does, and what is not cash stays the same; the order of entries does not matter; amounts are stored with 4 places. One more test checks that the generated ledgers reach each situation.
- **By hand** (`anchor_tests.blood`): the exact list and order of changes, what is left when nothing needs saving, the two half-saved failures, what is blank, overflow of `Decimal`, unknown ids, `Calendar.Utc`.
- **Mutation check** (by a second agent, who audited the port). 138 one-line breaks, one at a time; all fail a test. Two survived at first: one was a branch no caller could reach, now removed, the other a loan whose balance is too large while its initial balance fits, now an oracle case.
- **Fresh cases.** The audit added the last 238 oracle cases. 42 of them failed: the port did not check an entry's name and currency when changing it, and took only ASCII spaces for blank. Both are fixed.
- **Larger comparison** (not kept): 4,000 more generated ledgers from other seeds, after those fixes, agreed with Rails.

## Differences from Ruby

1. **Nothing is saved.** The caller applies the changes. Ruby never deletes a valuation in this piece, so there is no delete change.
2. **Nothing is remembered between calls.** A Ruby manager keeps the first oldest entry date and opening anchor it read. The date can be passed in as `OpeningRequest.oldest_seen` (one Ruby test depends on it). The stale opening anchor is not reproduced: with one account object, Rails gets the third balance in a row wrong.
3. **Failures are typed.** Ruby returns some errors in a Result and raises others; here all are `Refused`. `NotBeforeOldestEntry` is the only one `set_opening_anchor_balance` returns, the others it raises. `set_current_balance` and reconciling return them all.
4. **A saved preview cannot happen.** In Rails a dry run can be stored by a later save of the same account object.
5. **An unchanged entry gives no `UpdateEntry`.** Rails calls `save!`, which writes nothing.
6. **An unknown entry id fails `EntryNotFound`.** In Ruby the caller holds the record.
7. **Form text is not read here.** Rails turns an amount that is no number into 0, and an empty `initial_balance` into 0; pass numbers, or `.None` for an empty field.
8. **Numbers.** `Decimal` has about 28 significant digits. Adding amounts with more than 13 decimal places to amounts near 10^15 can round before the final rounding.
9. **Not ported:** the log warning when the current balance falls back to the cached one, and `opening_balance_money`, which raises in Rails.

## Blood features used

- **`balance.Calendar` in `needs`**; tests use `Fixed`, and one runs `Utc` on a fixed clock.
- **Enums with payloads** for `Change`, `Problem` and `Rule`, and exhaustive `match` on account types: a new type will not compile until it is given names.
- **A typed failure that carries changes**, for the one case where Rails has saved something before failing.
- **Contracts**: a default opening date is before today and before the oldest entry; an operation changes one entry at most; only valuations are created as valuations.
- **`verify.property`** for the laws.

## Considered and not used

- **A refined type for "an entry kind that is a valuation".** See the first problem below; it is a `requires` instead.
- **`money.Money` and `money.Code`.** The managers copy currency text and never look it up; a code outside the currency table works in Rails.
- **A service for calculated balances.** At most two days are read, and both are known before the call.
- **`balance.Entry`.** It has no id or name, and its date is a bare number.

## Blood problems

1. **A refined type over an enum passes `blood check` until it is used.** `type V = K where self.ok()` is accepted; `V(.A)` is then refused: `unsupported_type: an aggregate base cannot carry a law yet: aggregate checks are not built`. Its values cannot be tested with `is` either (`invalid_operator: found reft.V; is tests an enum variant, scalar or str literal`).
2. **A `priv fn Type.method` is private to its file**, not to the package: `dot_call: no method .change_opening on anchor.Ledger`. Helpers shared by files here are free functions. Documented, and met by the other packages too.
3. **`try` makes a `Result` of one failure type only.** For two: `try wraps exactly one failure into a Result<T, E> and this call names 2`. Bind to an `Option`, or catch.
4. **`Option.map` consumes the option**, so mapping one local twice is `use_after_move`, and a closure must be written `{ move b => ... }`. `if o is .Some(b)` borrows.
5. **A call that can fail does not return a `Result`**, so `a.checked_sub(b).ok()` is `unhandled_failure`; write `(try a.checked_sub(b)).ok()`.

## Toolchain

| Command | Result |
|---|---|
| `blood check`, `blood lint anchor` | no findings |
| `blood lint --dead anchor` | the benchmark and its helper; everything else is reached only by tests, since no application calls the package yet |
| `blood map --smells anchor` | highest complexity 10, `anchor.broken_rules` |
| `blood test anchor --guard`, `--asan`, `--release` | 19 passed each |
| `blood test anchor --slowest 5` | slowest 201 ms, the Rails cases; then 178 ms, the order law |
| `blood bench -k set_current` | 8.4 µs to set the balance of an account with 3,650 transactions |
