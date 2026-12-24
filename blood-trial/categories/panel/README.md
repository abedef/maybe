# categories.panel

The Categories panel and two pickers for a transaction form. No I/O: state, messages, `update` and `draw`,
like `screen/`. A package of its own because `ui` brings in native code, which the service does not need.

| File | Holds |
|---|---|
| `state.blood` | `State`, `Msg`, `update`: requests are left in `State.outbox`, replies come back as `Msg.Answered` |
| `view.blood` | `draw`, and `Field`, which says where the fields are |
| `category_picker.blood` | `CategoryPicker`, `CategoryPick`, `draw_category_picker` |
| `tag_picker.blood` | `TagPicker`, `TagPick`, `draw_tag_picker` |
| `demo.blood` | the panel beside a form with both pickers: how to embed them |
| `shoot.blood` | `main`, which writes pictures of the demo |

```sh
blood build categories.panel.main -o /tmp/shoot && /tmp/shoot DIR   # nine PNGs, light and dark; macOS
```

- `update` returns the field that should have the keyboard now, if that changed; `Field.id(at)` turns it into an id
  for `cmds.focus`, given where the panel is drawn.
- The form takes the place of the list while it is open. The question before a deletion is asked under the
  category's row; the choice of a replacement is only there when it has transactions.
- The panel uses the category picker itself, for the parent and for the replacement.
- `CategoryPicker` is given its choices each time it is drawn. Enter takes the first match, and does nothing
  but close the list when nothing was typed or nothing matches.
- `TagPicker.update` returns the request for a tag to create. Call `catch_up` with every new catalog: it
  chooses the tag once it exists and lets go of deleted ones.
- An answer may come late. A second press is ignored until it arrives, and it does not touch a form opened since.

21 tests, by clicks and keys on the demo in `ui`'s headless window (`desk_tests.blood`).
