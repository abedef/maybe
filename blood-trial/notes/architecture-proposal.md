# Architecture proposal (draft, 2026-12-23)

Drafted by an architect agent from six hands-on spikes (code in `../spikes/`), then reviewed by a critic. **Read the critique first: it lists claims in the proposal the spikes do not support.** Nothing here is decided until it is copied into `../DECISIONS.md`.

## Critique

Read-only review; nothing was built or run. Spikes are under `/private/tmp/claude-501/s/372815572624/scratchpad/spikes/`.

## 1. Claims the spikes do not support

- **"as *api* did with the same window code"** and **"a worker and two channels kept the UI responsive"**. Both binaries used `Runner.open_headless` (`api/desktop/embedded.blood`, `remote.blood`): three labels and one button, pumped by a hand-written loop. *api* lists "a visible desktop window" as not tried. The only visible window that made requests (*ui-web* desktop) "blocks the window during a request". No spike clicked or typed in a live window.
- **`screen` shared by `Runner` and the web.** The shared package in *ui-web* ran on `ui.app.run`, which the proposal bans. The worker pattern used a different screen. The two were never combined.
- **"*server* ran HTTPS, login, a typed API…"** is true, but all state was in memory. The *api* server also used `Ledger.Memory`. No spike ran an HTTP server over SQLite, or used `sql.Db` from the worker pool or a forked job. `maybed`'s core composition is therefore unproven. *storage* also found that `sql.sqlite.Open` cannot be provided inside a closure.
- **"no lost or partial commits in 30 `kill -9` runs"**. That run used the default `synchronous=NORMAL`, one connection and plain inserts (`storage/ledger/lab_main.blood:143`). The proposed setup (FULL, triggers, readers, idle truncation, file-copy backup) was not crash-tested. "Under 1 ms a save" is a macOS median.
- **"`kv`, about ten times faster to load"** holds for bulk insert only. Opening was slower (164–209 ms against 73–130 ms) and a single commit took 6.3 ms against 0.5 ms.
- **"Arrow is no faster here"** holds for daily balances only. Monthly totals took 0.08 ms against 0.4–0.5 ms.
- **"Holding full rows lets `search`, `income` and `transfer` run"** and **"already quick"**. The 0.4 ms and 33 MiB figures are hand-written loops over the spike's own i64 struct. The ported packages use `decimal.Decimal` and were only benchmarked on small synthetic input, never on 200,000 rows loaded from SQLite.
- **"the desktop trusts only that CA, using the layer *tls-client* used"**. That layer ran under `http.Client.Reactor`. The generated client ran on `http.ClientFetch` in cleartext with no login, and the spike's login is cookie-only. `tls.cert_leaf_p256` issues one name per certificate.
- **"CI, which already runs Blood on x86-64 Ubuntu, builds the binary"**. CI runs check, lint and test only. No Blood executable has been linked on Linux. The proposal also misses that `bin/dx linux` and `blood-trial/Dockerfile` already give a pinned Linux toolchain on this Mac. The glibc 2.27 and x86-64-v3 requirements come from the skill file and are unverified.

I checked two claims that hold: `VACUUM INTO` is refused in bsqlite's own tests (so are `ATTACH` and `ANALYZE`), and 0.0.21 is out.

## 2. Against DECISIONS.md

- **§7, deferred not dropped.** "Stripe: None: nothing to bill" drops it. OAuth apps and API keys, impersonation, invite codes and the demo generator are missing from the greyed-out list.
- **§3.** M0 lands all eight in-flight packages, including the PostgreSQL materializers, and then reshapes or retires them. The owner wanted Rails parity continued only if nearly finished. Time-box M0 to what the benchmark needs.
- **§1, caution reintroduced.** The toolchain gate (CI, crash, TLS, images and benchmarks before any upgrade), `ratelimit` and hashed session ids are all caution the owner waived.
- **§6.** Every storage and report choice is the least adventurous one. *storage* recommended Arrow with Zstd for export (4.4 MB), which the proposal omits.

## 3. Choices most likely to be wrong

1. **Remote desktop over Blood TLS as the M2 shape.** Five links are untried together: Blood client to Blood TLS server, a certificate for a non-localhost name, login through the generated client, private-address fetch, and SSE in a window.
   - Experiment: in the `bin/dx linux` container, run *api*'s server over SQLite behind *server*'s TLS and login, then call it with `bin-client` trusting only that CA. About a day; it also settles the Linux link.
2. **Append-only entries with reversal pairs, a flipped sign and i64 `Amount`, all at once.** No calculator knows about reversals, the oracle fixtures use Rails' sign and `Decimal`, and only the triggers are proven.
   - Experiment: before freezing the schema, write three flows as SQL plus one property test: edit the amount of a transfer leg, revert an import, move a valuation's date. Compare with mutable rows plus a trigger-written audit table.
3. **Full rows in memory.**
   - Experiment: load *storage*'s 200,000-entry file into the real `balance` and `series` inputs. Time start-up, peak memory and the recompute after adding one entry.

## 4. Is M1 achievable?

Not as written. It bundles five new packages, incremental `books`, the M0 reshaping and a form UI. The only proof is a headless three-label window and a visible window with a fixed "Add" button.

Smallest change that makes it achievable:
- Start with a half-day check: `bin-embedded` with a visible `Runner` window, clicked and typed in by a person.
- Use `balance` as ported, behind an adapter, in one currency.
- Reload the ledger after each write, as *api*'s `store` did (0.2 ms on a near-empty file).
- Use plain text fields and a 90-day chart.
- Move `core`, `rates`, the sign flip and incremental updates to after M1.

## 5. Missing

- **The owner's Rails data.** The only route in is CSV at M4, which loses accounts, categories, valuations and trades. `store`, the one package that reads Rails' PostgreSQL, is retired at M0. Keep its read path for a one-off import, or read `Family::DataExporter`'s output. The benchmarks also need the "same ledger" loaded on both sides, and the demo generator that could do it is deferred.
- **Time zones.** No spike used the `time` package. The Linux host needs tzdata, which the host list omits. The plan does not say whose "today" applies when the Mac and server differ, which day market data uses (Rails uses New York), which zone the cron lines use, or what happens when a window stays open past midnight.
- **Backups.** The file copy is untested and there is no restore drill. The JSON-lines export has no importer. A nightly system `sqlite3 .backup` plus `integrity_check` would be an independent copy and would keep interop tested.
- **Certificates.** The spike's certificate lasts 365 days and there is no renewal. There is no `maybed set-password`.
- **Toolchain.** Three releases came out in two days with no back-compatibility, and no upgrade has been rehearsed. Try 0.0.19 to 0.0.21 on a branch now to learn the cost. *ui-web* patches package JavaScript.
- **Linux.** Sync cost, root-certificate loading and the link are all unrun. The server's CPU architecture is unknown; arm64 archives exist.
- **File locking.** Nothing stops `--file` mode and `maybed` opening the same file.
- **Long lists.** `VList` is untried, and *ui-web* used 310 MB at 5,000 rows without it.

---

# Proposal

Proposal, 2026-12-23, under [DECISIONS.md](DECISIONS.md). Spikes are cited by name in italics. All six ran on one busy Mac, so timings are rough. **No spike ran on Linux**; only the existing packages' tests have.

## 1. Shape

One server binary, `maybed`, runs on the Linux box and owns everything: one SQLite file, the whole ledger in memory, the reports, the scheduler and an HTTPS API. A native Mac app, `maybe`, is its client. Both are built around one Blood service, `ledger.Ledger`, which knows nothing of HTTP or SQL. So the desktop app can instead link the ledger in and open a local file, as *api* did with the same window code.

```
 Mac                                Linux server
+-------------------------+        +----------------------------------+
| maybe (window)          |        | maybed                           |
|  screen: State/Msg/draw | HTTPS  |  api -> ledger.Ledger            |
|  worker: typed client --+------->|           |                      |
|  or, with --file:       |  SSE   |         books: ledger in memory, |
|  books + db, no network |<-------+           calculators, reports   |
+-------------------------+        |           |                      |
 Browser (M7)                      |         db -> maybe.db (SQLite)  |
+-------------------------+        |  jobs: market data, backup       |
| web: screen as wasm   --+------->|  feeds --> Frankfurter, Yahoo    |
+-------------------------+        +----------------------------------+
```

Two processes never share a file: that is untested. **Runner-up:** desktop only, with no server. Switch if you only ever use one Mac.

## 2. User interface

**Native desktop first; web second, from the same package.** `screen` holds `State`, `Msg`, `update` and `draw`, and does no I/O. `update` queues typed jobs; the host performs them and returns replies as messages.

Proved:

- *ui-desktop*: a 1.6 MB binary using only system frameworks, 0% idle CPU, about 93 MB resident, and headless tests that click and type.
- *ui-web*: one UI package compiled for macOS and WebAssembly, and worked in Chrome (885 KB, 242 KB with brotli).
- *api*: a worker and two channels kept the UI responsive during a 400 ms request.

Use `ui.app.Runner`, not `ui.app.run`, which has no timers or background hook. Never call the network from `update`.

| Missing | Until it exists |
|---|---|
| Table widget | Our own, on `v.grid` and `ui.VList` (untried with long lists) |
| Date picker | A typed `YYYY-MM-DD` field |
| Chart widgets; 256 strokes per canvas, extras silently dropped | Our own `chart` module, thinned to 200 points |
| File dialog, file drop | A path field, then a small Objective-C shim |
| Services inside `draw` | Currency formats kept in `State`; `Money.format_with` is pure |
| Dark-mode detection, custom accent | A setting; our own button if the red grates |

The web client also needs `wasm-ld`, our own stroke renderer, and three lines inserted into `ui.web`'s JavaScript. Screen readers cannot see its transactions.

## 3. Storage

**One SQLite file through `sql.sqlite`**, the only source of truth. *storage* found no lost or partial commits in 30 `kill -9` runs, and Apple's `sqlite3` read the file. **Runner-up:** `kv`, about ten times faster to load and equally crash-safe, but every index, constraint and migration would be hand-written. Switch if `bsqlite` corrupts a file.

| Tables | Rule |
|---|---|
| `entries` (account, day, amount, currency, kind, payee, `reverses`, import), `trades` | Append-only, enforced by triggers |
| `labels` (category, merchant, notes, one-time, who set each), `entry_tags`, `transfers` | Editable; "who set it" replaces Rails' attribute locks |
| `accounts`, `categories`, `tags`, `merchants`, `rules`, `budgets`, `securities` | Editable |
| `rates`, `prices` | Fetched; can be refetched |
| `imports`, `sessions`, `job_runs` | Operational |

- **Corrections.** Editing an amount appends a reversal and a replacement in one transaction; deleting appends a reversal. `reverses` is unique. Lists and calculators skip the pair. Only the triggers are proven.
- **Valuations are entries too**, stating a balance rather than a flow. Balances therefore come from the calculators, not a plain sum, and are held in memory, not stored.
- **Amounts** are INTEGER ten-thousandths behind `core.Amount`, which refuses anything inexact, up to 922 trillion. Money in is positive. Ported packages use Rails' opposite sign, so `books` flips it in one tested function. Rates, prices and quantities are TEXT decimals, computed only in Blood.
- **Dates** are INTEGER days since 1970. "Today" uses the owner's configured time zone.
- **Durability:** `synchronous = FULL` (under 1 ms a save). Truncate the write-ahead log when idle; it reached 87 MB under steady reading.
- **Migrations:** `sql.migrate`, forward only. It refuses triggers, so those go in a separate, versioned setup step.
- **Backups:** `bsqlite` does not support `VACUUM INTO`. A nightly job holds the writer, truncates the log, copies the file, reopens the copy and checks its counts. Untested. A JSON-lines export is the second copy.

## 4. Reports

**In memory, in plain Blood.** `books` loads the ledger at start and updates it after each commit.

- *storage*, 200,000 entries, one year of daily balances: SQLite 44–55 ms, plain structs 0.4–0.5 ms, Arrow 0.41–0.48 ms. Structs took 33 MiB.
- The pure packages are already quick. Ten years of balances for one account takes 0.31 ms, ten years of holdings in ten securities 3.4 ms, and net worth of ten accounts over ten years 5.3 ms.

*storage* suggested SQL for lists and 24-byte facts for reports. Holding full rows instead lets `search`, `income` and `transfer` run without being rewritten as SQL. Unproven: updating after a write, and peak memory while loading (106 MiB for facts alone). **Runner-up:** the spike's split, whose queries exist. Switch if start-up passes one second or memory passes 500 MB on your data. Arrow is no faster here and has no group-by; Parquet cannot be written.

