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
blood build categories.panel.main -o /tmp/shoot && /tmp/shoot DIR   # eleven PNGs; macOS only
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
- An answer may come late. Until it arrives the button reads "Saving…" or "Deleting…" and a second press is
  ignored. The form and the question each remember the request they sent, so the answer to an earlier one
  touches neither a form opened since nor a later one that is itself waiting; a refusal that has lost its form is
  shown as a notice above the list.
- **Long names.** A name is shown whole up to 40 cells (`ui.tokens.fit`: a Latin letter is one cell, most
  emoji and ideographs two) and cut at the end with an ellipsis beyond that, between characters as a person
  sees them. In the list, the pickers and sentences it may go on to further lines, and rows grow with it.
  In a button it is one line, cut by its measured width (`fitted`). The budgets are for a panel 440 points
  wide and a form 230 points wide inside, which is the demo in a window of 760 points; nothing is known
  about narrower ones. The badge shows the first character as a person sees it, so a whole emoji.
- Right-to-left names are passed to `ui` as they are: the order of the characters on screen is its doing,
  and the ellipsis is put at the end of the text as stored.

The last two pictures, `narrow-list.png` and `narrow-delete.png`, are of long, emoji, Arabic and Hebrew names
in a window 760 points wide. Blood 0.0.19's `ui` has no window host on Linux without the Wayland, XCB and
xkbcommon headers, so there the program builds and writes nothing. `narrow_tests.blood` checks the same
scenes without pictures: `ui.lint_layout` reports no text wider than its box, nothing cut off and nothing
overlapping, and every part of a row is inside its row.

40 tests, by clicks and keys on the demo in `ui`'s headless window (`desk_tests.blood` holds the helpers):
`panel_tests.blood` (25), `picker_tests.blood` (8) and `narrow_tests.blood` (7).
