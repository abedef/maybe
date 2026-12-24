# web

The same window as [`app`](../app/README.md), in a browser: `screen`, unchanged, compiled to WebAssembly on
Blood's `ui.web`. The ledger is in the page too. There is no server behind it, only a program that hands
out the files.

```sh
bin/dx web      # build, serve on 127.0.0.1:$DX_WEB_PORT (bin/dx status shows it), print the address
```

| Address | Shows |
|---|---|
| `/` | the ledger this browser has stored, or on a first visit a demo ledger |
| `/?start=empty` | the same, but a first visit starts with nothing |
| `/?rows=5000` | the demo ledger with 5,000 more transactions (at most 200,000); never stored |

To start over, run `localStorage.removeItem('maybe.ledger')` in the browser's console and reload.

| File | Holds |
|---|---|
| `page.blood` | `Page`: window, ledger, date. `react` is the one place a request meets the ledger |
| `kept.blood` | `Kept`, the `ledger.Ledger` layer of a page |
| `file.blood` | the ledger as JSON, and the checks on reading it back |
| `demo.blood` | the demo ledger |
| `exports.blood` | the C exports that JavaScript calls; each only unwraps the page |
| `page/` | the HTML page; `app.js` (date, storage, Enter, Ctrl+F); `strokes.js` (the chart) |
| `build.sh`, `tools/` | the build, a file server for this computer only, a stand-in linker |

## How it works

A `ui.web` module may import nothing, so it cannot ask for the time, storage or the network. The page's
JavaScript owns the loop, calls the exports, and hands those things in.

```
input -> step_surface -> screen.update -> react -> ledger.answer (Kept) -> screen.update -> frame
date  -> set_today                                    |
localStorage <- pack_ledger, read_ledger <------------+   after every frame that follows a change
localStorage -> begin_ledger                              at the start, and when another tab stored something
```

**Storage.** Blood cannot reach the browser's storage, but the page can: after a change the module writes
the whole ledger as text and `app.js` puts it in `localStorage`, in the same task that paints the change.
A reload brings it back. When storing fails, or what is stored cannot be read, a red line above the window
says that changes will be lost, and what was stored is left alone. The ledger stays in one browser profile
on one computer. Clearing site data deletes it, and there is no export.

- Reading checks everything a `Book` would have refused, because anyone can edit what a browser stores:
  ids, names, kinds, days, amounts, and that the balance fits on every day, not only the last.
- A change in one tab appears in the others. Two changes in two tabs within the moment that takes would
  leave only the later one.

**Building** needs a `wasm-ld` as new as Blood's LLVM (23). `build.sh` uses `BLOOD_WASM_LD`, or `wasm-ld`
from the path (`brew install lld`), or else `tools/wasm-ld-old.sh`, which gets by with an Android NDK's
older linker and Homebrew's `llvm`. All measurements here used that stand-in.

`build.sh` copies `ui.web`'s JavaScript from the package cache and adds three lines to it: a hook after
painting, and access to `send` and to the exports. It stops if they no longer apply. This, and
`page/strokes.js`, are tied to Blood 0.0.19.

## Differences from the desktop app

- The ledger is in the browser's storage, not in a SQLite file. The two do not share anything.
- Cmd+N opens a browser window, not the account form. Ctrl+F and Cmd+F focus the filter, so the
  browser's own search is not available (it could not see text on a canvas anyway).
- `ui.web` does not draw a chart's strokes, an empty field's hint, or dark text in a light window's
  fields, and does not pass on Enter. `page/` supplies all four.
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
- Enter submits only from a field. With the focus on "Money in" it presses that button again, as a
  browser does.
- Memory after loading was 7.8, 8.6 and 10.6 MB for 100, 5,000 and 20,000. First paint could not be
  measured again: this browser recorded no paint entry in that session.

| Transactions | First paint | WebAssembly memory after loading, and after a change | Adding one | Redraw |
|---|---|---|---|---|
| 100 | 204 ms | 7.8, 7.9 MB | 3.0 ms | 0.8 ms |
| 5,000 | 184 ms | 8.6, 9.4 MB | 3.9 ms | 0.9 ms |
| 20,000 | 228 ms | 10.9, 14.1 MB | 5.6 ms | 0.9 ms |

One run each, from this computer, while other builds were running; times include painting commands but not
the GPU. Storing 20,000 transactions took 5 ms to write out and 1 ms to store 1.8 MB.

**Long lists.** Memory stays low because the window lists 100 transactions at a time. Every "Show more"
costs (measured in the ledger of 20,000): 500 or 1,000 rows took 50 MB, 2,000 took 95 MB, 5,000 took 363 MB with 13 ms a redraw. WebAssembly never gives
memory back until the page is reloaded. A virtual list in `screen` would end this.

**Size.** `surface.wasm` is 1,075,900 bytes (394,231 with gzip, 295,259 with brotli). The scripts, styles and
shader are 164 KB, 45 KB with gzip. `tools/serve.py` compresses nothing.

## Tests

15 tests, run natively on both systems by `bin/dx test` and `bin/dx linux`. `page_tests.blood` drives a `Page` with
the same events and edits the JavaScript sends, and calls the exports themselves. `file_tests.blood` compares
`Kept` with `Ledger.Memory` on 120 generated sessions, reads every resulting ledger back, breaks a stored
ledger in 21 ways, and holds the demo ledger to figures recounted outside Blood.

Fault injection (`bin/dx mutate`, web tests only): 76 one-line faults over two rounds. The first tests caught 42 of 57; with the
tests added since, 75 are caught. The one left widens a check in `read_book` to more days than it needs, which changes nothing
but the time taken. Faults in `page/*.js` were not tried: no test would catch any.

The WebAssembly build is not part of `ci.sh`: the Linux image and CI have no `wasm-ld`, and a Mac needs
one installed. So no gate notices when the module stops linking, or when `page/*.js` breaks: the
JavaScript has no automated test at all, and was only used by hand.

## Unproven

- Any browser but the one above; phones; another computer (WebGPU usually needs HTTPS or localhost, and
  the Canvas 2D path was not tried here).
- `wasm-ld` from Homebrew, and building on Linux.
- Input methods, paste, undo and a real screen reader. Midnight passing with the page open (only `set_today` is
  tested).
- The usual limit on `localStorage` is about 5 million characters, some 55,000 transactions. The browser above
  allowed ten times that, so the usual limit was not met.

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
3. **Editing and deleting (`port-edit`).** `Kept` needs the four new operations, each one line. `File` must also
   store `last_account` and `last_transaction`, `read_book` must accept gaps in the ids, and `demo` must set
   both. Raise `VERSION` and keep reading version 1.
4. **`screen` should own the loop.** `react` repeats `carry_out` from `app/host.blood`. Moved to `screen` as
   `pub fn carry_out(mut s: State, today: ledger.Day, mut cmds: ui.Cmds<Msg>) needs { ledger.Ledger }`, both could call it.
5. **Names of fields.** `labelled` in `screen/view.blood` passes the hint as the field's label, so a screen reader
   says "YYYY-MM-DD" and not "Date". Pass `f.caption`; then the hint needs drawing by `screen` itself, and
   the lines in `app.js` that copy names to placeholders must go.
6. **Shared files changed:** `workspace.blood` (member), `package.lock` (`ui.web`), `ci.sh` (lint name, comment),
   `bin/dx` (`web`, `DX_WEB_PORT`), one row in `../README.md`. `CLAUDE.md` was left alone; its command list could gain:
   `bin/dx web` - build the app for the browser and serve it on this checkout's port.
