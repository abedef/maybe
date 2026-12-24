# screen

The window: `State`, `Msg`, `update` and `draw`. It does no I/O and opens no window, so the same package
can run under `ui.app` on the desktop, `ui.web` later, or neither, as its tests do.

```
input -> Msg -> update(state) -> state.outbox: [ledger.Request]
                    ^                      | whoever runs the window
                    +-- Msg.Answered(ledger.Reply) <-- ledger.answer(request, today)
```

| File | Holds |
|---|---|
| `state.blood` | `State`, the three forms, `Msg`, `update` |
| `view.blood` | `draw`: sidebar, account form, account page, list; and the ids of its parts |
| `chart.blood` | 90 days of balances as strokes on a canvas |
| `look.blood` | colours and text styles |
| `text.blood` | money and dates as text, reading what was typed, refusals as sentences |
| `desk.blood` | `Desk`, a headless window for tests here and in `app` |

## Editing and deleting

- Clicking a transaction, or Enter on it, opens it in a form **where new transactions are typed**, not in the list:
  no filter, "Show more" or scrolling can then hide it. Its row is highlighted if it is listed. The form
  for new transactions comes back as it was left.
- "Edit account" beside the balance opens the account form, filled in. Every kind is offered; one the
  account cannot become is refused in words.
- Delete asks first, in the place of the form. The question names what would go, for an account with the
  number of its transactions. The focus is on "Keep it", so Enter alone deletes nothing.
- Escape goes back one step: from the question to the form, from the form to the page.
- After an account is deleted the one below it is shown, or else the one above, or else the form for a
  new account.
- Going to another account, or clicking another transaction, drops an edit without asking. Clicking the one
  being edited does not.
- The chart is lower while a transaction is edited, by as much as that form is taller, and the same for a line
  saying what is wrong and for a notice or warning above the page. So **the list does not move under the
  pointer**: before, the second click of a double click opened a different transaction, also when the first
  click took a warning away. Two things still move it: text long enough to wrap onto a second line, and a
  notice, a warning and a mistake in an edit all at once, when the plot is at its least height of 32.
- The filter and the number of rows shown stay as they were. A transaction that no longer matches the
  filter once saved leaves the list.
- The refresh every minute never touches a form. A form also makes its account the selected one, so a
  late answer about another cannot change the page beneath it.
- An answer names its request. If the user has left the form it is about, a success changes only the
  figures, and a refusal is shown above the page as `State.warning` until they turn to something else.
- An account or transaction another program deleted is said to be gone, and the window looks again, also when
  it is the account that would have been shown after a delete.
- An amount finer than a cent, which this window cannot make, is shown in full and kept if left alone.

## Details

- An answer may come late. A form ignores a second press until its answer arrives, and a statement of an
  account the user has left is dropped.
- `draw` cannot have `needs`, and `money.Money.format` needs a currency table, so `money_text` calls the
  pure `format_with` with dollars written out.
- The chart uses 92 strokes. A canvas drops strokes past 256 without saying so; a longer period needs thinning.
- The filter matches a name, or a date or amount written as the list shows it or as the form takes it
  (`Dec 9` or `2026-12-09`, `1,410` or `1410`).
- The list shows 100 transactions and a "Show more" button, not a virtual list.
- Cmd+N opens the account form, Cmd+F the filter; Enter in a field submits its form. Tab reaches the
  transactions listed.
- An empty field draws its hint in the field's own colour, so `field_style` picks a faint one.
- Amounts are typed as plain digits with at most two decimals; `1,234.56` is refused rather than guessed at.

53 tests: `screen_tests.blood`, and `edit_tests.blood` for editing and deleting.
