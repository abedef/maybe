# web

The same window as [`app`](../app/README.md), in a browser: `screen`, unchanged, compiled to WebAssembly on
Blood's `ui.web`. The ledger is in the page too. There is no server behind it, only a program that hands
out the files.

```sh
bin/dx web        # build, serve on 127.0.0.1:$DX_WEB_PORT (bin/dx status shows it), print the address
bin/dx web-test   # build, then try the page in a headless browser (also the last step of ./ci.sh)
```

| Address | Shows |
|---|---|
| `/` | the ledger this browser has stored, or on a first visit a demo ledger |
| `/?start=empty` | the same, but a first visit starts with nothing |
| `/?rows=5000` | the demo ledger with 5,000 more transactions (at most 200,000); never stored |

Under the window are two buttons: **Download ledger** saves the ledger on screen as a JSON file, and **Load a
ledger file** replaces the stored ledger with one from such a file, after asking. To start over, run
`localStorage.removeItem('maybe.ledger')` in the browser's console and reload.

| File | Holds |
|---|---|
| `page.blood` | `Page`: window, ledger, date. `react` is the one place a request meets the ledger |
| `kept.blood` | `Kept`, the `ledger.Ledger` layer of a page |
| `file.blood` | the ledger as JSON, and the checks on reading it back |
| `demo.blood` | the demo ledger |
| `exports.blood` | the C exports that JavaScript calls; each only unwraps the page |
| `page/` | the HTML page; `app.js` (date, storage, files, Enter, Ctrl+F); `strokes.js` (the chart) |
| `build.sh`, `tools/` | the build, a file server for this computer only, a stand-in linker |
| `smoke.sh`, `tools/smoke.js` | the page tried in a real browser with Playwright (`bin/dx web-test`) |
| `tools/measure.js` | times reading a large ledger in a browser; prints, tests nothing |

## How it works

A `ui.web` module may import nothing, so it cannot ask for the time, storage or the network. The page's
JavaScript owns the loop, calls the exports, and hands those things in.

```
input -> step_surface -> screen.update -> react -> ledger.answer (Kept) -> screen.update -> frame
date  -> set_today                                    |
localStorage <- pack_ledger, read_ledger <------------+   after every frame that follows a change
localStorage -> begin_ledger                              at the start, and when another tab stored something
a file <- export_ledger, read_ledger                      Download ledger
a file -> load_ledger                                     Load a ledger file: the same check, then stored as a change
```

**Storage.** Blood cannot reach the browser's storage, but the page can: after a change the module writes
the whole ledger as text and `app.js` puts it in `localStorage`, in the same task that paints the change.
A reload brings it back. When storing fails, or what is stored cannot be read, a red line above the window
says that changes will be lost, and what was stored is left alone. The ledger stays in one browser profile
on one computer, and clearing site data deletes it: the file from **Download ledger** is the only copy that
survives that.

**The stored text** is one JSON object, version 2 of the format:

```json
{"version":2,"last_account":2,"last_transaction":3,
 "accounts":[{"id":2,"name":"Card","kind":"credit_card","currency":"USD","opening":"12.5000","opened":"2026-12-14"}],
 "transactions":[{"id":3,"account":2,"day":"2026-12-15","name":"Fuel","amount":"-3.0000"}]}
```

`last_account` and `last_transaction` are the highest ids the ledger ever gave out. An account or transaction
that was deleted may have had them, so the lists cannot say, and without them a reload would give a deleted
id out again. Accounts and transactions are each in the order of their ids, and deleting leaves gaps.

Version 1, which pages wrote before there was editing and deleting, had neither field and no gaps: its ids
ran from 1. It is still read, from storage and from a file, with the largest id of each kind as the last
one, and refused as it was before (a gap in its ids included). The next change stores it as version 2. A
page built before this change refuses version 2 and says the stored ledger cannot be read; it leaves the
text as it is.

- Reading checks everything a `Book` would have refused, because anyone can edit what a browser stores:
  ids, names, kinds, days, amounts, and that the balance fits on every day, not only the last. An id that
  repeats, is out of order, or is higher than the stored last id is refused, as is a version 2 text without
  the last ids, or with a last id of 9223372036854775807, after which there is no next one.
  That guard is one step short, and only a text edited by hand gets there: with a last id of
  9223372036854775806 the text is read, the next account or transaction takes the final id, and the page
  then stores a text it refuses on the next load; one more and `ledger.Book` traps on overflow. Not fixed
  here: the addition is in `ledger/`.
