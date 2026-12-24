# categories

Categories, tags and merchants, and what is recorded about each of the ledger's transactions: at most
one category, at most one merchant, any number of tags and a note. A plain Blood service with a layer in
memory and one on the ledger's SQLite file. [`panel/`](panel/) is the screen for it.

| File | Holds |
|---|---|
| `types.blood` | the types, `Refusal`, and `service Categories` |
| `color.blood`, `defaults.blood` | `Color` and the palette; the default categories and the icon names |
| `book.blood` | `Book`, everything in memory; it makes every decision |
| `memory.blood`, `sqlite.blood` | `Categories.Memory(book)` and `Categories.Sqlite` |
| `schema.blood` | `migrations()`: version 100 |
| `faults.json` | the one-line faults for `bin/dx mutate` |
| `request.blood` | `Request`, `Reply` and `answer`: the same calls as data, for a window |

```blood
provide { sql.sqlite.Open(path, .{}), categories.Categories.Sqlite } {
    let food = categories.Categories.create_category(categories.CategoryDraft { name: "Food", color, icon: "utensils", side: .Expense, parent: .None })?
    categories.Categories.categorize([12, 15], .Some(food.id))?
    categories.Categories.details([12, 13])?                              // one Details for each, in that order
    categories.Categories.transactions_in(food.id, .WithSubcategories)?   // ids, ascending
    categories.Categories.delete_category(food.id, .Some(groceries))?     // Deletion { transactions: 2, subcategories: 0 }
}
```

## Rules

- **Two levels.** A subcategory's parent is a top-level category on the same side (income or expense).
  Refused: a parent that is a subcategory (`TooDeep`), a parent for a category that has subcategories
  (`HasSubcategories`), itself (`OwnParent`), a parent on the other side (`OtherSide`).
- **A subcategory has its parent's colour and side**, always: changing the parent changes both below it.
- **Deleting a category** moves its transactions to the replacement, or leaves them uncategorized without
  one. Its subcategories become top-level categories and keep their transactions and colour. `Deletion`
  counts both. The replacement may be one of the subcategories.
- **Deleting a tag** can give its transactions another one. **Deleting a merchant** only takes it off.
- **Names** are kept without the blanks around them (`tidy`), are not blank, and are unique among
  categories, among tags and among merchants. Case counts: `food` and `Food` are two names. A blank is
  any Unicode white space, a zero-width space or joiner, a word joiner or a byte order mark, not only
  the ASCII ones `str.trim` knows; blanks inside a name stay. A name or icon made only of characters
  that draw nothing (`unseen`: blanks, control characters, a soft hyphen, direction marks, fillers) is
  refused as blank. Icons are tidied like names. A note is tidied too, and may be anything.
- **A colour** is `#rrggbb`; `Color` can hold nothing else. **An icon** is a name and is not checked against
  `ICONS`. Nothing here can draw it.
- **`add_defaults`** creates those of the 14 default categories whose name is not in use. Nothing calls it
  by itself.
- **`assign`** replaces everything recorded about one transaction. **`categorize`** changes only the
  category, of all the transactions given or of none.
- Ids are never given out twice, so an old id cannot come to mean something else.
- A refused change changes nothing.

Totals are not here. `details` and `transactions_in` are what reports, budgets and search need.

## In the file

Tables `categories`, `tags`, `merchants`, `assignments`, `assignment_tags` and `category_last_ids`. A
change is one write transaction that also reads what it decides on. Deleting a row of the ledger's
`entries` deletes what is recorded about it here (`ON DELETE CASCADE`). Clearing everything about a
transaction leaves a row that says nothing, and `details` cannot tell it from no row.

What a call reads does not grow with the ledger. Every call reads the categories, tags and merchants,
which are as many as a person made. Of what is recorded about transactions it reads only the rows it is
about: those of the transactions asked for, of one category, one tag or one merchant. `Book` still makes
every decision, on that part. More than 200 transactions in one call are read in one go, with everything
between the lowest and highest of their ids. The two-level rule and the shared colour and side are kept by
`Book`, not by the tables.

Blood's SQLite (`bsqlite`, 0.0.19) finds rows by `=` on a key or index, by a range of keys and by a join on
one, but walks the whole table for `IN (...)`, for `OR`, for an indexed column with `ORDER BY`, and to
delete from `assignment_tags` by the transaction alone. The statements avoid all four and rows are put in
order in Blood. Measured on Linux with 20,000 categorised and tagged transactions: `details` of three
went from about 31 ms a call to under 0.1 ms, `assign` from about 33 ms to about 1 ms. Two costs still
grow with the ledger: `catalog` counts each category's transactions from the index (2 to 8 ms at
20,000), and deleting a category, tag or merchant makes the engine check its foreign keys by walking
the child table (40 to 70 ms at 20,000).

## Differences from Rails

Each was confirmed by running Rails; its answer is under `divergences` in
`../fixtures/categories_oracle.json`.