## 5. Server

*server* ran HTTPS, login, a typed API, a scheduled job, live events and clean shutdown in one 2.7 MB binary, using about 4 MB when idle.

- **API:** `@derive(http.Api)` over `ledger.Ledger`. Typed errors cost one forwarding line per route on each side (*api*). Live updates use server-sent events, untried inside the desktop app.
- **Login:** one user, Argon2id on the worker pool. Sessions are random ids, stored hashed. (The spike's JWT logout did not survive a restart.) Add `ratelimit`. Memory rises to about 70 MB after the first login.
- **TLS:** Blood's own, 1.3 only. `maybed init` creates a private CA and certificate; the desktop trusts only that CA, using the layer *tls-client* used in its tests. A Blood client against a Blood TLS server, and certificates for names other than `localhost`, are untried.
- **Work:** a forked loop driven by `schedule`, recording runs in `job_runs` so missed ones catch up. Imports run on the worker pool, because a slow handler blocks everyone.
- **Configuration:** defaults, then `/etc/maybe/maybed.toml`, then `MAYBED_*` variables.
- **Deployment:** the Mac cannot link for Linux, so CI, which already runs Blood on x86-64 Ubuntu, builds the binary. The host needs glibc 2.27+, an x86-64-v3 CPU, CA certificates, a systemd unit and `/var/lib/maybe`.

**Runner-up:** Caddy in front with `tls = false`. Switch if certificates become a nuisance.

## 6. Outbound integrations

`feeds` keeps the *tls-client* seams: `Web` (one GET, with live, record, replay and memory layers) and `MarketData` above it. It implements the provider services that `market` declares. A daily job fetches, `market` fills gaps, `db` saves; screens read only saved values. Rates come from Frankfurter v2. Prices come from Yahoo, which is unofficial and the weakest link; the runner-up is a free-key provider.

| Deferred | Seam |
|---|---|
| Plaid | Another source of the import plans `csvimport` produces; `balance.reverse` is kept for linked accounts. Webhooks need ES256, which `jwt` lacks |
| AI chat, auto-categorising | A client of `ledger.Ledger`; suggestions become `labels` set by "ai" |
| Stripe | None: nothing to bill in a single-user app |

Show them greyed out in Settings. Before building one, check that the vendor offers TLS 1.3.

## 7. Packages

| Package | Fate |
|---|---|
| `money`, `series`, `csvimport` | Keep their structure; fixes below |
| `balance`, `holding`, `transfer` | Reshaped onto `core` and `rates`; any family scoping removed |
| `anchor`, `income`, `sheet`, `budget`, `rules`, `search`, `market` (in flight) | Merge as they are, then the same reshaping |
| `store` (PostgreSQL), including its in-flight materializers | Merge, tag, retire. The order of work in `sync_account` moves to `books` |
| **New:** `core` | `Day`, `Calendar` with a time zone, `Amount`, rounding, account and transaction kinds |
| **New:** `rates` | One service replacing five lookups. A missing rate is reported, never assumed |
| **New:** `ledger`, `books`, `db` | The seam; its implementation; SQLite |
| **New:** `api`, `feeds`, `screen` | Routes and client; outbound HTTP; shared UI |
| **New:** `maybed`, `desktop`, `web` | Thin entry points |

**Rails bugs to stop reproducing:**

- *Rates:* a missing rate counts as 1; past holdings use today's rate; sheet and chart pick different days' rates; `market` stores 0 at a window's start and fills late gaps with the first day's value.
- *Money and trends:* currencies added unconverted; `1000 - Money(300)` is -700; wrong percentage sign from a negative base; `+∞` on a fall.
- *Balances:* foreign opening anchors unconverted; reverse opening-day flows without an adjustment; trades on loans treated two ways; an opening anchor that cannot move later.
- *Holdings:* unweighted average cost; weight 1 on a zero balance; reverse losing today's trades or trusting a stale snapshot.
- *Transfers:* auto-match takes the kind from the wrong account and overwrites `one_time`; a twice-rejected transaction cannot be deleted.
- *Import:* Mint `1,234.56` read as 1; `(45.99)` made positive; stray cells filling unmapped fields; text after dates ignored; non-numeric quantities read as 0; `eur` kept in lower case.
- *Reports:* statistics include disabled accounts; the budget donut counts subcategories twice; category medians omit them; monthly charts drift to the 28th; search double-counts entries with two chosen tags and rounds totals to whole units.
- *Ties:* always by day, then entry id.

`rules` has no findings list yet.

## 8. Testing

1. **Rails fixtures stay as a regression net.** Each deliberate difference is marked in the fixture, as DECISIONS.md requires. Any other difference fails.
2. **Properties become the main check**, using `verify`: a reversal restores every report; updating in memory equals reloading from disk; assets minus liabilities equals the end of the net-worth chart; category totals equal the period total; import then export loses nothing.
3. **Hand-worked examples** for every corrected bug.
4. **UI:** headless click-and-type tests, plus off-screen PNGs for review.
5. **End to end:** start `maybed` on a temporary file, drive it through the generated client over TLS, `kill -9`, restart, compare. It runs on Linux in CI. *storage*'s crash script and *tls-client*'s certificate checks join it.

## 9. Benchmarks against Rails

Run both in Linux containers on one idle machine, with the same ledger, optimised builds and Rails in production mode.

| Measure | When | How to keep it fair |
|---|---|---|
| Calculators | M0 | Same oracle ledgers; time Rails with records preloaded and again including its queries |
| Materializing a ledger | M0 | Rails against the retiring `store`, both on PostgreSQL; run before retiring it |
| Report queries | M3 | Rails uncached and cached, against `books` |
| Cold start, memory | M2 | `maybed` against Puma, Sidekiq, Redis and PostgreSQL together |
| CSV import | M4 | Same file, to queryable result |
| Lines of code | Each milestone | Finished features only, tests separate |

So far Blood is longer: the six pure packages take 4,872 lines for about 2,700 of Ruby, comments included. Any saving must come from views, JavaScript and infrastructure.

## 10. Milestones

| | Delivers | You can run | In-flight packages |
|---|---|---|---|
| **M0** Consolidation | Batch 3 merged; `core`, `rates`; the *server* spike and TLS checks on Linux | `./ci.sh`; the spike server on your box; first benchmarks | All eight land; materializers benchmarked, then retired |
| **M1** Walking skeleton | `ledger`, `books`, `db`, `screen`, `desktop` | One Mac binary with a local file: create an account, add transactions, see balances and a chart, quit, reopen | `anchor`, `sheet` |
| **M2** Server | `api`, `maybed`, login, TLS, backups | The same window against your Linux server | None |
| **M3** Everyday use | Categories, tags, edits, transfers, search, income statement | Replace a month of real bookkeeping | `income`, `search` |
| **M4** Data in | CSV import, rules, export | Load your bank's history | `rules` |
| **M5** Investments | Trades, holdings, daily rates and prices | A portfolio valued overnight | `market` |
| **M6** Budgets | Monthly budgets and donut | This month's budget | `budget` |
| **M7** Web | `web`, static files, compression | The app in a browser | None |

M7 can move earlier. The deferred integrations follow it.

## 11. Risks and fallbacks

| If this fails | Fall back to |
|---|---|
| `ui` on the desktop | The web client, moved up to M2 |
| `ui.web` | Desktop only; then a small TypeScript client on the same API, which breaks the Blood-only preference |
| `sql.sqlite` | The same queries on PostgreSQL: *storage* ran them there unchanged, with different table definitions |
| Blood on Linux | Desktop with a local file, copied to the server as a backup |
| Blood TLS | Caddy (proxy untested), or plain HTTP inside a VPN |
| Yahoo prices | A keyed provider, or prices typed by hand |

Also open: power loss was never tested, only killed processes. Blood's network code is IPv4 only.

**Toolchain.** Stay on 0.0.19 through M1; 0.0.21 is already out. After that, upgrade only between milestones, on a branch, to one named version. Merge when CI, the crash and TLS scripts, the UI images and the benchmarks all pass. Upgrade early only for a bug that blocks us.

---

# Spike reports

## ui-desktop

**Recommendation.** Use it for the Mac desktop app, within these limits. The core loop is good: state, messages, one update function and one draw function, a 1.6 MB binary with no bundled dependencies, no idle CPU, and tests that click and type without a window.

Architecture:
- Keep `State`, `Msg`, `update` and `draw` in a library package with no window access. Have one thin entry package whose `main` provides the window and host services, because only the manifest's entry `main` may provide `ui.WindowHost`.
- Start with `ui.app.Runner`, not `ui.app.run`. `run` always opens a dark window and has no timers or file-descriptor wakes; `Runner` has a per-window theme, minimum size, timers and `Shell.fd`, for a few more lines.
- The desktop app runs on the owner's Mac, not on the Linux server. A server-hosted ledger therefore needs a client/server split: a headless Blood server binary on Linux with the storage and an API, and this app as its client. Spike background network calls next (worker plus `Shell.fd`), since the toolkit has no async command and a blocking call in `update` would freeze the window.

Plan to build ourselves: a table over `grid` and `VList`, a date picker, a small chart package (axes, area fill, downsampling to stay under 256 strokes per canvas), and our own themed buttons if the kit's fixed red accent is unwanted. For CSV import, start with a typed path or a small Objective-C file-panel shim, because there is no file dialog and file drop is not implemented.

Linux build of the same code: the source is meant to support it and code generation from this Mac worked, but nothing was linked or run. Build it on Linux. The `ui` package's notes ask there for: libwayland-dev, libfreetype-dev, libharfbuzz-dev, libfontconfig-dev, libxkbcommon-dev, libxcb1-dev; wgpu-native v29 in /usr/local/{include/webgpu,lib}; and a Vulkan driver (mesa-vulkan-drivers gives a software one). The Blood skill says Clang 16+, but the package's Linux host is C23 with `#embed`, which as far as I know needs Clang 19 or newer, and its own test uses clang-23. Linux accessibility is off by default. Without those headers the package is designed to fall back to stubs that cannot open a window. Cross-linking from the Mac would need an ELF linker (ld.lld) and a Linux sysroot containing those libraries.

**Ran.**
- Native binary: `cd ledger && blood build -o ledger-app` printed `ok: built ledger.main -> ledger-app`. `file` says Mach-O 64-bit executable arm64. `otool -L` lists only system frameworks (AppKit, Metal, CoreText and others) plus libSystem and libobjc, so nothing needs installing or bundling.
- Headless tests: `blood test` gave `picked=11 ... passed=11 failed=0`, and `blood test --release` also passed 11. They use `ui.Window.headless(.Dark)`, `ui.Scene` and `ui.OutlineText`. They cover: the first frame (5 accounts, 20 rows, 92 chart strokes); right-aligned balances ending at the same x; clicking an account; typing `nEt` plus Backspace in the filter; the empty result text; the Add button changing the list, heading and sidebar; Cmd+N and Cmd+F; the theme switch changing state; wheel scrolling; and the screen-reader text for an account row and the chart. I used `ui.Window.headless`, not `ui.FakeShell` (the ui package's own tests use both).
- The window opens and stays up: I started `./ledger-app`. A small CoreGraphics helper (winid.swift) saw its 1000x720 window on screen, and `pgrep -x ledger-app` still found it 4 s later. It was idle at 0.0% CPU for a further 10 s, then I killed it by pid. Nothing was left running.
- Real pixels without screen capture: `./ledger-app --shoot DIR` renders through the toolkit's Metal renderer off-screen and wrote dark.png and light.png (2000x1440). I looked at both: layout, chart, right-aligned figures, filter and both themes are correct. This is the same `draw` function, but not a photo of the on-screen window.
- `ui.app.Runner` variant (`probe/`): a window whose theme is declared from state, a file saved with std.sys.write_text inside the update closure, and a 1 s repeating timer. state.txt read `light=true`, then `light=false` a second later. So updates can do file I/O and timers can send messages. I did not look at the title bar changing colour.
- Mixing host services with the window works in the manifest's entry `main`: `provide { std.sys.Host, ui.WindowHost } { ... }`, the two nested, and `needs { std.sys.Fs }` with an inner `provide { ui.WindowHost }` all built.
- Linux code generation from this Mac works up to linking: `blood build --emit ir --target x86_64-unknown-linux-gnu` produced LLVM IR shards with the triple x86_64-unknown-linux-gnu for the whole app. No Linux executable was produced (see what_failed).
- How the UI is expressed. State is a plain struct, `Msg` is an enum, `update(mut State, move Msg, mut Cmds)` is the only place that changes state, and `draw(State, mut View)` declares the whole window each frame. Layout: `v.row/col/stack/grid/scroll` blocks with a `ui.Box` (w/h are Fixed, Fill or Hug; gap, align, justify, pad, min/max). Styling: `ui.Style.plain().with_bg(..).with_radius(..)` interned per frame with `v.style`; hover and pressed colours are style fields. Input: `v.field(key, label, value, spec) { move text => Msg }`, `v.on_click(msg)` on any row, `v.key(key, mods, msg)` for shortcuts. Charts: strokes, beziers, arcs and triangles on `v.canvas`. Themes: `ui.Theme.dark()/light()` palettes chosen in `draw`.
- What `ui.kit` offers (read from its signatures; I used only button, switch, divider and section_heading): button, icon button, checkbox, radio, switch, slider, select, segments, tabs, menu with typeahead state, popover, dialog, drawer, accordion, toast queue, tooltip, badge, kbd, avatar, card, callout, empty state, skeleton, progress, meter, spinner, rolling number. Outside the kit: `v.list` + `ui.VList` virtual lists, multiline editor, icons (SF Symbols), images, springs and transitions, clipboard, IME, multi-window, global hotkeys.
- Accessibility: the toolkit builds a tree with roles, labels, values and flags, bridged to NSAccessibility on macOS. My test read `button, Checking $9,860.10, selected`. I did not run VoiceOver itself.

**Failed.**
- Screen capture is not permitted for this process. `screencapture -x -o -l <window id>` failed with `could not create image from window`, and `screencapture -x -R460,113,1000,720` with `could not create image from rect`. This looks like a missing Screen Recording permission. I skipped it as told and used the toolkit's own off-screen PNG instead.
- Linux executable from this Mac, both x86_64- and aarch64-unknown-linux-gnu: `error: native link failed for ledger.main` / `refused external package `ui` (.../linux/shell_linux.c): clang failed without a verifiable depfile; compiler diagnostics withheld to prevent leaking files outside the package root: errno 1`. Running clang on that file by hand shows the cause: `fatal error: 'string.h' file not found`, so there is no Linux sysroot.
- Even a hello-world does not link for Linux here: the Mac linker says `ld: unknown options: --hash-style=gnu --eh-frame-hdr -dynamic-linker --gc-sections ...`. An ELF linker is missing (no ld.lld, lld or zig on PATH; Homebrew llvm@23 has clang but no lld). The musl target says: `missing musl CRT or static libc for x86_64-unknown-linux-musl: install musl-dev (Debian/Ubuntu) or set BLOOD_MUSL_SYSROOT ...`. The compiler binary contains the names BLOOD_LD and BLOOD_SYSROOT, which are probably the settings for a cross build; I found no docs for them and did not try them.
- Only the `main` named by `entry:` in package.blood may provide the window. A second `main` (ledger.shot.main) was refused: `service_wiring: cannot provide `ui.WindowHost`: package does not declare capabilities `.Ffi`, `.Unsafe``. Listing it in `needs` instead passed `blood check` in that second main but failed `blood build` with `[solve] unsupported generics`; in the entry main it was refused with the same service_wiring error. Fix: one entry main that branches on its arguments.
- `v.describe` on a canvas is silently ignored: canvas nodes are not in the accessibility tree, so `a11y.speak` returned an empty string. Describing the row around the canvas works.
- `Window.screenshot` returned false after stepping the scene until I added `window.present_offscreen(mut scene, kind, false)`.
- Small language surprises, all found by the checker: a line starting with `.new(...)` continues the previous line (`x is not bound`); `std.time.DateTime` takes `date` and `time: TimeOfDay`, not hour/minute/second; an unneeded `move` on a read parameter is refused; `b.iter { }` does not exist in benchmarks, use `while b.step()`.
- `blood lint` in this project also lints the fetched packages, so its output is mostly findings in `ui` itself. My own code had 2 advice-level findings (single-use style bindings), left as they are.

**Not tried.**
- Clicking or typing in the live window: interaction is proven only headlessly.
- Kit dialogs, menus, select and tabs in this app, or a real add-transaction form. The Add button inserts a fixed sample row.
- `v.list` + `ui.VList` with thousands of rows. The list here is a plain `v.scroll` with at most 20 rows.
- Network calls from the UI. `ui.Effect` has no async or task variant (only Send, After, Focus, Animate, Quit, Fullscreen, Authority). The likely route is a worker thread or socket plus `Shell.fd` wakes on `ui.app.Runner`; untested.
- The project's own `money`, `balance` and `series` packages. The spike uses i64 cents and its own formatter. `money.format` needs a `Currencies` service, and `ui guide` says draw/update callback types cannot declare `needs`, so either use inline closures or keep formatted text in state.
- Building or running on a real Linux machine, the web target (`ui.web`), iOS, VoiceOver, a signed or notarised .app bundle, and an app icon.
- Missing or limited for a finance app, from reading the source, not from trying: no table widget (sortable or resizable columns); no date picker or calendar (no match in the package); no chart widgets, and the canvas has no text call, so axis labels are separate text nodes; no native open/save file panel on macOS (no NSOpenPanel/NSSavePanel), which matters for CSV import; file drop is only a reserved capability; no printing; the macOS menu bar is a fixed App/Edit/View/Window set with no API found to add items; no detection of the system dark/light setting; kit widgets accept only `.Dark` or `.Light`, so their red accent cannot be changed without writing your own widgets.
- Canvas limits, from the docs: 256 strokes and 128 triangles per canvas, with extras dropped. A 90-day line fits (89 strokes); a year of daily points does not without downsampling or several canvases, and a filled area under 90 points needs `View.tris`.

**Numbers.**
- Code size (`wc -l`, comments and blanks included): view.blood 137 lines for the entire UI, model.blood 149 (state, messages, update, money text, sample data), main.blood 33 (window plus the PNG mode), ledger_tests.blood 157.
- Binary: 1,570,119 bytes (1.57 MB) from a default `blood build`, by `stat`; 1,553,479 bytes before the PNG mode was added.
- Startup, from process start to window visible on screen, polled every 2 ms with CGWindowList (includes the helper's own start): 231-342 ms in a first run of 5; 349-611 ms, median about 430 ms, in a later run of 10. The machine was heavily loaded by other work (load average 67-87), so treat these as upper bounds.
- Memory of the open window: 92.7-92.9 MB RSS (`ps`), 47 MB physical footprint (`footprint`).
- Idle CPU: 0.0%, with CPU time unchanged at 0.23 s over 10 s (`ps`), so it does not redraw when nothing changes.
- One full frame (draw, layout, encode; no GPU, fixed-width test text): median 85 microseconds, p95 92 microseconds, 5.4 MiB peak RSS (`blood bench`).
- First full build: 16.9 s wall, 750 MB peak RSS (`/usr/bin/time -l`). An early `blood check` took 8.3 s, and a test run after an edit 7.9 s (`time`).
- The project's .blood store and package cache is 297 MB on disk (`du -sh`).

**Sample.**

```blood
pub fn draw(s: State, mut v: ui.View<Msg>) {
    let theme: ui.tokens.Theme = if s.light { .Light } else { .Dark }
    let t = palette(s.light)
    let page = v.style(ui.Style.plain().with_bg(t.bg))
    v.row("root", ui.Box { h: .Fill, style: page }) { mut v =>
        v.key(.Char { ch: 'n' }, ui.Mods { cmd: true }, .Add)
        v.key(.Char { ch: 'f' }, ui.Mods { cmd: true }, .Find)
        sidebar(s, theme, mut v)
        ui.kit.divider_v(mut v, "edge", theme)
        v.col("main", ui.Box { h: .Fill, gap: 14.0, pad: ui.Insets.all(PAD) }) { mut v =>
            heading(s.account(), t, mut v)
            chart(s, t, mut v)
            v.row("tools", ui.Box { gap: 10.0, align: .Center }) { mut v =>
                let box = v.style(ui.Style.plain().with_bg(t.surface).with_border(1.0, t.border).with_radius(6.0).with_color(t.text))
                v.field("filter", "Filter transactions", s.filter, ui.FieldSpec { style: box }) { move text => .Filter { text: move text } }
                ui.kit.button(mut v, "add", "Add transaction", ui.kit.ButtonStyle { kind: .Primary }, theme, .Add)
            }
            transactions(s, theme, mut v)
        }
    }
}

// from chart(), after `days`, `low`, `high`, `w`, `h` and the styles are computed:
    v.row("chart", ui.Box {}) { mut v =>
        // On the row: a canvas is not in the accessibility tree, and describing one is ignored.
        v.describe(0, "Balance over 90 days, from ${money(days[0])} to ${money(days[days.len() - 1])}")
        v.canvas_static("balance", ui.Size { w, h }) { mut c =>
            for g in 0u64..3 {
                let y = 8.0 + (h - 16.0) * g.to_f32() / 2.0
                c.line(.new(0.0, y), .new(w, y), rule)
            }
            for i in 1..days.len() { c.line(point(days, i - 1, low, high, w, h), point(days, i, low, high, w, h), line) }
        }
        v.col("axis", ui.Box { w: .Fixed(AXIS), h: .Fixed(h), justify: .SpaceBetween }) { mut v =>
            v.text_box("high", money(high), .Fill, .Hug, label)
            v.text_box("mid", money((high + low) / 2), .Fill, .Hug, label)
            v.text_box("low", money(low), .Fill, .Hug, label)
        }
    }
```

## ui-web

**Recommendation.** Use it as the second client, with limits; keep the native desktop app first.

1. Put all UI in one package holding `State`, `Msg`, `draw` and `update`, with no I/O. That package is shared unchanged. The entry points differ in who runs the loop: on the desktop `ui.app.run(title, w, h, state, draw, on)` owns the window and event loop, while on the web the page's JavaScript owns the loop and calls about 16 exported Blood functions around `ui.web.Surface`. `on` also has a slightly different shape on the web (commands passed in and returned by value), which a four-line adapter covers.
2. Make `update` queue requests as data and receive answers as a message. The web needs this because wasm cannot make HTTP calls here, and the desktop host can carry out the same queue. A typed API client can sit behind it later.
3. One Blood `http` binary can serve the JSON API and the web client on the Linux server. Add compression for the wasm file.
4. Before relying on the web client: use a virtual list for transactions, keep each chart canvas under 256 strokes, and own a small stroke renderer in JavaScript (extend mine for arcs if you want donut charts).
5. Expect weak accessibility in the browser: controls only, with no transaction or balance text exposed. That comes from `ui.web`, so app code can only partly fix it.
6. Run `brew install lld` (the compiler's own suggestion) on the build machine for release wasm builds. Pin the Blood version, because the build inserts three lines into the package's JavaScript.

**Ran.**
- Shared code: `ledger_ui.draw` and `ledger_ui.update` (one package, 247 lines without tests) compile unchanged for the browser (`ui.web.Surface.step_with`) and for macOS (`ui.app.run`). `blood check` on the four-package workspace gives `ok: check`.
- Release wasm: `BLOOD_WASM_LD=$PWD/tools/wasm-ld-old.sh blood build web --target wasm32-unknown-unknown --emit cdylib -o site/surface.wasm` -> `ok: built web -> site/surface.wasm`. This needed my linker wrapper, see what_failed. Node lists zero imports, plus the exports open_surface, step_surface, edit_surface, close_surface, 12 read_surface_* and my take_call and deliver_reply.
- Dev wasm: the same command with `--dev` links directly with the Android NDK's wasm-ld (LLD 19) and no wrapper. I only checked that it builds; I did not load it in a browser.
- Server: `./bin/server site 8137` (Blood `http` package). curl showed / 200 text/html, /surface.wasm 200 application/wasm 885164 bytes, /host.js 200 text/javascript, /api/ledger 200 application/json, /nope.js 404. lsof showed it bound to 127.0.0.1 only.
- Browser: `node tools/drive.mjs` drives the installed Google Chrome 159 headless. The accounts list, transaction list, filter field, button and line chart all render. No page error or exception was reported. Screenshots are in shots/webgpu-*.png and shots/canvas2d-*.png; I viewed webgpu-3-filtered.png and canvas2d-4-savings.png.
- Interaction in Chrome: clicking 'Add coffee' sent a POST through page `fetch`, and the balance went from $21,189.81 to $21,185.06 (the server later listed the added rows). Typing 'coffee' filtered the list. Clicking Savings switched account. Tab moved focus from the account row to the filter field.
- Renderer choice: with a GPU adapter the package's WebGPU path was used (inferred: the fallback warning did not appear). With `--no-gpu` it logged `Using Canvas 2D: No WebGPU adapter` and the app worked the same.
- Desktop: `./bin/desktop` opened an on-screen 1000x720 window (read from the macOS window list, not looked at) and requested GET /api/ledger from port 8137 (seen in a stand-in Python server's log).
- Tests: `blood test` -> picked=6 passed=6 failed=0. One of them drives the wasm export functions natively, so the bridge can be tested without a browser.

**Failed.**
- wasm-ld is not on PATH, and Homebrew's llvm 23 does not include it. Exact error: `error: native link failed for web -> site/surface.wasm / link site/.b2-link-.../surface.wasm: could not start wasm-ld / hint: `wasm-ld` (`wasm-ld`) was not found. Install lld via `brew install lld`, or set `BLOOD_WASM_LD=/path/to/wasm-ld`.` I installed nothing.
- The wasm-ld already on this Mac (Android NDK 28, LLD 19.0.1) cannot link a release build: `wasm-ld: error: Unknown attribute kind (105) (Producer: 'LLVM23.1.6' Reader: 'LLVM 19.0.1')`. `--release --lto off` is refused: `WebAssembly release builds always use ThinLTO (--lto thin) and do not support --lto off`. Workaround: tools/wasm-ld-old.sh merges and optimises the bitcode with Homebrew LLVM 23's llvm-link, opt and llc, then gives the old linker one plain object. `brew install lld` should make it unnecessary.
- Canvas drawing does not appear with the stock `ui.web` JavaScript. The frame carries strokes, but js/render.js never reads them (0 matches for 'strokes'); by reading, it paints only boxes and text, so icons, images and triangles would be missing too. I added page/strokes.js (34 lines, Canvas 2D). It handles straight lines and curves, not arcs, dashes, tapered tails or clipping.
- `ui.web` modules may import nothing: js/window.js throws `Unexpected imports`. So wasm cannot call fetch itself. I bridged it: `update` queues a `Call` in the state, the page takes it with `take_call`, runs `fetch`, and returns the answer with `deliver_reply`.
- host.js offers no hook to wake the app after a fetch, no paint hook, and no access to the wasm exports. build.sh adds three one-line insertions to copies of host.js and window.js, and stops if they no longer apply.
- ui.web's render.js loads `ui.wgsl`, which the package does not ship. The file is `ui`'s linux/shaders.wgsl.inc; build.sh copies and renames it. There is also no example HTML page and no example of the Blood exports in the package; I worked the exports out from js/window.js.
- Accessibility is thin. Chrome's accessibility tree contained only the page title, the filter field and the Add button by name. The two account rows exist as HTML buttons but have no name (`View.describe` text arrives as aria-description). Transactions, headings, totals and the chart are not exposed at all.
- Long charts lose data silently: one canvas keeps at most 256 strokes (`CTX_STROKES`). My benchmark with 1,000 and 5,000 points drew 256, including the 3 grid lines. Split the chart over several canvases or thin the points.
- Blood refusals I hit: a closure passed to `std.hot.with_box_mut` cannot change the caller's locals (`rejected block_expand: a block that changes the caller's locals is blocked from expanding by the callee's callback escape ceiling`), fixed with box_take/box_put; and a test named "money" clashes with `fn money` (`duplicate_definition`).
- Chrome's one-shot `--screenshot --virtual-time-budget=5000` produced a 4 KB image that I took to be blank and did not open; driving Chrome over its debugging protocol with real time worked.

**Not tried.**
- ThinLTO release linking with a matching wasm-ld 23; size and speed may differ from the wrapper's output.
- Linux, for both the server and the browser client; Safari, Firefox and mobile browsers.
- Opening the page from another machine. Browsers normally offer WebGPU only on HTTPS or localhost, so plain HTTP on a LAN should fall back to Canvas 2D; that is general knowledge, not tested.
- IME input, paste, undo and multi-line editing in the browser. By reading: single-line fields are real HTML inputs laid over the canvas, and the multi-line editor is left out of that layer.
- A real screen reader.
- How the app reports a failed or offline fetch in the browser (the code path exists and the status-500 case is unit tested).
- Virtual lists (`v.list` / `ui.VList`), login, live updates (SSE or WebSocket) and asynchronous HTTP on the desktop. The desktop client blocks the window during a request.
- Text measurement against real browser fonts. ui.web lays text out with built-in approximate metrics (`ui.OutlineText`), so tightly fitted text could be off; nothing looked wrong in the two screenshots I viewed.

**Numbers.**
- surface.wasm release: 885,164 bytes; 319,520 with gzip -9; 242,020 with brotli -q 11. Dev build: 1,722,596 bytes. The server sends it uncompressed.
- JavaScript and HTML: 32,991 bytes when concatenated and gzipped, plus the 34 KB shader file uncompressed.
- Page load on loopback in headless Chrome: ready after 83 ms and 69 ms (WebGPU, two runs) and 58 ms (Canvas 2D), measured with performance.mark from navigation start.
- In node 24: compile 1.1 ms (V8 compiles lazily), instantiate and open 4.2 ms.
- Blood-side frame cost in node, excluding browser painting (tools/bench.mjs, single run): hover frame 0.04 to 0.08 ms. Full redraw: 0.6 ms at 60 and 200 rows, 2.7 ms at 1,000, 14.8 ms at 5,000.
- Wasm memory in the same benchmark, one process with rows increasing: 7.2 MB at 60 rows, 12.4 MB at 200, 78.8 MB at 1,000, 309.9 MB at 5,000. The list declares every row, so it needs a virtual list well before 1,000 rows.
- Native binaries: server 823,587 bytes, desktop 2,862,068 bytes.
- Build wall time: about 49 s for the first release wasm build through the wrapper; 2 min 24 s for all three targets with build.sh, on a machine shared with other agents.
- Platform-specific code without tests or manifests: web exports 163 lines plus 118 lines of page files; desktop 28 lines.

**Sample.**

```blood
pub fn draw(s: State, mut v: ui.View<Msg>) {
    let t = ui.Theme.dark()
    v.row("root", ui.Box { h: .Fill, style: v.style(ui.Style.plain().with_bg(t.bg)) }) { mut v =>
        accounts(s, t, mut v)
        v.col("main", ui.Box { h: .Fill, gap: 14.0, pad: ui.Insets.all(PAD) }) { mut v =>
            if s.selected < s.accounts.len() {
                heading(s.accounts[s.selected], t, mut v)
                chart(s.accounts[s.selected], t, mut v)
            }
            v.row("tools", ui.Box { gap: 10.0, align: .Center }) { mut v =>
                let box = v.style(ui.Style.plain().with_bg(t.surface).with_border(1.0, t.border).with_radius(6.0).with_color(t.text))
                v.field("filter", "Filter transactions", s.filter, ui.FieldSpec { style: box }) { move text => .Filter { text: move text } }
                ui.kit.button(mut v, "add", "Add coffee", ui.kit.ButtonStyle { kind: .Primary }, .Dark, .Add)
            }
            if !s.notice.is_empty() { v.text("notice", s.notice, v.style(ui.Style.plain().with_color(t.muted))) }
            transactions(s, t, mut v)
        }
    }
}

pub fn update(mut s: State, move msg: Msg, mut _cmds: ui.Cmds<Msg>) {
    match move msg {
        .Select { index } => { s.selected = index }
        .Filter { text } => { s.filter = move text }
        .Reload => s.outbox.push(load_call())
        .Add => {
            if s.selected < s.accounts.len() {
                let new = NewTransaction { account_id: s.accounts[s.selected].id, name: "Coffee", cents: -475 }
                s.outbox.push(Call { method: "POST", path: "/api/transactions", body: std.json.encode(new) })
            }
        }
        .Reply { status, body } => receive(mut s, status, body)
    }
}

@export("step_surface")
pub fn step_surface(page: u64, now_ns: u64, kind: u32, mods: u32, a: i32, b: i32, mut header: [u32]) -> u32 {
    let p = std.hot.box_take<Page>(page)
    let h = p.surface.step_with(mut p.state, now_ns, kind, mods, a, b, ledger_ui.draw, on)
    std.hot.box_put(page, move p)
    ui.web.write_header(h, mut header)
}
```

## storage

**Recommendation.** Use one SQLite file through `sql` + `sql.sqlite` as the only source of truth, and compute reports in Blood from a small in-memory table of numbers loaded from it at start.

**Storage**
- STRICT tables. Amounts are INTEGER counts of 1/10,000 behind an `Amount` type that refuses anything inexact or out of range. Dates are INTEGER day numbers. Exchange rates, prices and quantities are TEXT decimals: computed in Blood, never summed or sorted in SQL.
- Two covering indexes: (account_id, day, id, amount) and (day, kind, category_id, amount). Append-only triggers on entries.
- Set `synchronous = FULL`: a single save still took under 1 ms at the median here, and the default can lose recent commits on power failure.
- Open with `readers: N` for concurrent reads, and run `wal_checkpoint_mode(.Truncate)` when idle, or the log file grows without limit under steady reading.
- Create triggers and FTS5 in a separate step with its own version check, because `sql.migrate` refuses them.

**Reports**
- Start with plain SQL for history and monthly totals (about 2 and 9 ms on 200,000 entries).
- Use the `Fact` table (24 bytes an entry, about 60 to 75 ms to load, both reports typically under 1 ms) for daily balances, net worth and anything a UI redraws. It must be updated after each write; that part is not built.
- Search: LIKE at about 40 ms is enough at this size. FTS5 is about 10 times faster to query but made the import 2 to 3 times slower, so add it only if search feels slow.

**Why not the others**
- kv is about 10 times faster to load and read and passed the same crash tests, but every index, constraint, migration and ad hoc query is hand-written, and one handle owns the store. It is the fun alternative, not needed for speed at this size.
- Arrow is fast, but offers no grouping, and hand loops over plain structs came close to it. Keep it for exporting data to other tools (4.4 MB compressed).
- Parquet cannot be written from Blood.

**PostgreSQL** stays possible: the same query functions ran there unchanged, only the table definitions differ. That holds as long as queries avoid strftime and FTS5 and cast sums to BIGINT.

Caveats: pre-alpha packages, timings from a heavily loaded Mac, and no power-loss or Linux test yet.

**Ran.**
- `cd ledger && BLOOD_NO_VERDICT_CACHE=1 blood test` -> `passed=16 failed=0 refused=0` (LEDGER_PG_URL set). `blood check` -> `ok: check`. On a generated log of 5,000 entries, SQLite, kv, Arrow (including after a round trip through its file format), the in-memory facts and PostgreSQL each give exactly the plain-struct answers for history, monthly totals, daily balances and search.
- `./measure.sh`, three runs of 200,000 entries, 10 accounts, 10 years -> every store printed the same answer fingerprint for each report. Raw output is in data/m1.txt to m3.txt.
- Durability on reopen: `sqlite-load`, `kv-load` and `arrow-save` write in one process, then `sqlite-query`, `kv-query` and `arrow-query` read in another. All 200,000 entries were there with matching answers.
- Interop: Apple's `/usr/bin/sqlite3` 3.54.0 opened the files Blood wrote. `PRAGMA integrity_check` returned `ok`, counts matched, and it searched the FTS5 table with the same 12,758 hits.
- Decimals: `Amount` is an i64 count of 1/10,000. It accepts up to 922337203685477.5807 and refuses 922337203685477.5808, 999999999999999.9999 and 0.00001 instead of rounding. So i64 covers about 92% of the numeric(19,4) range, up to 922 trillion.
- Decimals as TEXT in SQLite: 10.0000 sorts before 9.0000 and -1 before -2, and SUM goes through a float ('900000000000000.0001' sums to 900000000000000.0). Scaled INTEGER sorts and sums exactly. A SUM past i64 fails (`Error.Decode`) and does not wrap. A STRICT table refuses '12.34' and 12.34 in an amount column.
- `sql.migrate`: returns 2, then 0 on rerun. A migration that fails halfway leaves no table and no version row. An edited old migration fails `Error.MigrationMismatch { version: 2 }`. A later ADD COLUMN applies alone.
- Append-only enforced in the database: BEFORE UPDATE and BEFORE DELETE triggers with RAISE(ABORT) block both. An entry for an unknown account fails `Error.ForeignKeyViolation`.
- `bin_ledger readers`: one writer committing 200 x 50 entries beside 4 reader tasks (`all { .. }`, `sql.sqlite.Open(path, readers: 4)`). Readers finished about 200 to 256 rounds each (a count plus a year report) and never saw a partial transaction.
- `./crash.sh sqlite 30` and `./crash.sh kv 30` (kv twice), final script: kill -9 the writer at a random moment, reopen, compare. 0 bad of 30, 30 and 30: nothing acknowledged was lost, no partial transaction, SQLite integrity_check ok, kv fsck passed.
- PostgreSQL: the query and insert functions of store_sql.blood ran unchanged on `sql.pg` against a throwaway local PostgreSQL 14.24 cluster that I started in my folder and stopped. Only the CREATE TABLE text differs (no STRICT, INTEGER becomes BIGINT), done by a 6-line function.
- FTS5: an external-content table kept in step by an AFTER INSERT trigger returned the same ids as substring search for whole-word and prefix queries.

**Failed.**
- `sql.migrate` refuses any migration containing a trigger: `Error.Usage`. Its README says it splits on the semicolon inside BEGIN..END. Worked around with `sql.exec_script`, which is outside the migration history. FTS5 and append-only triggers therefore need their own versioned setup step.
- The SQLite write-ahead log grew to 87 MB for 10,000 entries while 4 readers were busy, and stayed that size after close and after a reopen that only queried. With no readers the same writes left 0.9 MB. `Sqlite.wal_checkpoint_mode(.Truncate)` from an idle connection emptied it in 23 ms.
- The same migrations do not run on PostgreSQL: `syntax error at or near "STRICT"`. strftime and FTS5 MATCH also fail there, as expected.
- Parquet cannot store the ledger: the package README says read-only, no writer, no DECIMAL decoding and no way to materialize rows. I did not write code against it.
- Arrow has no group-by, sort or join, and its README and signatures list no Decimal128 sum (only i64, i32, f64). The monthly and balance reports are hand-written loops over its columns.
- A borrowed view cannot leave a `match` on `arrow.Array`: `[access] rejected view_escapes: borrowed view`. A helper returning `column(i)` as a typed view is impossible, so I copy the columns once into a struct of typed arrays.
- `pragma_table_info('entries')` used as a table made a test fail with `returned error unknown (tag 1)`. Dropping it fixed the test; I did not isolate the cause further.
- Calling `sql.insert_many_chunked` inside `sql.tx_write` with `sql.InTx`: `[access] rejected block_expand: : a layer state argument that is not a place cannot be expanded yet`. It opens its own transaction, so I call it directly.
- `provide { sql.sqlite.Open(..) }` inside a closure: `[check] rejected service_wiring: cannot provide layer sql.sqlite.Open inside a closure`. A second program root is also refused: `std.sys.Host is the whole machine, and only a program root grants it` for a second `main` in `ledger.lab`, so everything is one binary with subcommands.
- `errdefer kv.KvDb.close_quiet(move db)` followed by `db.close()`: `[access] rejected use_after_move`. Linear handles need an explicit match on the failure path.
- My first crash script reported kv writers dying with `blood failure: Locked`. The likely cause was the script: it did not wait for the previous checker to exit. After making it wait, 60 kv kills showed no such failure.

**Not tried.**
- Power loss. kill -9 leaves the operating system's cache intact, so these tests say nothing about unsynced data. `sql.sqlite` defaults to synchronous=NORMAL, which its README says can lose recent commits on power failure; FULL is one pragma.
- Linux. Everything ran on macOS arm64, so sync costs on the server will differ.
- Exchange rates and security prices: the tables exist in the schema (rate and price as TEXT) but no data was loaded and no query was written.
- A multi-currency report, and quantities that need more than 4 decimals such as crypto.
- Keeping the in-memory facts up to date after each write; I only loaded them at start.
- Loading FTS5 in one go (its rebuild command) instead of row by row through the trigger.
- Concurrent readers on kv: a handle is exclusive to one owner, and I did not build sharing around it.
- Arrow Decimal128 columns and Arrow dictionary columns.
- The existing PostgreSQL server on port 15708 was left alone apart from a port check.

**Numbers.**
- Conditions: 200,000 entries, release build, wall clock from std.perf.now_ns. Queries are the median of 11 repeats; ranges are across three runs. The machine was very busy (load average 62 to 147), so treat times as upper bounds and compare ratios.
- Insert all in one transaction: SQLite one row a statement 2.9 to 4.8 s; 100 rows a statement 1.5 to 2.3 s (4.8 s in one earlier run); bsqlite prepared statement 1.8 to 2.9 s; SQLite with FTS5 trigger 7.6 to 10.6 s; kv one batch 0.17 to 0.19 s; Arrow build, encode and durable write about 28 to 35 ms; PostgreSQL 3.5 to 5.6 s.
- One account, one year, newest first (1,973 entries by sqlite3): SQLite 1.8 to 3.4 ms, kv 0.19 ms, Arrow 0.14 ms, structs 0.10 to 0.18 ms, PostgreSQL 2.2 to 3.6 ms.
- Monthly income and expense per category, one year: SQLite 8.6 to 10.2 ms (12 range queries; one strftime query 25 to 27 ms), kv 0.55 ms, Arrow 0.08 ms, structs 0.4 to 0.5 ms, facts 0.15 ms, PostgreSQL 7.4 to 8.8 ms.
- Daily balance, 10 accounts, one year: SQLite 44 to 55 ms (window function 41 to 59 ms), kv 5.2 to 8.7 ms, Arrow 0.41 to 0.48 ms, structs 0.4 to 0.5 ms, facts 0.34 to 0.73 ms, PostgreSQL 24 to 31 ms. The SQLite opening-balance query scans the whole covering index (sqlite3 EXPLAIN QUERY PLAN).
- Search 'coffee' (12,758 hits): SQLite LIKE 40 to 45 ms, FTS5 3.7 to 5.0 ms, kv scan 17 to 31 ms, Arrow 6.4 to 10.5 ms, structs 6.5 to 7.5 ms, PostgreSQL LIKE 29 to 38 ms.
- Open: SQLite 73 to 130 ms with its full file check, 9 to 12 ms with trusted: true (both include a count); kv 164 to 209 ms replaying its log, 6 to 8 ms after compaction; Arrow read and decode 7 to 20 ms. Loading facts from SQLite 61 to 76 ms.
- Saving one entry in its own transaction, median: SQLite NORMAL 0.05 to 0.06 ms, SQLite FULL 0.4 to 0.7 ms, kv Stable 6.3 to 6.6 ms. Not like for like: by their READMEs kv uses the full disk flush on macOS and SQLite a cheaper barrier.
- File size (ls, du): SQLite 40.4 MB with two report indexes, 50.0 MB with FTS5; kv 21 to 22 MB; Arrow 19.6 MB, 4.4 MB with Zstd; PostgreSQL database 63 MB (pg_database_size).
- Memory (std.perf.rss_bytes): structs 33 MiB; SQLite queries 35 MiB; after loading facts (24 bytes x 200,000 = 4.8 MB of data) 106 MiB, probably because `sql.each` receives the whole result at once; kv 125 to 128 MiB before compaction, 4 MiB after; Arrow 66 MiB including the file bytes.
- Code size, lines without blanks and comments: store_sql 176 including schema and seeding, facts 39, kv 115, Arrow 155, structs 111 (kv, Arrow and facts reuse its report grids). kv has no schema, migration or constraint code because it has none of those.
- `blood bench`, 20,000 entries: mem_months 19.3 us, mem_balances 40.1 us, mem_search 620 us, arrow_months 8.1 us, arrow_balances 44.4 us, Amount from Decimal 0.94 ns.
- Binary: 5.8 MB with SQLite, kv and Arrow; 7.1 MB with PostgreSQL added. First release build took about 50 s on the busy machine.

**Sample.**

```blood
pub fn sql_history(account: i64, from: i64, to: i64) -> Vec<Entry> needs { sql.Db } fails { sql.Error } {
    let out: Vec<Entry> = []
    let q = sql"SELECT id, account_id, day, amount, currency, kind, category_id, payee, notes FROM entries WHERE account_id = $account AND day BETWEEN $from AND $to ORDER BY day DESC, id DESC"
    for r in move q.query_as<EntryRow>()? { out.push(r.into_entry()) }
    out
}

/// The whole log in date order: what an in-memory report has to load first.
pub fn sql_all() -> Vec<Entry> needs { sql.Db } fails { sql.Error } {
    let out: Vec<Entry> = []
    sql.each<EntryRow>(sql"SELECT id, account_id, day, amount, currency, kind, category_id, payee, notes FROM entries ORDER BY id") { move r =>
        out.push(r.into_entry())
        sql.Step.Continue
    }?
    out
}

@derive(sql.Row)
pub struct CategorySum {
    pub category_id: i64
    pub income: i64
    pub expense: i64
}

/// Twelve grouped range queries, one a month: standard SQL, no date functions.
pub fn sql_months(year: i64) -> Vec<MonthTotal> needs { sql.Db } fails { sql.Error } {
    let out: Vec<MonthTotal> = []
    for m in 1..=12i64 {
        let first = std.time.civil_from_days(day_of(year.to_i32(), 1, 1))
        let start = std.time.add_months(first, m - 1)
        let from = std.time.days_from_civil(start)
        let next = std.time.days_from_civil(std.time.add_months(first, m))
        let q = sql"SELECT category_id, CAST(SUM(CASE WHEN kind = 1 THEN amount ELSE 0 END) AS BIGINT) AS income, CAST(SUM(CASE WHEN kind = 2 THEN -amount ELSE 0 END) AS BIGINT) AS expense FROM entries WHERE day >= $from AND day < $next AND kind IN (1, 2) GROUP BY category_id ORDER BY category_id"
        for r in q.query_as<CategorySum>()? {
            out.push(MonthTotal { month: year * 100 + m, category: r.category_id, income: r.income, expense: r.expense })
        }
    }
    out
}
```

## server

**Recommendation.** Use it. One Blood process can replace Puma, the Sidekiq and cron role, and the TLS proxy for this single-user app: HTTPS, login, typed JSON API, scheduled job, live events, settings, logging and clean shutdown all ran in a 2.7 MB binary using about 4 MB of memory when idle.

Suggested shape:
- Write each API area as a plain service with `@derive(http.Api)`, and stack middleware as `http.Exchange` layers. The full stack can then be tested without a socket through `http.TestServer`.
- Push live updates with server-sent events, not WebSockets.
- Run slow work such as password hashing, and probably CSV import, on `http.WorkerPool`. Request handlers otherwise run on the single server thread and block everyone.
- Keep session ids in storage, so logout survives a restart.

Limits to plan for:
1. Build on Linux. This Mac cannot link a Linux binary, and nothing has run on Linux yet, so do that before relying on this design.
2. CSV upload should send the raw file as the request body, because there is no multipart parser. That suits our own desktop or WebAssembly client.
3. If the UI is WebAssembly, we have to write the static file handler ourselves. A desktop UI avoids that.
4. TLS is 1.3 only, HTTP/1.1 only and IPv4 only, and the Blood project calls it unaudited. That is accepted for this experiment. If certificates or older clients become a nuisance, set `tls = false` and put Caddy in front; plain HTTP was tested, the proxy was not. The session cookie is always marked `Secure`, so browsers must still reach the app over HTTPS.
5. Expect about 70 MB of resident memory after the first login. Lower the Argon2id memory cost if that matters.
6. Add login rate limiting before exposing it beyond the home network.

**Ran.**
- Setup: everything below ran on macOS arm64 (M2 Max), Blood 0.0.19. Nothing was run on Linux. The project is `ledgerd/`, 745 lines of Blood including 62 lines of tests and no C. `blood check` gives `ok: check`. `blood test` gives `passed=5 failed=0`. `blood build -o ledgerd-bin` gives one executable that links only libSystem (`otool -L`).
- JSON API over HTTPS (`curl -sk`, self-signed cert, state behind a Mutex): GET /api/accounts 200, POST /api/transactions 201, GET /api/reports/2026-12 200 with totals by category, GET /api/transactions?account_id=2 200. Unknown account gives 404, a bad date 422, truncated JSON 422 with the byte position, wrong method 405 with an `Allow` header, unknown path 404. The API is a plain Blood `service` with `@derive(http.Api)`. The derive writes the routing, JSON coding and an OpenAPI document, which is served at /openapi.json.
- TLS server: `http.BoundServer.run_tls_on_signals` worked. curl reported `TLSv1.3 / AEAD-AES128-GCM-SHA256` and `ALPN: server accepted http/1.1`. With no certificate configured, the program makes its own P-256 CA and localhost leaf in memory with `tls.cert_ca_p256` and `tls.cert_leaf_p256`. PEM files from openssl (one RSA-2048, one P-256, both CA:FALSE) also loaded, and `curl --cacert` returned 200 with exit 0 and no -k.
- Login: `std.crypto.argon2id` at 64 MiB, t=3, p=4. `ledgerd-bin hash-password` prints a PHC string. A wrong password gives 401. A right one gives 204 and `Set-Cookie: ledgerd_session=<HS256 JWT>; Path=/; Max-Age=604800; SameSite=Strict; Secure; HttpOnly`. A middleware layer rejects a missing cookie, a tampered cookie and an `alg:none` token with 401, before the request body is read. After logout the old cookie gives 401. Session expiry is covered by a test with a fake clock.
- Login does not stall the server: Argon2id runs on `http.WorkerPool`. With 6 logins in parallel (0.18 to 0.59 s each on 2 workers), /healthz still answered in 7 to 65 ms.
- CSRF defence: the cookie is SameSite=Strict, and an `Origin` header that does not match `Host` on a write gives 403. That check is about 6 lines of our own code.
- Background job and server-sent events: a forked task recomputes balances every 3 s. A connected `curl -N /events` received `event: recomputed / id: 2 / data: {"run":2,...}` on each run, and the changed balances then showed up in /api/accounts. With `LEDGERD_JOB_CRON='* * * * *'` the job fired at 23:35:00.001.
- Graceful shutdown: SIGTERM while a login was being hashed and an SSE client was open. The login still returned 204, curl's SSE stream ended normally (exit 0), the log printed `job stopped` then `stopped cleanly`, and the process was gone in 0.294 s. When idle, SIGINT and SIGTERM took 0.014 to 0.053 s.
- Settings: defaults, then a TOML file, then LEDGERD_* variables, through `@derive(config.Config)`. Bad values are all reported together with the value hidden (`LEDGERD_PORT: expected u16, got <REDACTED>`), exit 2. A short secret, a bad cron line, a port already in use and a bad certificate each exit 1. The certificate and secret messages name the cause.
- Request log: `log.Stderr` writes one line per request, for example `INFO request request="POST /login" status=204 us=113380`.
- Gzip: a 20-line middleware layer over `std.compress.gzip` returned `Content-Encoding: gzip`, and curl --compressed accepted it.
- Body limits: a 5 KB login body (route cap 4096) and a 1.2 MB API body (default cap 1 MiB) both gave 413.
- Linux, as far as this Mac goes: `blood build --emit ir --target linux-x64 -o DIR` and `--target linux-arm64` both succeed (108 .ll files plus `bootstrap.sh`). For x64, Apple clang compiled all 108 files to objects, and the one I checked with `file` is `ELF 64-bit LSB relocatable, x86-64`. Only the final link failed.

**Failed.**
- Direct cross-build: `blood build --target linux-x64` (also x86_64-unknown-linux-gnu, x86_64-linux, aarch64-unknown-linux-gnu) fails at the link step: `error: native link failed ... ld: unknown options: --hash-style=gnu --eh-frame-hdr -dynamic-linker --gc-sections --build-id=none ... clang: error: linker command failed with exit code 1`. Clang is using Apple's linker, which cannot link Linux files. Missing on this Mac: an ELF linker (`which ld.lld lld` finds nothing) and, I infer, a Linux glibc sysroot. The skill file says `$BLOOD_CC` selects the compiler; I did not try a cross toolchain. Ways round it: build on Linux, or copy the IR folder there and run `bootstrap.sh`.
- Environment names: `config.Loader.with_env_prefixed("LEDGERD_", ["port"])` looks up `LEDGERD_port`, not `LEDGERD_PORT`, so upper-case variables were silently ignored. Fixed with `@config.Config(env: "LEDGERD_PORT")` on each field plus `with_env_keys`.
- A default `openssl req -x509` certificate is refused: `certificate refused: ServerConfigError.BadChain { fault: CertError.CaAsLeaf, depth: 0 }`. It needs `-addext basicConstraints=critical,CA:FALSE`.
- HTTPS to old clients: TLS 1.2 is not supported. `curl --tls-max 1.2` exits 35, and macOS `ab` gets `tlsv1 alert protocol version`.
- `ab -k` hung (`apr_pollset_poll: The timeout specified has expired`). The HTTP/1.0 keep-alive reply has no `Connection: keep-alive` header, which is probably why. I wrote a small C load generator (`load.c`) instead.
- Manifest: pasting every `Grant` line that `blood pkg add` printed was refused: `'grants' names 'schedule' twice`, then `a direct dependency's authority stays on its Dep edge, not a grant`. Listing every package as a direct `Dep` with its caps, and no grants, worked.
- Compiler refusals fixed on the way: `unsupported construct: layer_step` for a `let` step in a layer that reads a config field directly (moved to a helper fn), and `linear_not_consumed: linear value `server` must be consumed before scope exit`. The second was a real leak: a failure after bind would have left the listening socket open.
- My own bug, found by a test: `now - start_ns` in the request log trapped with `integer_overflow` under a fake clock. Fixed.
- Gap, file uploads: there is no multipart/form-data parser (no match in any fetched package). `curl -F file=@...` got 422 from the JSON decoder. CSV import would have to send the raw file as the body, or need a parser written by hand.
- Gap, static files: I found no file-serving handler in `http`. `std.mime` exists, but ranges, ETags and caching would be ours to write. This matters if the UI is served as WebAssembly.
- Gap, sessions: `http.Cookie` has get, format, sign and verify, but no session store and no CSRF helper. My logout works by bumping an in-memory counter, so it ends every session, and a restart makes logged-out tokens that have not expired valid again. The real app should keep session ids in storage.
- Gap, password hashing: Argon2id is in std and is the strongest option. PHC text encoding and parsing is missing (about 25 lines here). I found no scrypt, bcrypt or PBKDF2.
- Gap, compression: no built-in response compression and no brotli wiring in `http`; the gzip layer is ours.
- Gap, protocols: `BoundServer` over TLS is HTTP/1.1 only, and per its README and tests it answers WebSocket upgrades over TLS with 501, so use server-sent events for live updates. Listeners are IPv4 only. There is no automatic certificate renewal and no HTTP-to-HTTPS redirect.
- Gap, scheduler: `schedule` evaluates cron lines but does not run jobs. The loop is ours, with no missed-run catch-up, overlap control or persistence.
- Gap, request log: the hook that sees the response does not get the request path, so the log layer keeps a map keyed by request id. An entry may leak if a client disconnects mid-body (not tested).

**Not tried.**
- Running anything on Linux: no Linux link, binary, memory or speed result exists. From the IR's external symbols the program needs only libc, libm and pthread functions (it uses epoll, eventfd, getentropy). The skill file states glibc 2.27+ and an x86-64-v3 CPU for Linux x64; I did not find whether static or musl linking is possible.
- WebSockets: not built, server-sent events were used instead
- HTTP/2 serving through `http.accept_tls`
- Connecting storage: all state is lost at restart
- Browsers: only curl, Python and the C load generator were clients
- Running behind a reverse proxy, or trusting X-Forwarded-* headers
- Login rate limiting (a `ratelimit` package exists; nothing here limits guesses)
- Slow-client attacks, many idle connections, and runs longer than a few minutes
- Log rotation (`log.File` exists), SIGHUP reload, systemd integration

**Numbers.**
- Caveat for all speed figures: other agents were loading this Mac (load average 25 to 58 on 12 cores) and the client ran on the same machine, so treat them as rough lower bounds.
- Binary size: 2,717,832 bytes (2.7 MB) release, 6,312,664 bytes dev (`ls -l`). Building took 14.6 to 22.3 s wall (`time blood build`).
- Memory when idle: 3.9 MB resident for plain HTTP, 4.3 MB for HTTPS (`ps -o rss`); physical footprint 2.0 MB (`vmmap --summary`). After 480,000 requests with no login it was 4.4 MB.
- Memory after one login: about 70 MB resident, and it stayed there. It matches the 64 MiB Argon2id buffer not being returned to the system.
- Startup, process start to first contact, median of 15 runs: 4.9 ms to the first reply over HTTP, 4.3 ms to the first accepted connection with TLS on.
- GET /healthz (plain text) over keep-alive HTTP, 32 connections, 320,000 requests per run, `load.c`: 24,534 and 18,706 req/s in two runs, p50 about 0.55 ms, p99 13 to 17 ms, no failures. One connection: 4,555 and 8,669 req/s, p50 about 0.08 ms.
- GET /api/accounts (JSON, with JWT check, encoding and a log line) over keep-alive HTTP, 32 connections, 160,000 requests per run: 18,697 and 35,018 req/s, no failures. The spread between runs is machine load.
- New connection per request, plain HTTP, `ab -n 10000 -c 32`: 19,062 req/s, no failures.
- GET /api/accounts over HTTPS keep-alive, one client: 2,561 req/s with Python and about 2,450 req/s with curl (5,000 requests in 2.04 s). These are probably limited by the client; HTTPS under concurrent load was not measured.
- New TLS connections: median 0.62 ms, about 1,400 per second one after another (Python, 300 handshakes).
- One login: 86 to 200 ms in the server's own log.

**Sample.**

```blood
/// Runs until its scope is cancelled: `sleep` is the only place it waits, and cancelling wakes it.
pub fn run_jobs(every: Every, server: http.ServerHandle) needs { Ledger, http.SseHub, std.Log, std.sys.Clock, std.tasks.Tasks } {
    loop {
        if (try std.tasks.sleep(every.delay(std.sys.Clock.wall()))).is_err() { break }
        let done: Recomputed = Ledger.recompute()
        let sent: u64 = http.SseHub.publish(EVENTS_TOPIC, http.SseFrame { event: "recomputed", id: "${done.run}", data: std.json.encode(done) })
        server.wake()
        std.Log.info("recomputed", [.Uint("run", done.run), .Uint("clients", sent)])
    }
    std.Log.info("job stopped")
}

// main.blood, inside `serve`: the whole app is this list of layers
        provide {
            Ledger.Memory,
            Auth.Single(auth),
            http.SseHub.Memory(http.SseHubConfig {}),
            LoginWorker,
            http.WorkerLane.FromPool(pool), http.Ticker.None, http.PipeLane.None,
            LedgerApi.Live, LedgerApi.App,
            http.Exchange.FromApp, Web, Gzip, RequireSession, AccessLog,
        } {
            let _ = Ledger.recompute()
            let (server, handle) = http.BoundServer.bind(http.ServerConfig { addr: addr.bits(), port: settings.port, drain_ms: 3000 })?
            defer handle.release()
            std.Log.info("listening", [.Uint("port", server.port().to_u64()), .Bool("tls", settings.tls)])
            scope {
                let job = fork { run_jobs(every, handle) }
                let workers = fork { http.WorkerPool.run(pool) }
                // Whatever ends the server also ends its helpers, or the scope would never join.
                defer {
                    job.cancel()
                    pool.close()
                    workers.cancel()
                }
                run_server(move server, settings, signals)?
            }
        }
```

## tls-client

**Recommendation.** Use it. Blood's `http` and `tls` packages are good enough to replace the paid market-data provider in this experiment, with no OpenSSL dependency and certificate checks that held in every case tried.

Suggested shape:
- Keep the three seams from the spike: `Web` (one GET, with Live, Record, Replay and Memory layers), `MarketData` above it, and `money.Rates.Market` so existing packages need no change.
- Fetch in a background job, save rates and closes in the app's own store, and have screens and reports read only from the store.
- Use Frankfurter v2 for exchange rates.
- Put prices behind `MarketData` so the source can be swapped. Yahoo works today without a key, but it is unofficial, sends float noise and has gaps. It is the weakest part of this plan. A free-key provider would be the steadier choice.
- Stay on the HTTP/1.1 client. HTTP/2 was fast but bypasses the retry and redirect layers, and a daily job does not need it.
- Create one client for the program's lifetime, because loading Keychain roots costs about 0.7 s on macOS. PEM loading, the Linux form, took 0.3 ms here.

Limits to plan for:
- TLS 1.3 and (per the README) IPv4 only, so any future integration (Plaid, Stripe, a bank) must be checked for TLS 1.3 first.
- No revocation checks, and the TLS code is unaudited. That is fine for public market data; think again before sending credentials through it.
- Repeat `sh proof/run.sh` on the Linux server before relying on it there, since nothing was run on Linux.

**Ran.**
- Live rates over Blood's own TLS: `./marketd rates 2026-12-10 2026-12-13` printed 16 exact rates (e.g. `2026-12-10 USD EUR 0.92005`) from https://api.frankfurter.dev/v2/rates. I used v2 because v1 responses carry a `deprecation` header naming v2 as successor. v2 also returned rates for weekend days.
- Live share prices with no key: `./marketd closes AAPL 2026-12-14 2026-12-23` printed 7 daily closes from Yahoo's unofficial chart endpoint. Yahoo sends floats such as 328.7300109863281, so I parse the digits into a Decimal and round to 4 places. Yahoo had a null close for 2026-12-22, which is skipped.
- CSV prices: `./marketd ibm` parsed Alpha Vantage's CSV with the `csv` package (100 IBM closes). It uses their published `demo` key, which I believe covers IBM only (no other ticker tried).
- Crypto candles with no key: `./marketd get https://api.exchange.coinbase.com/products/BTC-USD/candles?...` returned 200, gzip, 129 bytes on the wire. Fetched only; no parser written.
- Certificate verification is real. `sh proof/run.sh` ran 25 expectations with 0 unexpected (output in proof/last-run.txt). On real TLS 1.3 hosts, changing one input at a time: calendar moved to 2040 gave `CertError.Expired`; an empty root store gave `CertError.UnknownIssuer`; GitHub's address under another name gave `CertError.NameMismatch`; unmodified requests returned 200.
- The same checks against a local Python/OpenSSL TLS 1.3 server with purpose-made certificates: expired gave `Expired`, not yet valid gave `NotYetValid`, wrong name gave `NameMismatch`, stranger CA gave `UnknownIssuer`, good certificate gave 200. The server log shows the matching TLS alerts arriving from the Blood client.
- Cipher suites: forced one at a time on the local server, all three negotiated: TLS_AES_128_GCM_SHA256, TLS_AES_256_GCM_SHA384, TLS_CHACHA20_POLY1305_SHA256.
- TLS 1.3 only: a TLS 1.2-only server is refused with `tls handshake: Error.Alert { code: 70, at: Phase.ServerHello }`.
- OpenSSL is not needed: `otool -L marketd` lists only /usr/lib/libSystem.B.dylib. openssl and python3 were used only to play the bad server in proof/.
- System roots: `std.sys.TlsRoots.Live` (included in `std.sys.Host` and `http.Client.Host`) reads the Keychain on macOS. On Linux its source tries /etc/ssl/certs/ca-certificates.crt, then /etc/pki/tls/certs/ca-bundle.crt and five more paths. SSL_CERT_FILE is deliberately ignored. The Linux path was read, not run.
- HTTP/1.1 through `http.Client.Host`, and HTTP/2 through `http.H2Socket` with 20 streams multiplexed on one connection to api.frankfurter.dev. Both returned the same 50,744 bytes (`proof/proof compare`).
- Redirects through the `http.Client.Redirects` layer: api.frankfurter.app 301 to api.frankfurter.dev followed to a 200. A loop stops with `more than 10 redirects`; https to http is refused with `https redirect to http: http://good.test/`.
- Retries through `http.Client.Retry` with a schedule built from the `schedule` package (exponential, capped, jittered, 2 retries): 503, 503, 200 succeeded on the third request; a permanent 503 stopped after 3 requests (server log); 429 with `Retry-After: 1` waited 1005 ms and then succeeded.
- Timeouts: with 1 s limits, a server that never sends headers gave `timed out during headers` at 1001 ms, and a stalled body gave `timed out during idle` at 1002 ms. A body cut short is reported as `tls closed: Error.Truncated { at: Phase.Connected }`.
- gzip: 64 bytes on the wire became 9,000 using `std.compress.gzip`; a truncated gzip body was refused with `Error.Truncated`.
- Structured concurrency: `rates_over` fetches 20 date ranges with `scope(max_concurrency = 5)` and `fork`, returning results in range order.
- Fits the existing code: `money.Rates.Market` is a layer over the existing `money.Rates` service, so the unchanged `Money.exchange_on` converts 100 USD to 91.71800 EUR at the taped 2026-12-01 rate.
- Record and replay (the VCR equivalent): `./marketd record market/tapes` wrote 3 tapes with keys redacted. `./marketd replay market/tapes` gave the same counts under `sandbox-exec` with all network denied, where a live request failed at DNS.
- `blood test market`: 8 passed, 0 failed, using tapes, in-memory pages or a stubbed client only. `blood check`: ok. `blood lint market proof` leaves one silent_catch warning in proof/main.blood.

**Failed.**
- badssl.com cannot prove verification for this client. expired.badssl.com, wrong.host.badssl.com and the perfectly valid badssl.com all fail identically with `tls handshake: Error.Alert { code: 40, at: Phase.ServerHello }`. `openssl s_client -tls1_3` gets alert 40 from the two bad hosts too: they have no TLS 1.3, so the certificate is never examined. The altered-input and local-server checks replace this test.
- Stooq refused: https://stooq.com/q/d/l/?s=aapl.us&i=d answers 200 with an HTML page, `This site requires JavaScript to verify your browser`, containing a proof-of-work script. That is a bot check, so I did not work around it.
- Other price sources that refused, tried with curl: Cboe's AAPL history redirects to cdn-api.cboe.com, which answered 403 with a Cloudflare block page; api.nasdaq.com and fred.stlouisfed.org gave `HTTP/2 stream 1 was not closed cleanly: INTERNAL_ERROR (err 2)`. Yahoo answered 429 `Edge: Too Many Requests` to curl's default User-Agent and 200 to an honest custom one.
- Linux cross-build from this Mac stops at the link step for x86_64 and aarch64: `ld: unknown options: --hash-style=gnu --eh-frame-hdr -dynamic-linker --gc-sections ...`. It reaches the linker, but Apple's `ld` cannot link for Linux. A linker that accepts those GNU options (such as ld.lld) or building on Linux should fix it; neither was tried.
- `scope(max_concurrency = limit)` with a run-time value is refused: `syntax_error: expected literal type size`. The limit must be a literal in the source. `http.Client.execute_all(requests, n)` takes a run-time limit.
- `fork` inside a loop cannot capture a struct from the loop: `live_view: cannot mutate or move `span` while a view of it is still live`. Capturing the integer index and indexing inside the fork works.
- A fork may fail with one error type only (`fork body may raise at most one error type`), so I merged the package's failures into one `market.Error` enum.
- `catch { e => ... }` over several error types cannot use `e` as a value: `a place this arm binds is used as a value but never raised`. The types must be listed. The compiler's hint suggested `csv.Error { .. }`, which it then refused with `unsupported_pattern`; each variant had to be named.
- A layer's setup step cannot call a service directly (`unsupported construct: layer_step`). Moving the call into a named function works.
- `blood pkg add http` prints Grant lines for every transitive package, but once `schedule` and `tls` are also direct dependencies their grants are refused: `a direct dependency's authority stays on its Dep edge, not a grant`. Delete those two grants.
- `std.sys.Host` can be provided only in `main` or a test, so the proof program had to become its own package.
- `http` does not decompress responses or send Accept-Encoding by itself; web.blood does both.
- First proof run on port 18443 hit a server belonging to another process, giving misleading certificate errors. I left that process alone, moved to 28743, and the script now stops if its own server did not start.

**Not tried.**
- Running anything on Linux: root loading, speed and linking there are unproven
- IPv6: the package README says the dialer is IPv4 only; not tested
- Certificate revocation, client certificates and session resumption: the tls README says they are unsupported
- HTTP/2 behind the `http.Client` service: `http.Client.Host` uses HTTP/1.1, and HTTP/2 needs the separate `H2Socket` API
- `MarketData.Memory` is written and type-checks but no test exercises it; tests use `Web.Memory` and `Web.Replay` below it
- Alpha Vantage is not wired into `MarketData`; only its parser and one command exist
- Coinbase price parsing
- Splits, dividends and adjusted closes
- Long-running use, large downloads, proxies, and rate limits under sustained load
- Saving fetched rates and prices into the app's store

**Numbers.**
- 20 ten-day ranges, 50,744 bytes, server cache warmed first, 4 rounds over two runs of `proof/proof compare`: HTTP/1.1 one after another 486-546 ms; fork with 5 at once 170-371 ms; execute_all with 5 at once 66-219 ms; HTTP/2 with 20 streams on one new connection 53-273 ms (excluding root loading)
- 20 thirty-day ranges, 2,400 rates, `./marketd range`: 1,770 ms one at a time, then 158 ms at 5 at once. The first pass also warms the server's cache and pays for root loading, so this overstates the gain; use the line above
- Loading macOS Keychain roots: 650-783 ms per load, 4 samples, monotonic clock. The HTTP client caches them for its lifetime
- Loading 123 roots from the PEM file /etc/ssl/cert.pem, the form Linux uses: 321 microseconds, one sample on this Mac
- Single cold request including DNS, TLS and roots: 376-777 ms to api.frankfurter.dev
- Local TLS 1.3 request with certificate checks: 2-3 ms typical
- Parsing a 40-row rate response into exact quotes: 8.6 microseconds median, 16.7 p95 (`blood bench proof`, -O3)
- Binary: marketd 2,090,164 bytes, linked only to libSystem
- Peak memory from /usr/bin/time -l: 3.4 MB for replay, 22.7 MB for the live `range` command
- Build time: 16 s wall for marketd (`time blood build`)
- Size: about 355 lines of Blood in market/ without tests and manifest, 116 lines of tests

**Sample.**

```blood
/// `money.Rates` filled from the market when it is provided, so everything already written
/// against `money.Rates` works on real rates. A day without a rate uses the last one before it.
pub layer money.Rates.Market(base: money.Code, move quotes: Vec<money.Code>, span: Span): money.Rates
    needs { MarketData }
    fails { Error }
{
    let known: Vec<money.Quote> = load_rates(base, quotes, span)?
    fn find(from: money.Code, to: money.Code, date: std.time.Date) -> Option<money.Rate> { latest(known, from, to, date) }
}

/// How many requests `rates_over` keeps in flight.
pub const IN_FLIGHT: u64 = 5

/// The rates of every span, fetched with at most `IN_FLIGHT` requests at once and returned in
/// span order. Every request finishes before a failure is raised.
pub fn rates_over(base: money.Code, quotes: Vec<money.Code>, spans: Vec<Span>) -> Vec<money.Quote>
    needs { MarketData, std.tasks.Tasks }
    fails { Error }
{
    let answers: Vec<Result<Vec<money.Quote>, Error>> = []
    scope(max_concurrency = 5) {
        let running = Vec.new_linear<std.tasks.Task<Vec<money.Quote>, Error>>()
        // A task borrows a struct it captures but copies a number, so it takes the index.
        for i in 0..spans.len() { running.push_linear(fork { MarketData.rates(base, quotes, spans[i])? }) }
        running.drain_with { move task => answers.push(std.tasks.Task.join(move task)) }
    }
    let out: Vec<money.Quote> = []
    for answer in move answers {
        match move answer { .Ok(found) => out.append_move(move found), .Err(e) => fail e }
    }
    out
}
```

## api

**Recommendation.** Use both routes behind one seam. Make a plain Blood `service Ledger` (typed errors, no HTTP or SQL) the centre of the app, link it straight into the desktop binary over the embedded database, and use `@derive(http.Api)` only for the web UI and for a desktop app that must reach a remote server.

**Desktop: skip HTTP by default.** The embedded build is simpler: about 92 extra lines against 188, no worker thread, no server to run. Its one tested write-and-reload took about 0.2 ms on a nearly empty file, so it can run inside the UI's update step. Its cost is size (6.2 MB against 3.0 MB, nearly all SQLite). Move slow work such as CSV import and long reports to a worker using the channel pattern in `desktop/remote.blood`.

**One decision for the owner:** DECISIONS.md says the app is self-hosted on a Linux server. If the desktop runs on a different machine from the data, it must use the HTTP layer. Because the window code only knows `ledger.Ledger`, that is a choice of layer in `main`, not a rewrite: the same `screen.blood` ran both ways here.

**The generated client in a `ui` app:** its calls block, and `ui.Cmds` has no 'run this in the background' effect; it only sends messages, sets timers, moves focus, animates and quits. Never call the client from `update` when the server is remote. Run it in a `PoolTasks` worker, pass jobs and replies over two channels, and declare `Shell.every(16 ms)` while an answer is pending. This needs `ui.app.Runner`, because `ui.app.run` offers no hook for it. `ui.inbox` is not needed.

**Web target:** a browser cannot block, so do not use the generated `Client` methods there. Use `LedgerApi.Url` for the address, let the page call `fetch`, and decode with `api.answer<T>`. The types, URLs and errors stay shared. Avoid `Mutex` in anything the WebAssembly build reaches. `wasm-ld` must be installed before this can be linked or run.

**Limits to design around:**
- Expect one forwarding line per route on each side for typed errors.
- Keep date-in-URL wrapper types in the `api` package.
- Type stream events with your own JSON enum, and treat an unknown event as 'reload'.
- Adding fields is safe if they have defaults. Adding an enum value breaks older clients, so ship the server and clients together or give such enums a fallback.
- Set `allow_http` and `allow_private_ips` for a LAN server.
- There is no authentication here, and Blood's TLS is unaudited.

**Ran.**
- `@derive(http.Api)` exists and works. On a Blood `service` it generates `LedgerApi.App` (router layer), `LedgerApi.Client` (one typed method per route), `LedgerApi.Url` (URL builders), `LedgerApi.Route`, and `LedgerApi.contract()` with `.openapi()`. The routes built are GET /v1/accounts, GET /v1/accounts/{account}/entries?from&to&after&limit, POST the same path, GET /v1/reports/{month} and GET /v1/events (SSE).
- The workspace grew from three packages to seven: `ledger` (domain types and the `Ledger` service, no HTTP), `api`, `server`, `client`, `store` (SQLite), `desktop` and `webprobe`. `blood check`: `ok: check`. `blood test ledger api store desktop`: `ok picked=11 executed=9 passed=11 failed=0 cached=2`.
- In-process client against server with no sockets: `provide { ledger.Ledger.Memory(..), LedgerApi.Serve, LedgerApi.App, http.Call.Loopback } { client.add_entry(..)? }`. `http.Call.Loopback` runs the real HTTP/1.1 framing and router in memory. `std.sim.NetEnv` was not needed.
- Both binaries over a socket: `./demo.sh 18476` starts `bin-server`, runs `bin-client` and curl, then stops the server. Adding 2500.00 and -82.1905 gives the report `2026-03: in 2500.00, out -82.1905, net 2417.8095`, so decimals stay exact as JSON strings.
- Typed errors across the wire: `client add 9 ...` prints `there is no account 9` (exit 3). On the wire that is `404 application/problem+json {"code":"unknown_account","account":9}`. The client gets back the same enum value, `ledger.Error.UnknownAccount { account: 9 }`, and a test asserts equality. `BadEntry { field, reason }` and `BadRange { from, to }` also arrive with their payloads. With the server stopped: `the ledger did not answer: RequestError.Connect { detail: Connection refused }`.
- Errors the framework produces itself are readable. A missing field gives 422 with `invalid JSON at byte 0 in field `amount`: expected Decimal, found missing value`. `from=2026-02-30` gives 400 `invalid query parameter 'from'`.
- Unknown fields and versions: extra JSON fields are skipped on both sides by default (`@std.Json(deny_unknown_fields)` exists to refuse them). A struct field with a default may be missing. A new enum value breaks an old client's decode: `Bad { at: 26, field: kind, expected: Kind }`. The version is only a path prefix (`@http.api(prefix: "/v1")`); /v2 gives a plain 404. The package's own tests mount one API under two prefixes with `@http.mount`; I read that but did not run it.
- Typed SSE end to end: `bin-watch URL 3` printed three `added ...` lines as other processes posted entries, then exited; `curl -N` showed the matching `data: {"change":"entry_added",...}` frames. This used `http.SseHub.Memory`, an `http.Exchange` wrapper layer and `HttpStream.for_each_sse`.
- Generated client from a `ui` app without blocking: `bin-remote URL 400` runs a headless `ui.app.Runner` on the main thread and the HTTP client in a `fork`ed `PoolTasks` worker, joined by two `std.sync.Channel`s. With a 400 ms artificial delay in the worker, the UI did about 290 turns while waiting; the longest turn after the first was 3-4 ms in the last three runs and 17-25 ms in three earlier runs.
- HTTP-free alternative: `bin-embedded FILE` is the same window with the ledger linked in over a SQLite file. The balance persisted between two runs (-4.75, then -9.50). `desktop/screen.blood` (state, draw, update, `perform`) is shared by both binaries unchanged.
- WebAssembly: `blood build webprobe --target wasm32-unknown-unknown --emit cdylib` compiles the generated `Url` builders, JSON decoding and typed errors, and in a separate probe the generated `Client` methods too. It stops only at the missing linker, so no .wasm file was produced or run.
- A sans-I/O use of the generated client passes natively: the `api.Outgoing` layer captures the `ClientRequest` a call would send, and `http.Client.Stub` replays a response through the same call to decode it.

**Failed.**
- Typed error payloads are not generated. The derive maps an error to its HTTP status only (`http.internal.error_response` calls `Response.status_problem_of`), and generated client methods all `fails { http.ClientError }`. Workaround: operations declare `fails { http.Answered }`, the server layer sends the error enum as the body, and the client layer decodes it. That costs one hand-written line per route on each side.
- Implementing `http.ParamValue` for the domain's own date type in `api` was refused: `orphan_impl: impl defines neither the trait nor an uncovered local type in this package`. Fixed with two wrapper types, `api.Day` and `api.MonthKey`, for dates in URLs. JSON bodies use the domain types directly.
- Layer `let` steps accept only a direct call to a helper: `unsupported construct: layer_step` for `Shared.new_mutex<Book>(move start)` and for a struct literal. Fixed with a small `shelve(..)` helper and by passing the client as a `move` parameter.
- The first client run was refused: `RequestError.Connect { detail: private address 127.0.0.1 for 127.0.0.1 is not allowed }`. `ClientFetchConfig` refuses cleartext and private addresses by default; it needs `{ allow_http: true, allow_private_ips: true }`. Any self-hosted LAN server will hit this.
- Workspace capabilities: `server/package.blood hands 'api' the capability 'Clock' it may not reach`. Fixed by adding a matching `caps:` list to the `api` package and to every `Dep` on it.
- `std.sys.Host` was refused in a second main: `service_wiring: std.sys.Host is the whole machine, and only a program root grants it`. Removing `entry:` from the client manifest made `client.watch.main` a root as well.
- WebAssembly link: `link .../probe.wasm: could not start wasm-ld` / `hint: wasm-ld was not found. Install lld via brew install lld, or set BLOOD_WASM_LD`. `which wasm-ld ld.lld` found neither. This is the only missing tool.
- WebAssembly with a lock: any export that reached `Shared<Mutex<..>>` (my `api.Outgoing`, and the variant using `http.Client.Stub`) was refused: `foreign symbol 'pthread_self' is @target(os = "linux", os = "macos") and reachable on wasm32-unknown-unknown`. So `api/offline.blood` is native-only as written. Browser code should use `LedgerApi.Url` plus `api.answer<T>` instead.
- SSE is only half covered by the derive: `kind: .Sse` marks the route in the contract, but the operation must return `http.Response`, the event type is not part of the contract, and `Exchange.FromApp` only answers with replies. The event enum, the hub, publishing and an `Exchange` layer that intercepts the path are hand-written.
- The generated OpenAPI document is a summary: paths, methods, status and summary text, with no parameter or body schemas.
- `blood lint` leaves one warning and one advice in my code: `silent_catch` in server/main.blood and `silent_try_discard` in api/bench.blood.

**Not tried.**
- A visible desktop window. Both desktop binaries ran headless (`Runner.open_headless`).
- Waking the UI from a file descriptor with `ui.app.Shell.fd(fd, msg)`. It is the event-driven alternative to my 16 ms tick, but I found no public pipe function in `std`, so it probably needs a small FFI declaration or a socket pair.
- `ui.inbox` in code. From its README and source it is only a ticket table for native callbacks (reserve, finish, cancel, drain): it carries ids, not values, and does not wake the loop. Channels were enough.
- WebSockets. `http.WsConn` and `Outcome.Upgrade` exist; messages are untyped text or bytes, so typing would be by hand as with SSE.
- Reading SSE inside the desktop app; `bin-watch` proves the client half separately.
- Running anything in a browser, and SSE from a browser.
- TLS, authentication, HTTP/2, and `http.Client.Reactor` (keep-alive). `ClientFetch` opens a new connection per call.
- Efficient SQL in `store`: it loads the whole ledger for every call, which is fine for a spike only.
- Whether one `Ledger` SQLite file can safely be shared by the desktop app and the server at the same time.

**Numbers.**
- Binary sizes in bytes (default optimised `blood build`, macOS arm64, `ls -l`): server 980,823; command-line client 1,542,711; SSE watcher 649,702; desktop over HTTP 2,961,719; desktop with SQLite embedded 6,204,649; desktop with an in-memory ledger and no SQLite 1,720,265 (earlier build of the same entry).
- Hand-written code, non-blank non-comment lines (grep count). Shared: ledger types and service 93, in-memory layer 96, window 54.
- Extra code for the HTTP approach: about 188 lines (routes 41, bridge 56, answer decoding 8, server main 31, desktop worker loop 52-56), plus 26 for typed events. Roughly 6-8 of those lines are added per new route.
- Extra code for the embedded approach: about 92 lines (SQLite layer 60, desktop main 32). The server would need the storage layer too, so in a real app those 60 lines are shared.
- `blood bench api`, one page of 50 entries from 200, all in one process: direct service call median 3.6 us (p95 8.9 us); through generated client, HTTP framing, router and JSON median 23.1 us (p95 67.2 us). The p95 values are noisy.
- Embedded desktop: add an entry and reload accounts through SQLite took 181-198 us on the UI thread (two runs, nearly empty file, `ui.WindowHost.now_ns`), well inside a 16 ms frame.
- Remote desktop with a 400 ms delay added: answered after 405-411 ms, 285-293 UI turns meanwhile, longest turn after the first 3.1-3.8 ms (last three runs). The first turn, which opens the window, took roughly 145-255 ms.
- Command-line client, 100 sequential process launches with one call each: 0.707 s total, about 7 ms each; curl took 1.922 s for the same.
- Server latency from Python urllib, 300 sequential new connections: about 279 us per call.
- Memory: server 2.4 MB resident (`ps -o rss`); embedded desktop 25.9 MB and remote desktop 23.4 MB peak (`/usr/bin/time -l`).
- First build times: server 9.7 s, client 54.2 s wall clock (30.4 s user).

**Sample.**

```blood
@derive(http.Api)
@http.api(prefix: "/v1", summary: "Ledger")
pub service LedgerApi {
    @http.get(path: "/accounts", summary: "List accounts")
    fn accounts() -> Vec<ledger.Account> fails { http.Answered }

    @http.get(path: "/accounts/{account}/entries", summary: "List an account's entries, newest first")
    fn entries(
        account: u64,
        from: Option<Day>,
        to: Option<Day>,
        after: Option<u64>,
        limit: Option<u64>,
    ) -> ledger.EntryPage fails { http.Answered }

    @http.post(path: "/accounts/{account}/entries", status: 201, summary: "Add an entry")
    fn add_entry(account: u64, entry: ledger.NewEntry) -> ledger.Entry fails { http.Answered }

    @http.get(path: "/reports/{month}", summary: "Income, spending and categories for a month")
    fn month_report(month: MonthKey) -> ledger.MonthReport fails { http.Answered }

    /// The contract knows the route is a stream; its events are typed by `Change`.
    @http.get(path: "/events", kind: .Sse, summary: "Changes as they happen")
    fn events() -> http.Response
}

// ---- api/bridge.blood (excerpt) ----

/// `@derive(http.Api)` keeps only an error's status, so the error itself is sent as the answer.
priv fn refuse(e: ledger.Error) -> http.Answered {
    http.Answered { answer: http.Response.problem_json(status_of(e), e) }
}

/// The typed error the server sent, or `Unavailable` for anything that is not one of ours.
pub fn from_client(e: http.ClientError) -> ledger.Error {
    match e {
        http.ClientError.Response { status, body, .. } => refusal(status, body),
        http.ClientError.Request { kind, .. } => ledger.Error.Unavailable { detail: std.text.show(kind) },
    }
}

pub layer LedgerRemote(move client: LedgerApi.Client): ledger.Ledger needs { http.Call } {
    fn accounts() -> Vec<ledger.Account> fails { ledger.Error } {
        try { client.accounts()? } catch { e => fail from_client(e) }
    }

// ---- api/api_tests.blood (excerpt) ----

test "a refusal on the server is the same typed error on the client" {
    provide { ledger.Ledger.Memory(ledger.Book.sample()), LedgerApi.Serve, LedgerApi.App, http.Call.Loopback } {
        provide { LedgerRemote(LedgerApi.Client { base: "http://local" }) } {
            let missing = try ledger.Ledger.add_entry(9, new_entry("2026-03-01", "1")?)
            assert missing == .Err(ledger.Error.UnknownAccount { account: 9 })
        }
    }
}
```