- A file is read by the same `read_book` as a stored ledger, so a file that is no ledger changes nothing and
  says so. A loaded ledger replaces a stored one that could not be read, and the page stores again.
- A change in one tab appears in the others. Two tabs that change the ledger within about 20 ms of each
  other still keep only one of the two changes, because `localStorage` has no lock and Chromium shows a tab
  another tab's write only when it delivers the event. But the loss is no longer silent. Two things say so:
  - A tab stores a change only if what is stored is still the text it last read or wrote; otherwise it shows
    the stored ledger and a line saying its last change was not kept. In Chromium this fires rarely (an
    independent check saw it in 1 of 40 real races), since the tab usually cannot see the other write yet.
  - Every write also stores `maybe.ledger.from`, the id of the version and of the one it was made from. When
    the event of the other tab's write arrives and that version was not made from this tab's own, this tab
    shows the stored ledger and the same line. Before this, the same race lost a change with no message in
    8 of 8 tries at 0 ms apart and 4 of 8 at 5 ms.
  Not covered: the ledger and `maybe.ledger.from` are two keys, written one after the other, so a tab closed
  between the two writes leaves an id that belongs to no ledger; the next race after that may go unnamed.

**Building** needs a `wasm-ld` as new as Blood's LLVM (23). `build.sh` uses `BLOOD_WASM_LD`, or the first of
`wasm-ld`, `wasm-ld-25`, `-24`, `-23` that is version 23 or newer, or on a Mac `wasm-ld` from the path
(`brew install lld`) or else `tools/wasm-ld-old.sh`, which gets by with an Android NDK's older linker and
Homebrew's `llvm`. The measurements made on the Mac used that stand-in.

On Linux the C compiler must be as new as well: Ubuntu 24.04's clang 18 cannot read what Blood writes for
WebAssembly (`getelementptr nuw`), so `build.sh` looks for `clang` 23 or newer the same way and sets
`BLOOD_CC`. Built and run on Ubuntu 24.04 with `clang-23` and `lld-23` from apt.llvm.org
(`deb http://apt.llvm.org/noble/ llvm-toolchain-noble-23 main`). Without them `build.sh` says what is
missing and exits with status 3.

`build.sh` copies `ui.web`'s JavaScript from the package cache and adds three lines to it: a hook after
painting, and access to `send` and to the exports. It stops if they no longer apply. This, and
`page/strokes.js`, are tied to Blood 0.0.19.

## Differences from the desktop app

- The ledger is in the browser's storage, not in a SQLite file. The two do not share anything.
- Cmd+N opens a browser window, not the account form. Ctrl+F and Cmd+F focus the filter, so the
  browser's own search is not available (it could not see text on a canvas anyway).
- `ui.web` does not draw a chart's strokes, an empty field's hint, or dark text in a light window's
  fields, and does not pass on Enter. `page/` supplies all four.
