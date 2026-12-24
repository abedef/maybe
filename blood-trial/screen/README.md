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
| `state.blood` | `State`, the two forms, `Msg`, `update` |
| `view.blood` | `draw`: sidebar, account form, account page, list; and the ids of its parts |
| `chart.blood` | 90 days of balances as strokes on a canvas |
| `look.blood` | colours and text styles |
| `text.blood` | money and dates as text, reading what was typed, refusals as sentences |
| `desk.blood` | `Desk`, a headless window for tests here and in `app` |

- An answer may come late. A form ignores a second press until its answer arrives, and a statement of an
  account the user has left is dropped.
- `draw` cannot have `needs`, and `money.Money.format` needs a currency table, so `money_text` calls the
  pure `format_with` with dollars written out.
- The chart uses 92 strokes. A canvas drops strokes past 256 without saying so; a longer period needs thinning.
- The filter matches a name, or a date or amount written as the list shows it or as the form takes it
  (`Dec 9` or `2026-12-09`, `1,410` or `1410`).
- The list shows 100 transactions and a "Show more" button, not a virtual list.
- Cmd+N opens the account form, Cmd+F the filter; Enter in a field submits its form.
- An empty field draws its hint in the field's own colour, so `field_style` picks a faint one.
- Amounts are typed as plain digits with at most two decimals; `1,234.56` is refused rather than guessed at.