| Rails | Here |
|---|---|
| Recolouring a parent leaves its subcategories with the old colour until each is next saved | they follow |
| A parent can change side; its subcategories stay on the other side and are invalid from then on | they follow |
| A category can become its own parent, and is then missing from the lists of top-level categories | `OwnParent` |
| `" Food "` and `"Food"` are two names; so is `Food` with a no-break or ideographic space around it | blanks of every kind come off the ends |
| A zero-width space, a byte order mark or a direction mark alone is a name | `BlankName` |
| Replacing a category by itself deletes it and leaves its transactions uncategorized | `ReplacesItself` |
| Replacing a tag on a transaction that already has the replacement tags it twice | once |
| Any text is a colour | `#rrggbb` only |

By design, without a Rails value: merchants have a name only (Rails gives a family merchant a random
colour), the default for `Travel` keeps Rails' icon `plane` although Rails' icon list lacks it, and
"delete all" is not offered.

## Tests

41 tests in this package, 40 in `panel/`; `bin/dx test categories categories.panel` runs both.

- `contract_tests.blood` (16) runs one body of expectations against both layers, among them the order of
  names that differ only in case, and compares every reply of 60 generated sessions.
- `laws_tests.blood` (9) checks on 400 generated sessions each that nothing points at what is gone, that
  there are two levels, that a refusal changes nothing, and that a deletion moves exactly what it should;
  and that blanks of every kind come off names, icons and notes, on both layers.
- `rails_tests.blood` (5) replays 150 sessions of 14 steps generated by Rails
  (`tools/oracle/categories.rb`; 2100 steps, 449 refused): each step is accepted or refused alike and
  leaves the same. The generator leaves out the differences above. The palette, the icon list and the 14
  default categories are compared with Rails' own. Regenerating the fixture on 2026-12-24 gave the same
  file, byte for byte, before the case of the other blanks was added to it.
- `file_tests.blood` (7) reopens a real file, tries what the tables refuse, and shows that `sql.migrate`
  refuses a ledger step added below version 100 once the categories are in a file.
- `cost_tests.blood` (4) counts, through a layer in front of `sql.Db`, the rows each kind of call reads on
  a ledger of 30 and of 700 transactions, which must be the same; asks Blood's SQLite for the access path
  of every statement, none of which may walk a table of the ledger; and reads 460 transactions at once.

Fault injection, 2026-12-24: `bin/dx mutate blood-trial/categories/faults.json -j 1 -- categories
categories.panel`. Of 196 one-line faults in this package and `panel/`, 174 were caught by a failing test
at first. One of the 22 others showed code that did nothing, which was removed, so the list now has 195.
Each of the remaining 21 got a test and is caught now. An independent review then ran the whole list
again (195 of 195 caught) and 25 faults of its own, of which 4 in `panel/` survived: an edit losing the
colour, a notice left after the list is read again, a deletion refused elsewhere shown under an open
question, and the chosen colour not marked. Each got a test, and so did a fault the review found by
reading: the answer to a form that was given up was taken for the answer to the form sent after it. The
list now has 201 faults; the six added and the four whose lines changed were run and caught, the other
191 were not run again after that change to `panel/state.blood`.

## Integration notes

1. **Migrations.** Run `db.migrations()` followed by `categories.migrations()` in one `sql.migrate` call.
   The tables refer to `entries`, so the ledger's come first.
2. **The version ranges do not survive a release.** `sql.migrate` refuses, with `Usage`, a step whose version is lower
   than one already in the file. Once a file has version 100, a new ledger step 3 can never be applied
   to it; the same goes for a new step 101 after any 200. `file_tests.blood` has this as a test. Merging all features before the
   first run of each file is fine. After that, new steps of every package need versions above the highest one
   ever released, or a runner that keeps a history for each package.
3. **Layer.** Provide `categories.Categories.Sqlite` beside `db.Sqlite`; both only need `sql.Db`.
4. **The panel.** Give it a place in the window with `v.scope`, carry out `State.outbox` with
   `categories.answer`, and return each reply as `Msg.Answered`. `panel/demo.blood` does exactly this.
   When transactions change elsewhere, send `Msg.Refresh`: the counts are read, not kept.
5. **Transaction form.** Embed the two pickers as `panel/demo.blood` does. A new transaction has no id before the
   ledger has saved it, so call `assign` after `add_transaction`. The two are separate commits: if the
   second fails, the transaction is there without its category and the form should say so.
6. **Transaction list.** Ask `details` once for all the ids shown, not once a row: one call is one
   read transaction. Up to 200 ids are looked up one by one; more are read as one range of ids.
7. **Deleting entries** in the ledger needs nothing extra: the cascade does it. `Ledger.Memory` and
   `Categories.Memory` do not know of each other; tests that use both set `Book.transactions`.
8. **Open.** Tags can be created from the picker, but there is no screen to rename or delete tags, nor any for
   merchants; the service has all of it. Colours in `panel/look.blood` are copied from
   `screen/look.blood`, which is private: share one when both can be edited. Lucide icons are not drawn; the
   panel shows the first letter instead.