- Enter submits a form from one of its fields, here as on the desktop. With the focus on "Money in" it adds
  nothing in either: `screen` binds Enter to the fields only (`screen_tests.blood`, "Enter submits from a
  field only"). So this is not a difference, and nothing was changed.
- Editing and deleting go through the same `screen` and the same `ledger.Book` as on the desktop; only where
  the ledger is kept differs.
- Here a whole ledger can arrive from outside: another tab stored one (`begin_ledger`), or the user loaded a
  file (`load_ledger`). The desktop window has one ledger for as long as it is open, so `screen` has no rule
  for this and `Page.make_way` supplies it, when the ledger that arrives is not equal to the one on screen
  (the page's own changes never come this way):
  1. A form or question about a thing that exists is closed: a transaction or an account being edited, and
     a question about deleting either. One line above the window says "The ledger was changed somewhere
     else. What you were editing was closed and not saved." It stays until the user turns to something
     else. The same id in the new ledger may be another thing, so a Save or Delete that was on screen
     must not reach it; an account edit the user had cancelled is forgotten too, without the line.
  2. A form for a new thing stays exactly as typed. The form for a first account, which `screen` opens on a
     ledger with no accounts and leaves to the user to close, goes when accounts arrive and nothing was
     typed in it; a name, an opening balance or a changed date each count as typed, a chosen kind does not.
     A form the user opened over a ledger that had accounts stays, typed in or not.
  3. A new transaction's fields stay while the account on screen is in the new ledger. When it is not, they
     are emptied, because `screen` would show them under whichever account comes next; the line above is
     shown only if a name, an amount or a date had been typed.
  4. A ledger equal to the one on screen changes nothing in the window. A file is still stored, since what
     was stored before may not have been readable.

  "Is in the new ledger" goes by id, as everything in `screen` does: an account with the same id and
  another name keeps the fields typed for it. After midnight a date that `screen` filled in is yesterday's
  and counts as typed. All of this is done by writing to `screen.State`, whose fields are public; `screen`
  has no message that closes every form at once.
- The two file buttons are HTML under the window, not part of `screen`: the desktop app keeps its ledger in
  a file already.
- A screen reader gets the buttons and fields only. Balances, transactions and the chart are not
  exposed, and the account rows have a description but no name.

## Checked in a browser

On 2026-12-24, in the Claude desktop app's built-in browser (Chrome 156 on an Apple silicon Mac, a WebGPU adapter present), by mouse
and keyboard, reading the figures off screenshots:

- The demo ledger's balances matched a sum by hand: $8,791.00, $9,165.61, $385.10 owed, $215,000.00, net
  worth $232,571.51.
- Created a credit card owing $250.00 (Enter submitted the form), spent $120.40, repaid $100: it owed
  $270.40, and net worth was $232,301.11. Reloaded: the same.
- Filtered by `120.4` after Cmd+F (1 of 2 shown), switched to dark and back.
- `5.004` was refused with a sentence. Two tabs open: each showed what the other added.
- With unreadable text stored, and with the storage full, the red line appeared and the stored text stayed.
- The first try on an empty ledger lost what was typed at once, because the browser's focus was not on
  the name field. Fixed in `app.js` and tried again.

A second session by a reviewer the same day, same browser, on a rebuilt page:

- The demo figures above again, also recounted outside Blood; with `?rows=20000` checking showed $8,594.00
  and net worth $232,374.51, as recounted.
- A payee `<b>Tëst</b> "q" 日本 🚆` was drawn and stored as typed. `0.0001` and `922337203685477.58` were each
  refused with a sentence. $12.34 in gave $8,803.34 and $232,583.85.
- From `?start=empty`: a loan owing $10,000.50 opened 2024-02-29, $250.25 paid in: $9,750.25 owed. A second
  tab stored a change and the first showed it ($9,800.00). A reload kept a card purchase of $20.05.
- Found and fixed: `?rows=-1` asked for four billion transactions and the page died blank; a stored ledger
  whose balance did not fit on an earlier day was accepted and showed an empty window with no banner.
  Both were tried again after the fix: the first shows the demo ledger, the second the red line.
- Enter submits only from a field. With the focus on "Money in" it presses that button again. The desktop
  window does the same (see "Differences from the desktop app").
- Memory after loading was 7.8, 8.6 and 10.6 MB for 100, 5,000 and 20,000. First paint could not be
  measured again: this browser recorded no paint entry in that session.

| Transactions | First paint | WebAssembly memory after loading, and after a change | Adding one | Redraw |
|---|---|---|---|---|
| 100 | 204 ms | 7.8, 7.9 MB | 3.0 ms | 0.8 ms |
| 5,000 | 184 ms | 8.6, 9.4 MB | 3.9 ms | 0.9 ms |
| 20,000 | 228 ms | 10.9, 14.1 MB | 5.6 ms | 0.9 ms |

One run each, from this computer, while other builds were running; times include painting commands but not
the GPU. Storing 20,000 transactions took 5 ms to write out and 1 ms to store 1.8 MB.

A third session, on 2026-12-24 on Linux (Ubuntu 24.04, x86-64, 4 cores) in Playwright's headless Chromium,
which has no WebGPU adapter, so this was `ui.web`'s Canvas 2D path: the ten checks of `tools/smoke.js`
(below), and `tools/measure.js` for reading a large ledger. The demo ledger with `?rows=N` was written out
and read on a fresh page by `begin_ledger`, which is JSON decoding, every check in `read_book` and the first
statement. One run each; the first column was repeated three times.

| Stored ledger | Text | `begin_ledger` | WebAssembly memory before, after | Reload from `localStorage` | One change, Enter to stored |
|---|---|---|---|---|---|
| 4 accounts, 20,052 transactions | 1.8 MB | 36 to 45 ms | 5.3, 13.5 MB | ready 96 ms after navigation, 12.0 MB | 55 ms, 16.5 MB |
| 4 accounts, 200,052 transactions | 18.6 MB | 188 to 217 ms | 5.3, 91.0 MB | refused: `QuotaExceededError` | not measured |
| 50 accounts, 200,000 transactions over ten years | 16.2 MB | 357 ms | 20.7, 72.7 MB | not measured | not measured |
| 500 accounts, 200,000 transactions over ten years | 16.5 MB | 2,294 ms | 20.9, 73.1 MB | not measured | not measured |

- The pass in `read_book` that checks every earlier day of every account is not what the time goes on with
  few accounts: the same page built without it read the first two ledgers in 30 to 42 ms and 153 to 228 ms,
  inside the spread of the runs with it, and ended on the same memory. It reads every transaction once for
  each account, so it shows with many: 500 accounts took 2.3 s against 0.36 s for 50 (the last two rows
  include the text's own copy in "before").
- Headless Chromium refused to store the 18.6 MB text, so a ledger of 200,000 transactions can be loaded
  from a file and shown, but the page then says it could not store the change. The limit met here was
  between 1.8 and 16 million characters; it was not looked for more closely.
- Writing the ledger out for a download took 11 ms for 20,052 transactions and 74 ms for 200,052.

**Long lists.** Memory stays low because the window lists 100 transactions at a time. Every "Show more"
costs (measured in the ledger of 20,000): 500 or 1,000 rows took 50 MB, 2,000 took 95 MB, 5,000 took 363 MB with 13 ms a redraw. WebAssembly never gives
memory back until the page is reloaded. A virtual list in `screen` would end this.

**Size.** `surface.wasm` was 1,075,900 bytes (394,231 with gzip, 295,259 with brotli) before the file exports;
built on Linux with them it is 1,095,635 bytes (391,881 with gzip). The scripts, styles and
shader are 164 KB, 45 KB with gzip. `tools/serve.py` compresses nothing.

## Tests

34 tests in Blood, run natively by `bin/dx test`. `page_tests.blood` drives a `Page` with the same events and
edits the JavaScript sends, and calls the exports themselves, the two for a file among them; one session
edits and deletes a transaction and an account by pointer, reloads, and finds the next ids new.
`file_tests.blood` compares `Kept` with `Ledger.Memory` on 120 generated sessions of creating, adding,
editing and deleting (each ends by asking for every account in full and making one more account and
transaction, so the replies show the whole book and its last ids), and reads every resulting ledger back.
Six tests replace the ledger under a form, from another tab and from a file each time: a transaction or
an account being edited and a question about deleting are closed with the line, and every Save and Delete
sent afterwards leaves the new ledger as it arrived; new-account and new-transaction forms keep what was
typed, field by field; and the same ledger arriving again closes nothing.
It makes each of the four new changes through `Kept` beside a `Book` of its own, reads a version 1 text,
reads a ledger with gaps, breaks a version 1 ledger in 30 ways and a version 2 ledger in more than 50, and holds the
demo ledger to figures recounted outside Blood.

**In a browser.** `smoke.sh` builds the page into a temporary folder and `tools/smoke.js` serves it on a free
port and drives it in headless Chromium with Playwright: ten checks, each in a browser context of its own.
The window is a canvas, so balances are read from what `ui.web` gives a screen reader (each account row is a
button described as "Name $balance"), and the pointer clicks where those buttons are.

None of the ten edits or deletes anything, and none has run since editing and deleting arrived: see
"Unproven".

1. the demo ledger loads, nothing is stored, no banner
2. money in changes the balance, twice in a row; a reload keeps it and goes on storing
3. Enter in a field submits; Enter on "Money in" does not
4. `?rows=-1` shows the demo ledger
5. `?rows=150` adds transactions and stores nothing
6. a corrupt stored ledger (cut short, with a balance that does not fit, or empty) shows the banner and stays as it is, even after a change
7. `?start=empty` starts with nothing, and an account made there is kept
8. a second tab shows a change and can make the next; a change made on a ledger another tab replaced is refused with a message
9. two tabs submit at the same moment, four times: both end on the stored ledger, and each change is either in it or its tab says it was lost
10. the ledger downloads as the stored text; four files that are no ledger change nothing; a file loads only after asking, is stored, and replaces a corrupt stored ledger

`./ci.sh` runs it last, and `bin/dx web-test` alone. It needs LLVM 23, node, Playwright and a browser. Where
one is missing it prints `web smoke test: SKIPPED:` with the reason and passes, so a machine without a
browser is never failed by it; `WEB_SMOKE=require` makes a skip a failure. Neither the Linux image nor the
CI workflow has those tools today, so there it is skipped, and it has run only on the Linux machine above.

**Fault injection** (`bin/dx mutate`). In Blood, web tests only: 127 one-line faults over the first three rounds. The first
two (76 faults, before this page had file exports) left one, "other accounts' days count" in `read_book`, which changes which days are checked
but never the answer; that loop is now `last_day`, which has a test, and the fault is caught. In the third
round the tests caught 41 of 51; with the tests changed or added since, all 51.

In the page (`bin/dx mutate FAULTS.json --run 'WEB_SMOKE=require web/smoke.sh'`, which builds and tries each
fault in its own copy): 24 faults in `page/app.js`, `page/index.html`, `build.sh` and one export. The first
checks caught 19; after three checks were extended, 22. The two left: an empty file is refused by the module
as well as by `app.js`, so dropping either guard changes nothing; and leaving `ui.wgsl` out of the site
is invisible here, because headless Chromium has no WebGPU adapter and never asks for it.

An independent check then tried 22 more faults in Blood and 5 in the page. One in Blood survived (`set_today`
with the same day counted as a change to store) and three in the page; a test and two checks were added,
and those two and five further faults in the same places are caught. Two page faults are left from that
round: without `file.value = ''` the same file cannot be chosen twice in a real browser, which Playwright's
file chooser does not show; and the storage handler without `e.key !== KEY` behaves the same, because it
reads the ledger again and compares.

A fourth round in Blood, over the lines changed for editing and deleting (`kept.blood`, `file.blood`,
`demo.blood`, `Page.begin`): 61 faults, 56 caught at first. One survivor changed behaviour (`Page.begin`
cleared the first-account form when one empty ledger replaced another); a line in a test now catches it.
A reviewer's 20 further faults left one more that changed behaviour (`Page.begin` asking whether the
ledger had no transactions, not no accounts, which closed a form opened over accounts without any); the
same test now has that case.
The four left change nothing that can be seen: `a.id > last + 1` for `a.id != last + 1` where `a.id <= last`
has already been refused, `<=` for `<` in `account_at` after the equal case has returned, a transaction's
account taken from the account found and not from the text, and the demo's transaction ids counted from
the list and not from `last_transaction`. No fault was tried in the page for this change: nothing in
`page/` changed, and the smoke test could not run.

A fifth round in Blood, after `Page.make_way` was written (the rule for a ledger that arrives under a
form, in "Differences from the desktop app"). A reviewer had left two faults that passed every test: the
guard on a last id of 9223372036854775807 applied only to a ledger with something in it, and the
first-account form closed with an opening balance typed and no name. The first is now caught by a test
on an empty ledger. The line the second was made in is gone, because the rule now keeps that form; the
fault that brings the old behaviour back (an opening balance not counting as typed) is caught. With those
two, 41 faults: 39 in `Page.begin`, `make_way` and the two functions that say whether something was typed,
one in `load_text`, one in `last_id`. All 41 were caught, after two cases were added while the faults
were being written (a form opened before the page had a date, and a new transaction's date taken out).
An independent check then found one more that passed every test (`make_way` clearing the first-account
form whenever the ledger on screen had no accounts, without asking whether the next one has any); the
first-account form test now has the case that catches it, an empty ledger replaced by a different empty
one (`last_account` 1, as after another tab deletes its only account), stored and from a file, with the
chosen kind kept.
No fault was tried in the page: nothing in `page/` changed.

The smoke test does not look at the canvas: the chart (`page/strokes.js`), the hints, colours and the dark
theme's look are unchecked, as is everything drawn through WebGPU.

## Unproven

- Editing and deleting in a browser. They arrived with `screen` from another branch, after every session
  under "Checked in a browser", and where they were joined to this page there was no LLVM 23, so the page
  was not built for WebAssembly and `tools/smoke.js` did not run. The Blood tests drive them through `Page`
  natively. `page/*.js` and `tools/smoke.js` were not changed: neither reads inside the stored text, and
  the two ledgers `smoke.js` stores by hand are version 1, which is still read and refused as before.
- Reading version 2 in a browser, for the same reason, and the time and memory figures above, which were
  measured on version 1 and on `read_book` before it looked accounts up by id.

- Any browser but the one above; phones; another computer (WebGPU usually needs HTTPS or localhost, and
  the Canvas 2D path was not tried here).
- `wasm-ld` from Homebrew. WebGPU on Linux (only Canvas 2D ran there), and Canvas 2D in a browser with a window.
- Firefox and Safari, in particular whether they deliver the `storage` event and refuse a stale write alike.
- A download or a file chooser in a browser with a window; only Playwright's were used.
- Input methods, paste, undo and a real screen reader. Midnight passing with the page open (only `set_today` is
  tested).
- The usual limit on `localStorage` is about 5 million characters, some 55,000 transactions. The Mac's browser
  allowed ten times that; headless Chromium refused 18.6 million and took 1.8 million. Where exactly a
  browser stops was not measured.

## Integration notes

1. **A ledger on a server.** A WebAssembly module cannot wait for an answer, so an HTTP layer cannot stand
   behind `ledger.Ledger` here: its calls return at once. The seam is one step up, at `ledger.Request` and
   `ledger.Reply`, which `screen` already treats as late answers. To switch: give both a JSON form (in
   `ledger`, shared with the server); in `react`, leave `state.outbox` alone; add two exports, one that takes
   the oldest request out as text and one that passes a reply to `Page.send(.Answered(reply))`; and
   `fetch` between them in `app.js` (`spikes/ui-web/page/app.js` has such a loop). `Kept`, `file.blood` and the storage code then go.
2. **`Ledger.Memory` does not link for WebAssembly.** Its `Mutex` needs `pthread_self`: `rejected emit: foreign
   symbol 'pthread_self' ... reachable on wasm32-unknown-unknown`. It also owns its book until its `provide`
   block ends, while here every call is a block. `Kept` stands in for it. If `ledger` ever offers a layer
   over a lent book without a `Mutex`, use that and delete `kept.blood`.
3. **Editing and deleting (`port-edit`): done.** `Kept` has the four new operations, each one line over
   `ledger.Book`. The stored text is version 2 with `last_account` and `last_transaction`, `read_book`
   accepts gaps and still reads version 1, and `demo` sets both (see "The stored text"). Not done: a smoke
   check that edits and deletes in a browser.
4. **`screen` should own the loop.** `react` repeats `carry_out` from `app/host.blood`. Moved to `screen` as
   `pub fn carry_out(mut s: State, today: ledger.Day, mut cmds: ui.Cmds<Msg>) needs { ledger.Ledger }`, both could call it.
5. **Names of fields.** `labelled` in `screen/view.blood` passes the hint as the field's label, so a screen reader
   says "YYYY-MM-DD" and not "Date". Pass `f.caption`; then the hint needs drawing by `screen` itself, and
   the lines in `app.js` that copy names to placeholders must go.
6. **Shared files changed:** `workspace.blood` (member), `package.lock` (`ui.web`), `ci.sh` (lint name, comment),
   `bin/dx` (`web`, `web-test`, `mutate --run`, `DX_WEB_PORT`), `tools/mutate.py` (`--run`), one row in
   `../README.md`, two commands in `CLAUDE.md`, and one test in `screen/screen_tests.blood`.
