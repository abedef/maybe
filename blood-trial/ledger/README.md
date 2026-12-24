# ledger

What the app keeps and what it can be asked, as a plain Blood service. No SQL, no files, no window.

| File | Holds |
|---|---|
| `types.blood` | accounts, transactions, the requests and results, `Refusal`, and `service Ledger` |
| `amount.blood`, `day.blood` | `Amount` (whole ten-thousandths in an `i64`) and `Day` (days since 1970, years 1900 to 2199) |
| `balances.blood` | the adapter to the `balance` package, the only source of balances |
| `book.blood` | `Book`, a whole ledger in memory; it makes every decision |
| `memory.blood` | `Ledger.Memory(book)`, for tests |
| `request.blood` | `Request`, `Reply` and `answer`: the same calls as data, for a window |

```blood
provide { ledger.Ledger.Memory(ledger.Book {}) } {
    let account = ledger.Ledger.create_account(ledger.NewAccount { name: "Checking", kind: .Checking, opening, opened })?
    let shown = ledger.Ledger.statement(account.id, today, 90)?   // transactions, balance, daily history
}
```

`Ledger` has eight calls: `overview`, `statement`, and `create_`, `edit_` and `delete_account`,
`add_`, `edit_` and `delete_transaction`. An edit names the row and gives every field it should have.

The other layer is `db.Sqlite`. Both load a `Book` and let it decide, so they refuse and answer alike.

## Rules

- **Sign.** `Transaction.amount` is positive for money in. The `balance` package counts money in as
  negative; `balances.blood` flips it, and nothing else does.
- **Liabilities.** A credit card's or loan's balance is the amount owed, so money in lowers it. Net
  worth is assets minus liabilities.
- **The opening balance is the balance as the opening day begins.** The calculator lets a valuation
  decide its whole day, so an anchor on the opening day would swallow that day's transactions. The
  adapter puts the anchor on the day before. This differs from Rails, where they are swallowed.
- **A transaction before the opening day is refused** (`BeforeOpening`): the calculator would ignore it.
- **A property takes no transactions** (`FixedBalance`). In the calculator, as in Rails, they do not
  move a property's balance; Rails accepts them all the same. Valuations are not here yet, so a
  property keeps its opening value.
- **A transaction dated after today** counts in the balance but not in the history, which ends today.
- **An edit obeys every rule that creating does**, through the same code, and a refused change changes
  nothing. An edit or delete of something that is gone is `UnknownAccount` or `UnknownTransaction`.
- **An account cannot be made to open after its first transaction** (`OpenedTooLate`, with that
  transaction's day, which is the latest allowed). Moving the opening past it would silently drop money
  from the balance; moving the transaction instead would change what the user recorded.
- **An account's kind can change**, because a wrong choice when creating it should not mean typing
  everything again. Balances are always calculated, so nothing stored has to be converted: the
  transactions keep their direction, and an amount owned becomes one owed or the reverse. The one
  exception is a property, which takes no transactions: an account that has some cannot become one
  (`HasTransactions`). Its currency cannot change.
- **Deleting an account deletes its transactions.** Deleting can be refused as `TooLarge` too: without a
  large payment, or a large debt, what is left may not fit.
- **An id is never used twice in a ledger**, not even that of the newest row after it was deleted. `Book`
  keeps the highest ids ever given out, `last_account` and `last_transaction`. Before, an id was the
  number of rows plus one, which any delete would have made collide.
- **Nothing is rounded.** A number that does not fit is `NotAnAmount`; a sum that does not fit is
  `TooLarge`, and the change is not made.
- **`Reply.Changed`** answers an edit or a delete and repeats the request, so that a window knows which
  form it is about. After deleting an account it shows the one the request named as `next`.
- **`Reply.SavedUnread`** means the change was saved and only reading back failed, so that a user is
  never told to repeat something that worked.

## Differences from Rails

| | Rails | Here |
|---|---|---|
| Kind of an existing account | no way to change it in the app | can change, see above |
| Latest opening day | the day before the first entry | the day of the first transaction, since the opening balance is that of the day's beginning |
| Moving a transaction to before the opening | accepted, and left out of the balance | refused |
| Editing an account's balance | sets today's balance, by moving the opening or adding a valuation | edits the opening balance itself |
| Deleting an account | marked, then deleted by a background job | done at once, in one step |

Read from `account/opening_balance_manager.rb`, `accountable_resource.rb`, `entryable_resource.rb` and
`account.rb`, not run.

## Tests

15 tests. `laws_tests.blood` checks, on 200 generated ledgers, that the balance and every day of history equal
the opening balance plus the signed transactions, by a fold in whole numbers that shares nothing with
`balance`. A third law does up to 29 generated creations, additions, edits and deletes on each of 200
ledgers, many of them against the rules, and compares every balance, day, id and refusal with plain
numbers kept beside them; a refused change must leave the whole `Book` equal to what it was. They run natively on their own tapes: the VM engine that shrinks failures refuses the
layers `balance.forward_at` provides. The tests of the service itself are in `../db/contract_tests.blood`,
which runs one body against both layers.
