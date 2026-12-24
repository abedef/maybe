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
- **Nothing is rounded.** A number that does not fit is `NotAnAmount`; a sum that does not fit is
  `TooLarge`, and the change is not made.
- **`Reply.SavedUnread`** means the change was saved and only reading back failed, so that a user is
  never told to repeat something that worked.

## Tests

`laws_tests.blood` checks, on 200 generated ledgers, that the balance and every day of history equal
the opening balance plus the signed transactions, by a fold in whole numbers that shares nothing with
`balance`. They run natively on their own tapes: the VM engine that shrinks failures refuses the
layers `balance.forward_at` provides. The tests of the service itself are in `../db/contract_tests.blood`,
which runs one body against both layers.
