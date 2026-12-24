# Architecture review and remaining work (2026-12-23)

Read-only review by nine agents while batch 3 was still being ported: four inventoried what is left of the Rails app, four critiqued the Blood workspace, and a skeptic checked their claims. The skeptic's review comes first because it corrects several points in the reports below it. Nothing here has been acted on.

## Skeptic's review (read-only; nothing run except `blood guide`)

`BT` = `/Users/abed/Junk/maybe/blood-trial`, `WT` = `/Users/abed/Junk/maybe-worktrees`.

### 1. Claims that are wrong, overstated or stale

- **Web: "HTTP server support is still unevidenced."** `blood guide packages` lists `http`: "HTTP/1.1 and HTTP/2 clients and servers, routing, SSE and WebSockets". It also lists `redis`, `ratelimit`, `cache`, `schedule`, `zip`, `config`, `image` and `otel`. This also corrects Platform's "treat all as unknown" and Domain's "needs a zip writer". Still absent from the list: HTML templating, SMTP, i18n, S3, bcrypt/TOTP, a job queue.
- **Flows: "Stub only: market/lib.blood (a `greet()` function)."** Stale. `WT/port-market/blood-trial/market/` now holds about 700 lines.
- **Effects: "The in-progress worktrees add no new services."** `WT/port-market/.../market/provider.blood:47,65,100` adds `StoredRates`, `RateProvider` and `PriceProvider`. `market.StoredRates` is a fourth rates service.
- **Effects: "no database-backed layer" and "rows computed outside the transaction."** True of main only. `WT/port-materialize/.../store/ledger.blood:160,234` has `StoredPrices` and `StoredRates` layers. `store/materialize.blood:54-73` loads, calculates and writes in one `sql.tx`. The proposed `sync_account` is already written there, inside `store`.
- **Boundaries: "income and sheet use the transfer one."** Income does (`income/statement.blood:54`). Sheet takes `quotes: [transfer.Quote]` as a parameter and builds a private `RateTable` (`sheet/rates.blood`), a fifth pattern.
- **Boundaries: "`Positive` and `NonNegative` refinements", "a refined `Stored` amount type."** Not available. `BT/balance/README.md:344-346` records that a refinement over `decimal.Decimal` is refused ("an aggregate base cannot carry a law yet"). These would be private-field structs with a wrapper method per operation, since Blood has no arithmetic overloads (`BT/notes/blood-traps.md`).
- **Effects: "use `money.Code` everywhere" as mechanical.** It changes behaviour. Raw-text currency comparison is pinned by oracle cases (`BT/transfer/README.md:124-125`).
- **Fidelity options 2 and 3.** "Fix Rails first" contradicts `CLAUDE.md` ("frozen reference: do not change Rails code"). Dual `expected`/`ruby_expected` values contradict "Never edit an expected value". Both need the owner to change the rule first.
- **Shape: "56 controller entries."** That counts top-level directory entries; there are 90 controller files.

Spot-checks that held: the dead `Balance::TrendCalculator` call (`app/models/entry.rb:56`), the six rounding copies, no `entry:` in any `package.blood`, and the fidelity table (`BT/holding/book.blood:81`, `app/models/family/auto_transfer_matchable.rb:68-69`).

### 2. Proposals, rated

**Do now (right after batch 3 merges, before batch 4 copies the patterns):**
- **`core` package, moves only:** `Calendar`, `SCALE`, the account enums, `series.Day`, one `stored()` and `mul_stored()`, the 10^15 limit. Do not switch `i64` dates to `Day` in existing signatures; `BT/balance/README.md:347-353` weighed that cost and declined it.
- **One raw rate-table service** (exact keys, raw decimal), with the balance, money and transfer rules as adapters. Five variants exist and each batch adds one. Prototype on one package first: tape tests run on the VM, which refuses layers holding heap state (`BT/balance/README.md:333-339`, `BT/money/README.md:53`).
- **A thin executable for flow 1.** There are no production callers anywhere yet (`BT/store/README.md` "Toolchain").
- **A fidelity register as documentation only:** one file listing every reproduced bug and every existing divergence. No fixture changes.

**Do at a milestone:**
- Behaviour divergence (dual expectations, `Code` everywhere, tie keys): once decision 1 is made.
- Merging `balance`, `holding` and anchor into `ledger`: after materialize merges and the executable runs. It touches every test.
- Change lists for `transfer.Ledger`: when transfer gets persistence.
- One clock: with the executable. Today the pool reads `std.sys.Clock`, which is why `now` is a parameter (`BT/store/README.md` "Two conventions").
- Concurrent family sync: after a multi-connection store test. Concurrent transactions are untested and `last_server_error` is one slot per pool (`BT/store/README.md` item 8, "Not tested").
- A SQLite or `kv` adapter: only if decision 1 goes native.

**Do not do:**
- Refinement types for rates, amounts or dates. Beyond the aggregate limit, "the checker proves a refined type's rule only over an unsigned base" (`BT/balance/README.md:348`).
- `@derive(sql.Table)` or compile-time schema: it breaks on generated columns (`BT/store/README.md` item 10).
- A `testkit` package: it saves about 60 lines, and cross-package test helpers are unverified.
- `reports` and `intake` groupings: renames that remove no duplication.
- Passwords, API keys, Plaid tokens or TLS-only Postgres in Blood: crypto is "unaudited… Don't use them in production" (`blood guide packages`).

### 3. Three decisions that shape the rest

1. **Drop-in or native core.** `BT/README.md` still calls this "a time-boxed test"; neither was chosen.
   - Drop-in is right if existing databases must keep working with Rails alongside. Bug-for-bug stays, and `store` grows toward 59 tables.
   - Native is right if this becomes a new single-user product. Rails is then only an oracle, and the seven "clearly wrong" behaviours can be fixed.
2. **Who serves UI and auth.**
   - Rails front end over shared Postgres: right while templating, sessions, mail and audited crypto are missing. It needs Blood to read Rails-written rows (untested, `BT/store/README.md`) and a locking story (`app/models/sync.rb:85`).
   - Blood `http` JSON API: right only if the owner accepts rebuilding 305 templates and a deployment with no auth or a TLS proxy.
   - `ui`: right only if the product becomes a desktop app.
3. **Reports in memory or in SQL.** Income and sheet are pure functions over loaded rows; Rails aggregates in SQL.
   - In memory is right at personal scale and for database independence.
   - SQL is right for drop-in with pagination. Search then belongs in `store`.

### 4. Recommended order

- **Batch 4, consolidation, no new domain:** merge batch 3, then `core`, rates, the flow-1 executable, and one test reading Rails-written rows. Expect conflicts: every worktree edits `ci.sh` and `workspace.blood`.
- **Batch 5, write path:** transactions rows, enrichment locks, accounts, categories/tags/merchants, the `csvimport.Plan` writer, and valuation, trade and security inserts. This completes flows 1, 3 and 4.
- **Batch 6:** security resolver, market data over real `http` (public data, so the TLS risk is bounded), single-connection in-process sync, data export.
- **Do not port:** Stripe and trials, impersonation, invite codes, Doorkeeper and mobile devices, the demo generator, Sidekiq web, `Rails.cache` keys, Intercom/Skylight, AI chat. Defer Plaid indefinitely (about 2,120 lines, needs secrets and TLS).

### 5. What no reviewer covered

- **Tenant isolation.** `store.Account.find(id)` takes no family (`BT/store/accounts.blood:44`). Rails' own cross-family bug (`BT/csvimport/README.md` finding 1) shows the risk. A required family service would make such queries unwritable, and it is cheapest to add before batch 5.
- **Time zone.** `Calendar.Utc` (`BT/balance/calendar.blood:16`) is the only real clock. Rails uses the family's zone (`app/controllers/concerns/localize.rb:17`) and New York for market data (`app/models/market_data_importer.rb:121`), so "today" differs for part of each day.
- **Toolchain.** The workspace is pinned to 0.0.19 with "no back-compat before 1.0" (`BT/notes/blood-workflow.md`). No upgrade has been rehearsed, and the cost grows per package.
- **Schema.** Platform's "no schema story" is partly outdated: port-materialize checks its DDL against Rails (`WT/port-materialize/blood-trial/fixtures/materialize_schema.json`).

---

# Reviewer reports (unedited; see the skeptic's corrections above)

## Remaining work: domain
## Remaining domain logic to port (read-only inventory)

Paths are relative to `/Users/abed/Junk/maybe/app/models/` unless absolute. Line counts are raw `wc -l`.

**Caveat on scope:** I inferred which Ruby files the eight in-progress ports cover from the worktree names and their untracked files (`/Users/abed/Junk/maybe-worktrees/port-*/blood-trial/`), not from their specs, which don't exist yet. `port-budget`, `port-rules` and `port-search` have only oracle scripts and fixtures so far, no Blood package.

Excluded as ported or in progress: `lib/money*`, `balance/*`, `holding/*`, `transfer*`, `family/auto_transfer_matchable.rb`, `series.rb`, `period.rb`, `trend.rb`, `import*`, `*_import.rb`, `account/{anchorable,reconcileable,*_manager}.rb`, `income_statement*`, `balance_sheet*`, `rule*`, `budget*`, `market_data_importer.rb`, `*/importer.rb` for rates and prices, `transaction/search.rb`, `entry_search.rb`.

### Essential for a usable app

| # | Cluster | Lines | Kind | Size | Why |
|---|---|---|---|---|---|
| 1 | Accounts and accountables | ~740 | DB-bound, small pure core | Medium | Mostly static tables, plus two state machines |
| 2 | Entry CRUD and Enrichable | ~530 | DB-bound | Medium | Locking semantics are subtle; everything else writes through them |
| 3 | Categories, tags, merchants | ~190 | DB-bound | Small | Simple validations and defaults |
| 4 | Sync state machine and syncers | ~460 | DB-bound, needs a job runner | Large | Concurrency, parent/child finalisation, no job queue in Blood yet |
| 5 | Family, user, session, invitation | ~580 | DB-bound | Medium | Logic is thin, but needs password hashing, TOTP and tokens |
| 6 | Provider layer and Synth | ~690 | External (HTTP) | Medium | Needs an HTTP client and JSON; maps to a Blood service |
| 7 | Securities resolver and health checker | ~275 | Pure ranking over DB and provider | Small–medium | Resolver ranking is pure and fixture-friendly |

1. **Accounts** — `account.rb` (163), `concerns/accountable.rb` (94), nine type files (`depository.rb` … `vehicle.rb`, 285 in all, with SUBTYPES, classification, icon, colour), `address.rb`, `measurement.rb`, `account/linkable.rb`, `account/activity_feed_data.rb` (85). Includes the AASM status machine, `create_and_sync`, `current_holdings` (DISTINCT ON SQL), `balance_type`, and the `Accountable.balance_money` SQL sum. Depends on store, anchors, sync.
2. **Entries** — `entry.rb` (99), `entryable.rb`, `transaction.rb`, `transaction/transferable.rb`, `trade.rb`, `trade/create_form.rb` (111), `valuation.rb`, `valuation/name.rb` (57), `concerns/enrichable.rb` (91), `data_enrichment.rb`. Covers `bulk_update!`, the valuation-per-day uniqueness rule, the 30-year minimum date, `sync_account_later`, and the jsonb `locked_attributes` with its `?|` scope. The rules port and Plaid both depend on Enrichable.
   - `entry.rb:56` calls `Balance::TrendCalculator`, which exists nowhere under `app/` or `lib/`. It is a dead reference.
3. **Categories, tags, merchants** — `category.rb` (129: two-level hierarchy, default set, colours), `tag.rb`, `tagging.rb`, `merchant.rb`, `family_merchant.rb`, `provider_merchant.rb`.
4. **Sync** — `sync.rb` (197), `concerns/syncable.rb` (73), `account/syncer.rb`, `family/syncer.rb`, `*/sync_complete_event.rb`, `balance_sheet/sync_status_monitor.rb`, plus `/Users/abed/Junk/maybe/app/jobs/sync_job.rb` and `sync_cleaner_job.rb`. Has row locks, window expansion, stale cleanup, Turbo broadcasts and Sentry calls. This is the orchestrator that ties the materialisers, market data and transfer matching together.
5. **Identity** — `family.rb` (120), `user.rb` (211: `has_secure_password`, MFA via rotp, email change, deactivate and purge, profile image), `session.rb`, `invitation.rb`, `invite_code.rb`, `current.rb`. The cache-key logic in `family.rb` is Rails-specific. A single-user self-hosted build could cut this cluster sharply.
6. **Providers** — `provider.rb`, `provider/registry.rb` (104), `provider/*_concept.rb`, `provider/synth.rb` (250), `exchange_rate/provided.rb`, `security/provided.rb` (112), `security.rb`. The market port in progress presumably stubs this boundary.
7. **Securities** — `security/resolver.rb` (156: exact match, then close match ranked by country and exchange, with an offline fallback) and `security/health_checker.rb` (120: failure counter, converts a security to offline). Used by trade forms, Plaid and CSV trade import.

### Optional

| # | Cluster | Lines | Kind | Size | Why |
|---|---|---|---|---|---|
| 8 | Plaid | ~2,120 | External plus DB | Large | No Blood SDK; many processors |
| 9 | OpenAI auto-categorise and merchant detection | ~655 | External (LLM) | Medium | Prompt and JSON-schema plumbing |
| 10 | AI assistant and chat | ~1,000 | External, streaming | Medium–large | Streaming, tool-call loop, broadcast |
| 11 | Data export and reset | ~280 | DB-bound | Small–medium | Needs a zip writer; reset is trivial |
| 12 | Settings | 10 | DB key-value | Small | Four fields |
| 13 | External API auth | ~150 | DB-bound | Small | Only if `/api/v1` is kept |
| 14 | Hosted mode: Stripe and trials | ~280 | External | Medium | Managed mode only |
| 15 | Impersonation, GitHub, Semver | ~110 | Mixed | Small | Support tooling and upgrade notice |
| 16 | Demo generator and rake tasks | ~1,250 + 718 | DB-bound | Large | Bulk; replaceable by fixtures |
| 17 | Import leftovers | part of `import.rb` | DB-bound | Small–medium | Status machine, templates, revert |

8. **Plaid** — `plaid_item*` (393), `plaid_account*` (1,323, of which `plaid_account/transactions/category_taxonomy.rb` is 461 lines of data), `plaid_entry/processor.rb` (95), `family/plaid_connectable.rb`, `provider/plaid.rb` (212), `provider/plaid_sandbox.rb`.
   - The pure, fixture-friendly parts are `plaid_account/transactions/category_matcher.rb`, `plaid_account/type_mappable.rb` and `plaid_account/investments/balance_calculator.rb`.
   - Without Plaid, the app is manual entry plus CSV import.
9. **OpenAI** — `provider/openai*` (475), `family/auto_categorizer.rb` (83), `family/auto_merchant_detector.rb` (98). Feeds two of the rule actions (`rule/action_executor/auto_*.rb`).
10. **Assistant and chat** — `assistant*` (824), `chat.rb`, `message.rb`, `*_message.rb`, `tool_call*`. The four `assistant/function/get_*.rb` files are thin wrappers over income statement, balance sheet and search, so they come cheaply once those land.
11. **Export and reset** — `family/data_exporter.rb` (238: four CSVs plus NDJSON, zipped), `family_export.rb`, `/Users/abed/Junk/maybe/app/jobs/family_reset_job.rb`. CSV and NDJSON generation is pure and oracle-testable.
12. **Settings** — `setting.rb`.
13. **API auth** — `api_key.rb` (94), `mobile_device.rb` (55).
14. **Hosted mode** — `family/subscribeable.rb` (80), `subscription.rb`, `provider/stripe*` (133), `/Users/abed/Junk/maybe/lib/tasks/stripe.rake`. The trial-date arithmetic is pure.
15. **Support tooling** — `impersonation_session*.rb`, `provider/github.rb`, `/Users/abed/Junk/maybe/lib/semver.rb`.
16. **Demo and tasks** — `demo/generator.rb` (1,219), `demo/data_cleaner.rb`, `/Users/abed/Junk/maybe/lib/tasks/*.rake`.
17. **Import leftovers** — `/Users/abed/Junk/maybe/blood-trial/csvimport/README.md` (line 75) says the status machine, templates, revert and option lists are not ported.

### Suggested order
- Do 2, then 1, then 3 next: they are the write path that every finished calculator needs.
- Then 7 and the pure parts of 6.
- Then 4, which needs a decision on job running first.
- 5 is the largest non-financial gap, and it depends on crypto primitives being available in Blood, which I did not check.

---

## Remaining work: web
## Web layer inventory and UI options for a Blood rebuild

Counts come from `find`/`grep`/`wc` on `/Users/abed/Junk/maybe` (branch `port-batch-3`). Route counts are declaration lines in `config/routes.rb`, not expanded routes (`rails routes` was not run).

### 1. Inventory

| Area | Size | What it does | What a non-Rails backend must provide |
|---|---|---|---|
| Routes, `config/routes.rb` | 277 lines; about 97 web declarations, 23 under `api/v1`, 11 webhooks/root; mounts Lookbook and Sidekiq::Web | REST resources plus `settings`, `category`, `transactions` namespaces | Router with nested resources, method override, path helpers |
| Controllers, `app/controllers` excluding `api/` | 82 files, 3,389 lines (8 more files in `api/`) | Thin CRUD; 15 files respond with `turbo_stream`; 15 Pagy references | Request parsing, strong params, sessions, CSRF, flash, redirects, pagination |
| Controller concerns, `app/controllers/concerns` | 16 files, 551 lines | `authentication`, `impersonatable`, `invitable`, `onboardable`, `self_hostable`, `feature_guardable`, `localize`, `periodable`, `auto_sync`, `breadcrumbable`, `notifiable`, `store_location`, `stream_extensions`, `accountable_resource`, `entryable_resource`, `restore_layout_preferences` | Middleware chain: auth, MFA, locale, feature gates, period parsing |
| Views, `app/views` | 325 files, 11,145 lines; 305 `.html.erb`, 5 `.turbo_stream.erb`, 8 `.json.jbuilder`. Largest: transactions 22, accounts 19, layouts 19, settings 18, shared 15, imports + import 24, doorkeeper 12, chats 12, budgets + budget_categories 20 | All HTML; 11 layouts | Template engine with partials, layouts, escaping; or replacement by a client |
| Components, `app/components` | 42 files, 1,840 lines (22 rb, 16 erb, 4 js): `DS/` (alert, button, dialog, disclosure, link, menu, tabs, toggle, tooltip, filled_icon) and `UI/account*` | Design-system ViewComponents | Component abstraction with slots/variants |
| Helpers, `app/helpers` | 12 files, 1,890 lines, including `styled_form_builder.rb` (138) and `application_helper.rb` (123) | Form builder, icon helper, formatting | Form helpers, money/date formatting |
| JavaScript, `app/javascript` | 45 files, 3,203 lines; 38 Stimulus controllers plus `rule/` (2) and 3 component controllers. D3: `time_series_chart_controller.js` 570, `sankey_chart_controller.js` 203, `donut_chart_controller.js` 168. 50 pins in `config/importmap.rb` | Interactivity; charts read server-rendered data attributes | Asset serving and import map; the same `data-*` JSON for charts |
| Tailwind, `app/assets/tailwind` | 1,179 lines; `maybe-design-system.css` 445 plus 5 util files (391) | Functional tokens | Tailwind build step; backend-agnostic |
| Turbo | 43 `turbo_frame_tag` uses in 37 files; 21 files touch `turbo_stream`; broadcasts in `app/models/{sync,chat,message}.rb`, `account/sync_complete_event.rb`, `family/sync_complete_event.rb`, `plaid_item/sync_complete_event.rb`, `assistant/broadcastable.rb`, `app/components/UI/account/activity_*.rb`; subscriptions in `app/views/chats/show.html.erb` and `layouts/shared/_htmldoc.html.erb`; `app/channels/application_cable/` | Partial updates, live sync and chat pushes | Frame-aware responses, turbo-stream MIME, an Action Cable-compatible WebSocket with signed stream names, or a replacement push channel |
| Mailers, `app/mailers` | 4 classes, 6 templates (password reset, invitation, email confirmation) | Transactional mail | SMTP client plus templating |
| i18n, `config/locales` | 173 files, 26,584 lines; 117 files in `defaults/`, 42 view directories with about 1,013 lines of `en.yml`; 613 `t(` calls in views/components; locale switch in `concerns/localize.rb` | Family locale, mostly rails-i18n defaults | Lookup with interpolation, pluralisation, date/number formats |

Also: 10 system test files in `test/system` drive this layer.

### 2. What the Blood documents state

- `blood guide ui`: `pkg/ui` "builds desktop/iOS/Wasm windows"; Web entry is `ui.App<Msg>` via `ui.web.Surface<Msg>`. The model is `draw`/`on` with groups and leaves (`text`, `button`, `field`, `editor`, `image`, `canvas`, `rect`), `ui.Style`, and a `ui.kit` of four widgets (`switch`, `segments`, `field`, `rolling_number`). The guide never mentions HTML, DOM, CSS, URLs, routing, forms posting to a server, or accessibility on web beyond "Never write ... `sh.a11y_*`".
- `blood-trial/notes/blood-traps.md`: "No `String`/`Substring`", full paths for `ws` among others (the only hint that a WebSocket package exists), unseeded maps unsafe for hostile keys.
- `blood-trial/notes/blood-workflow.md`: a dep example `Dep { name: "http", source: .Blood, caps: [.Clock, .Fs, .Net] }` and a module path `bench.everyday.todobackend.main`; crypto and TLS are "not for production"; "no back-compat before 1.0".
- `blood-trial/notes/blood-data.md`: `std.json` with `@derive(std.Json)` (API not read); `pg` TLS unaudited.
- `blood-trial/notes/blood-ffi.md`: cdylib/staticlib with C headers; wasm32 targets listed for cdylib; Ruby embedding "NOT STATED".
- None of these documents describes an HTTP server API, an HTML template engine, sessions, cookies, CSRF, mail, or i18n. All four notes are marked "Unverified against a running toolchain".

### 3. Options

**A. Server-rendered HTML from Blood**
- For: keeps Stimulus, D3, Tailwind and Turbo frames (roughly 4,400 lines of JS/CSS) untouched; an `http` package name appears in `blood-workflow.md`.
- Against: no document shows an HTTP server API or any templating; 305 ERB templates, 42 component files and 1,890 helper lines would need rewriting on string facilities the traps note describes as `str`/`Bytes` only; sessions, CSRF, mail and i18n are undocumented; TLS is unaudited.

**B. Blood HTTP JSON API, existing JS/CSS reused**
- For: `@derive(std.Json)` is documented; the 8 jbuilder templates and `api/v1` already define a JSON shape; D3 controllers consume data, not markup.
- Against: the current frontend is not a JSON client. HTML is produced server-side (Convention 3 in `CLAUDE.md`), so the 305 templates must be rebuilt as a client anyway; "reuse" covers CSS and charts, not most Stimulus controllers that decorate server HTML. HTTP server support is still unevidenced.

**C. Blood's `ui` / `ui.web` toolkit**
- For: documented and first-party; one codebase for desktop, iOS and Wasm; `canvas` leaf for charts; headless test support (`ui.FakeShell`, `ui.Window.headless`).
- Against: the guide describes windows drawn by Blood, not HTML; nothing on URLs, deep links, browser forms, SEO or web accessibility; the kit has four widgets against a design system of ten components; the Tailwind system, D3 charts and all templates would be discarded; how a Wasm client reaches the database or a backend is not stated.

**D. Thin non-Blood frontend (Rails or other) over Blood core**
- For: matches what exists, since ported packages are libraries with fixtures from Rails; auth, Doorkeeper, mail, i18n and Turbo broadcasts stay on tested code; `blood-ffi.md` documents cdylib export with headers.
- Against: Ruby loading a Blood cdylib is "NOT STATED"; exports cannot `fail` and "return zero on trap"; the alternative, a separate Blood process, again needs the undocumented HTTP layer or sharing Postgres; two runtimes remain to deploy.

### 4. Gaps in this evidence

- Only `blood guide ui` and the four notes were consulted, as instructed. An `http` or `ws` guide topic may exist and would change options A, B and D; no check was made.
- Nothing here was run against the toolchain.

---

## Remaining work: platform
## Platform and cross-cutting inventory (Rails side; none of it ported or in progress)

All paths are under `/Users/abed/Junk/maybe`. Sizes are line counts from `wc -l`. "Byte-compatible" means the format Blood must read to take over an existing database. Format details for Rails/Doorkeeper/bcrypt internals (marked *) are from my knowledge of those libraries, not verified in this repo.

**What the Blood docs say is unsafe or absent**
- TLS and crypto: "early pre-alpha and unaudited. Do not use them in production" (`blood-trial/notes/blood-data.md:19`, `blood-trial/notes/blood-workflow.md:70`, `blood-trial/store/README.md` "Not tested"). This covers Postgres TLS and SCRAM, and by extension everything below that needs bcrypt, HMAC, AES-GCM or SHA-256.
- Untested in the store: more than one connection, concurrent transactions, pool exhaustion, data written by Rails (`blood-trial/store/README.md` "Not tested").
- `sql.Error` is coarse, with one shared `last_server_error` slot per pool; no connect hook or `search_path`; `sql.migrate` shares a table name with Rails (`blood-trial/store/README.md` items 4, 8, 11).
- Unseeded `Map`/`Set` are not HashDoS-safe; `std.SecureMap` is needed for request-derived keys (`blood-trial/notes/blood-traps.md`).
- The notes name an `http` package only as a dependency example (`blood-trial/notes/blood-workflow.md:22`). They say nothing on an HTTP server, cookies, templates, SMTP, Redis, S3, job queues or image processing; treat all as unknown.

**1. Web auth and sessions** (~900 lines)
- `app/controllers/concerns/authentication.rb` (67): a signed permanent cookie `session_token` holds a `sessions.id` UUID; `Session.find_by(id:)` on every request.
- `app/models/user.rb` (211): `has_secure_password`; TOTP via ROTP with 15 s drift; backup codes; `generates_token_for` password reset (15 min) and email confirmation (1 day).
- Controllers: sessions 34, registrations 82, password_resets 44, passwords 18, mfa 56, email_confirmations 18, invitations 60, impersonation_sessions 58. Mailers: 39 lines in `app/mailers/`.
- `app/models/invitation.rb` (37): `SecureRandom.hex(32)` token stored in plaintext, 3-day expiry.
- Impersonation: `app/models/impersonation_session.rb` (39) plus an audit row per request in `app/controllers/concerns/impersonatable.rb` (21).
- Security-critical: all of it. `users.otp_secret` and `otp_backup_codes` are plaintext columns (`db/schema.rb:789-791`), so no decryption is needed, but reads must be guarded.
- Byte-compatible: `users.password_digest` (bcrypt `$2a$`*); TOTP is RFC 6238 SHA-1 with a base32 secret*. Cookies and reset tokens derive from `SECRET_KEY_BASE`*; simplest is to invalidate them and force re-login.

**2. Current attributes**
- `app/models/current.rb` (20): `session`, `user_agent`, `ip_address`; `user` returns the impersonated user if an impersonation is active, else the session user; `family` delegates to it.
- Critical: every tenant scope hangs off `Current.family`. In Blood this fits a `needs { ... }` service rather than a global.

**3. External API** (~1,100 lines plus 546 of Doorkeeper config)
- `app/controllers/api/v1/`: base 279, auth 210, transactions 327, chats 84, accounts 59, messages 55, test 47, usage 38.
- `base_controller.rb` tries an OAuth Bearer token first, then the `X-Api-Key` header.
- `config/initializers/doorkeeper.rb`: PKCE forced, 1-year tokens, refresh tokens, `hash_token_secrets`, `hash_application_secrets`, scopes `read` and `read_write`.
- `app/models/api_key.rb` (94) and `app/models/mobile_device.rb` (55): one OAuth application per device.
- Rate limiting: `config/initializers/rack_attack.rb` (10/min on `/oauth/token`; 100/h managed and 10,000/h self-hosted per token) and Redis-backed `app/services/api_rate_limiter.rb` (95).
- Byte-compatible: `oauth_access_tokens.token` and `refresh_token` are SHA-256 hex of the plaintext*; `oauth_applications.secret` is hashed too. `api_keys.display_key` is ActiveRecord deterministic encryption.

**4. ActiveRecord encryption**
- Two columns: `api_keys.display_key` (`app/models/api_key.rb:5`) and `plaid_items.access_token` (`app/models/plaid_item.rb:7-9`).
- The Plaid column is encrypted only when Rails credentials hold the keys. A self-hosted instance that gets its keys from env vars or `SECRET_KEY_BASE` (`config/initializers/active_record_encryption.rb`) stores Plaid tokens in plaintext. Blood must handle both cases.
- Byte-compatible and the hardest item: API key lookup is by ciphertext equality, so Blood must reproduce Rails' deterministic AES-256-GCM envelope and key derivation exactly*, on crypto the docs call unaudited. The alternative is to revoke and reissue all API keys at migration.

**5. ActiveStorage**
- Four attachments: `account.logo`, `plaid_item.logo`, `user.profile_image` (two WebP variants via libvips), `family_export.export_file`.
- Backends: Disk, S3, Cloudflare R2 (`config/storage.yml`). Three tables (`db/schema.rb:61-75`).
- Byte-compatible: `active_storage_blobs.key` and the on-disk layout*. Signed URLs expire in 7 days and can be reissued.

**6. Background jobs**
- 17 files, 172 lines in `app/jobs/`; all are thin wrappers around model methods.
- Sidekiq: 5 weighted queues (`config/sidekiq.yml`); 3 cron entries (`config/schedule.yml`: market data on weekdays at 22:00, sync cleanup hourly, security health check).
- Mailers also go through the queue (`config/environments/production.rb:77`).
- Sidekiq web uses basic auth with default credentials `maybe`/`maybe` (`config/initializers/sidekiq.rb`).
- No data compatibility needed beyond draining Redis before cutover.

**7. Caching**
- 11 `Rails.cache` call sites, over Redis (`config/environments/production.rb:73`).
- Keys come from `Family#build_cache_key` (`app/models/family.rb:96`): family id, name, latest sync time, `accounts.maximum(:updated_at)`.
- Users: `app/models/balance_sheet/*.rb`, `app/models/income_statement.rb`, `app/models/transaction/search.rb`, `app/models/account/chartable.rb`.
- Nothing to keep compatible; a rebuild could drop the cache at first.

**8. Configuration**
- 70 distinct env var names in `app`, `config`, `lib`.
- Mode switch: `SELF_HOSTED` or `SELF_HOSTING_ENABLED` (`config/application.rb:30`).
- `app/models/setting.rb` (10): rails-settings-cached rows in the `settings` table; Synth and OpenAI keys are stored in plaintext there.
- `config/credentials.yml.enc` needs `RAILS_MASTER_KEY`.
- `app/controllers/concerns/self_hostable.rb` (43) redirects every request if Redis is down.

**9. Schema** (`db/schema.rb`, 879 lines; 199 migrations)
- 59 tables; UUID primary keys via `gen_random_uuid()` except the three OAuth tables and `settings`.
- One enum (`account_status`); extensions `pgcrypto` and `plpgsql`.
- 5 stored generated columns: `accounts.classification` (line 32) and four on `balances` (lines 128-131).
- 113 indexes, 30 unique, 3 partial (lines 437, 439, 806); 52 foreign keys, 4 with `on_delete`.
- The store already reads the generated balance columns but covers only `accounts`, `entries`, `balances` (`blood-trial/store/README.md`). Rails owns migrations; Blood has no schema story yet.

**10. Deployment**
- `Dockerfile`: Ruby 3.4 slim, libvips, non-root uid 1000, port 3000.
- `compose.example.yml`: web, worker (Sidekiq), Postgres 16, Redis; it ships a default `SECRET_KEY_BASE` and sets `RAILS_FORCE_SSL` false.
- `blood-trial/Dockerfile` is a CI toolchain image only.

**11. Observability**
- Sentry with 25% tracing and Vernier profiling (`config/initializers/sentry.rb`); Logtail or STDOUT with request-id tags (`config/environments/production.rb:51-65`); Skylight, rack-mini-profiler, Intercom (`Gemfile:38-44,70`).
- Parameter filter list for logs: `config/initializers/filter_parameter_logging.rb`.

**Not checked:** `app/controllers/webhooks_controller.rb` (Stripe and Plaid signature verification), ActionCable, CSP, and whether a running database matches `db/schema.rb`.

---

## Remaining work: flows
## End-to-end flow trace: Rails vs. the Blood port (read-only; nothing run or changed)

Paths: Rails under `/Users/abed/Junk/maybe/app/`, Blood under `/Users/abed/Junk/maybe/blood-trial/` (BT), worktrees under `/Users/abed/Junk/maybe-worktrees/` (WT). Status key: P = ported in BT, IP = in a worktree, NS = not started.

**What the eight in-progress worktrees hold right now (all uncommitted, per `git status`):**
- Real code: `WT/port-materialize/blood-trial/store/{materialize,ledger,holdings}.blood`, `WT/port-anchors/blood-trial/anchor/`, `WT/port-income/blood-trial/income/`, `WT/port-sheet/blood-trial/sheet/`.
- Stub only: `WT/port-market/blood-trial/market/lib.blood` (a `greet()` function).
- Fixtures and oracle scripts only, no package yet: port-rules, port-budget, port-search.

**Things missing in every flow:**
- No job or sync runner. `models/concerns/syncable.rb`, `models/sync.rb` and `jobs/*` are NS.
- No family, user, category, merchant or tag tables. `BT/store/schema.blood` has accounts, entries and balances; the port-materialize copy adds valuations, securities, security_prices, exchange_rates, trades and holdings.
- No `transactions` table. `store.Entry.insert` (`BT/store/entries.blood:36`) writes the `entries` row without `entryable_id`.
- No HTTP client code in any package.
- transfer, anchor, income and sheet are pure functions over in-memory values with no database loaders: `BT/transfer/README.md` says so for transfer, and a grep for `sql.Db` in the three worktree packages found nothing.

### 1. Manual account, transaction, dashboard
1. `controllers/concerns/accountable_resource.rb#create` → `Account.create_and_sync` (`models/account.rb:58`): NS.
2. `Account::OpeningBalanceManager`: IP (`WT/port-anchors/.../anchor/opening.blood`).
3. `sync_later` → `Sync#perform`: NS.
4. `Account::Syncer#perform_sync` (`models/account/syncer.rb`): IP as `sync_account` (`WT/port-materialize/.../store/materialize.blood:38`), which leaves out `Account::MarketDataImporter` (NS; Rails rescues its errors).
5. `Balance::Materializer`: P for balances (`BT/store/balances.blood:155`); IP with holdings and loading from the database.
6. `Holding::ForwardCalculator` and `Balance::ForwardCalculator`: P (`BT/holding`, `BT/balance/forward`).
7. `perform_post_sync` → `Family::AutoTransferMatchable`: P in memory (`BT/transfer/matching.blood`); database side NS.
8. `TransactionsController#create` → `Entry#sync_account_later`: entry row P, `Transaction` row NS.
9. `PagesController#dashboard` → `BalanceSheet`, `Balance::ChartSeriesBuilder`, `Account::Chartable`: IP (`WT/port-sheet/.../sheet/{balance_sheet,chart}.blood`).
10. `Period`, `Series`, `Trend`: P (`BT/series`). `IncomeStatement`: IP.

**Missing:** merge port-materialize, port-anchors and port-sheet; add store writes for anchor results (valuations); add store loaders that turn accounts and balances into `sheet.Account` and `sheet.History`; add one driver function that calls these in order.

### 2. Plaid link and sync
`WebhooksController#plaid` → `PlaidItem::WebhookProcessor` → `PlaidItem::Syncer` → `PlaidItem::Importer`, `PlaidAccount::Importer`, `Provider::Plaid` → `PlaidAccount::Processor` (transactions, investments, liabilities, `PlaidEntry::Processor`, `Security::Resolver`): all NS.

Then per-account syncs:
- `Balance::ReverseCalculator` and `Holding::ReverseCalculator`: P.
- Reverse materializing: IP.
- `Account::CurrentBalanceManager`: IP (`anchor/current.blood`).
- Transfer matching: P in memory.

**Missing:** HTTP and JSON client, webhook verification, plaid_items and plaid_accounts tables, every processor, security resolution, the sync tree. This is the furthest flow.

### 3. CSV import
- `Import` parse, configure, clean, mappings, dry run and the records to write: P (`BT/csvimport/{table,row,mapping,plan}.blood`).
- `TransactionImport#import!` (`models/transaction_import.rb:2`), i.e. the database writes: NS (`BT/spec/import.md` title: "up to the database writes").
- `ImportJob` and `family.sync_later` (`models/import.rb:70`): NS.
- `Family::Syncer`: applying rules IP/NS, account syncs IP.

**Missing:** a store writer for `csvimport.Plan` (accounts, entries with transactions, categories, tags), then a loop over `sync_account`.

### 4. Investment trades to holdings and balances
- `TradesController#create` → `Trade::CreateForm` (`models/trade/create_form.rb`): NS.
- `Security::Resolver`: NS.
- `Account::MarketDataImporter`: NS.
- `Holding::Materializer` with `Holding::ForwardCalculator`, `Holding::PortfolioCache`, `Holding::Gapfillable`: calculation P (`BT/holding`); persistence IP (`store/holdings.blood`, `load_trades` and `load_prices` in `store/ledger.blood`).
- `Balance::Materializer`: P / IP.

**Missing:** merge port-materialize; add inserts for trade and security rows. Prices can be seeded by hand.

### 5. Nightly market data
`config/schedule.yml` → `ImportMarketDataJob` → `MarketDataImporter` (`models/market_data_importer.rb`) → `ExchangeRate::Importer`, `Security::Price::Importer` → `Provider::Synth`.
- Importers: IP in name only (stub above).
- Provider and scheduler: NS.

**Missing:** the whole market package, an HTTP client for Synth, upserts for rates and prices (the tables exist only in port-materialize's schema).

### 6. Rule created and applied
`RulesController#create` and `#apply` → `Rule#apply_later` → `RuleJob` → `Rule#apply` → `Rule::Registry::TransactionResource`, `Rule::ConditionFilter::*`, `Rule::ActionExecutor::*`.
- Engine: IP, fixtures only (`WT/port-rules/blood-trial/fixtures/rules.json`).
- `AutoCategorize` and `AutoDetectMerchants` executors need `Provider::Openai`: NS.

**Missing:** the rules package itself; rules, conditions and actions tables; transactions, categories, merchants and tags tables; enrichment locks.

### 7. Budget and income statement
`BudgetsController#show` → `Budget.find_or_bootstrap` → `Budget#sync_budget_categories` → `IncomeStatement` (`Totals`, `FamilyStats`, `CategoryStats`, which are SQL in Rails) → `Period`.
- Income statement: IP as pure functions (`WT/port-income/.../income/statement.blood:93,109`).
- Budget: IP, oracle script only (`WT/port-budget/blood-trial/tools/oracle/budget.rb`).
- `Period`: P.

**Missing:** the budget package; transactions and categories tables with a loader into `income.Transaction`; budgets tables.

### 8. AI chat message
`Chat.start!` → `UserMessage#request_response_later` → `AssistantResponseJob` → `Assistant#respond_to` → `Assistant::Responder` → `Provider::Openai` (`ChatStreamParser`) → `Assistant::FunctionToolCaller` → `Assistant::Function::{GetAccounts,GetBalanceSheet,GetIncomeStatement,GetTransactions}` → `Assistant::Broadcastable`: all NS.

Only the data behind three of the functions is IP (sheet, income, search).

**Missing:** OpenAI streaming client, chats and messages tables, tool-call loop, JSON renderers.

### Closest to working end to end: flow 1
For a cash account, the middle of flow 1 already runs against real PostgreSQL in `main`: insert account, insert entries, run the forward calculator, materialize, read balances back. The test at `BT/store/ledger_tests.blood:217` ("materialize upserts the calculator's rows, purges stale ones and updates the account") covers it.

The uncommitted worktrees supply the two ends:
- Front: the opening anchor (port-anchors) and `sync_account` (port-materialize).
- Back: balance sheet and chart series (port-sheet).

What remains is glue, with no new domain logic: valuation writes, loaders into `sheet`, and a driver. The transactions row is only needed once flows 6 and 7 are wanted.

Flow 4 is second and shares the same glue, plus trade and security inserts. Flow 3 is third, needing the `Plan` writer.

---

## Architecture lens: boundaries
## Package boundaries and shared vocabulary — blood-trial

All paths are under `/Users/abed/Junk/maybe/blood-trial/` unless they start with `port-`, which are under `/Users/abed/Junk/maybe-worktrees/` (in progress, read but not merged). Nothing was run or changed.

### Duplication found

**Exchange rate type: 3 definitions, 3 validation rules**
- `balance/rates.blood`: `Rate` must be > 0 (`NonPositiveRate`); `Rate.convert` rounds to 4 places, half away from zero.
- `money/exchange.blood`: `Rate` must be >= 0 (`NegativeRate`), has `Rate.ONE`; the product is not rounded.
- `transfer/rates.blood`: a bare `decimal.Decimal`, any sign. Its header comment says the other two "refuse negative rates and ignore letter case, and the matching query does neither".

**Rate-lookup service: 3 services, 3 `Quote` structs**
- `balance.ExchangeRates.find(str, str, i64)`: case-insensitive codes, linear scan.
- `money.Rates.find(Code, Code, std.time.Date)`: has `Empty`, `Fixed` and `Memory` layers.
- `transfer.ExchangeRates.find(str, str, i64)`: exact codes, map index.
- In progress, the split spreads: `port-income/.../income/statement.blood` and `port-sheet/.../sheet/balance_sheet.blood` use the transfer one. `port-materialize/.../store/ledger.blood` adds a `StoredRates` layer for the balance one, and `store/materialize.blood` also provides `money.Rates.Memory`, so one database table feeds two services.

**Calendar/today: 2 definitions**
- `balance/calendar.blood`: service `Calendar.today() -> i64`, with `Fixed` and `Utc` layers. `holding`, `csvimport`, anchor, sheet and store all use it.
- `money/exchange.blood`: free function `today() -> std.time.Date needs Clock`, which bypasses the service.

**Date: 5 representations**
- Raw `i64` day numbers in `balance`, `holding`, `transfer` and `csvimport`.
- `series.Day` (`series/day.blood`), the only one with ordering and calendar arithmetic.
- `std.time.Date` in `money`.
- `store.Date`, wrapping `pg.Date` (`store/types.blood`).
- Private `CivilDay` in `csvimport/date_format.blood`.
- Conversions are done ad hoc: `holding/book.blood:88`, `holding/metrics.blood:28`, and `port-anchors/.../anchor/ledger.blood:107` (wraps `Calendar.today()` into `series.Day`).

**Account kind and classification: one enum, 5+ account structs**
- `AccountKind`, `Classification` and `Composition` exist once (`balance/account.blood`) and are reused. This is the best-shared vocabulary in the workspace.
- `Account` structs: `balance.Account` (kind + currency `str`), `holding.Account` (currency `money.Code`, `holding/ledger.blood`), `transfer.Account` (`transfer/account.blood`), `store.Account` (`accountable_type` and `classification` as `Option<str>`, never parsed to the enum, `store/accounts.blood`), plus in-progress `anchor.Account` and `sheet.Account`.
- `AccountStatus` lives in `transfer` and sheet/income import it from there.
- In-progress `income.Classification { Income, Expense }` reuses the name of `balance.Classification`.

**Entry and transaction rows: 6+**
- `balance.Entry`, `balance.Holding` (`balance/ledger.blood`).
- `store.Entry`, `store.NewEntry` (`store/entries.blood`).
- `transfer.Transaction`, `transfer.NewTransaction` (`transfer/transaction.blood`, `transfer/draft.blood`).
- `csvimport.TransactionDraft`, `TradeDraft` (`csvimport/plan.blood`).
- `holding.Trade` (`holding/ledger.blood`).
- In progress: `anchor.Entry`, `income.Transaction`.
- Also three `Row`s (`balance.Row`, `holding.Row`, `csvimport.Row`) and two `Ledger`s (`transfer`, anchor).

**Currency: 2 schemes**
- `money.Code`, a packed `u64` checked against the table (`money/currency.blood`), is used by `money` and `holding`.
- `balance`, `transfer`, `store` and `csvimport` use `str`. `balance` compares case-insensitively and `transfer` exactly.
- `transfer/draft.blood:56` round-trips `str` to `Code` and back to `str` to ask for a rate.

**Rounding to the stored scale: 6 private copies of one rule**
- `balance.SCALE = 4` is shared, but the helpers are not:
  - `stored` in `balance/ledger.blood:56`, `holding/ledger.blood:43` and `csvimport/plan.blood:252`.
  - Rounded product in `balance/rates.blood:26`, `holding/ledger.blood:48` and `transfer/draft.blood:45`, each with the same "this arm never runs" catch.
- The `decimal(19,4)` limit of 10^15 is defined twice: `transfer/draft.blood:35` and `csvimport/plan.blood:261`.

**Fixture and test helpers**
- `fixture_path_tests.blood` is copied into 7 packages; the two I diffed (`balance`, `transfer`) differ only in the namespace line.
- `dec()` is redefined in four `support_tests.blood` files (`balance`, `holding`, `series`, `transfer`).

### Does the package list mirror Rails?

Yes, nearly one-to-one.

| Package | Rails source |
|---|---|
| `money` | `lib/money.rb`, `lib/money/{currency,arithmetic,formatting}.rb` |
| `balance` | `app/models/balance/{base,forward,reverse}_calculator.rb` |
| `store` | `balance/materializer.rb` plus a slice of `db/schema.rb` |
| `holding` | `app/models/holding/{forward_calculator,reverse_calculator,portfolio_snapshot,gapfillable}.rb` |
| `transfer` | `transfer.rb`, `transfer/creator.rb`, `family/auto_transfer_matchable.rb` |
| `series` | `period.rb`, `trend.rb`, `series.rb` |
| `csvimport` | `import.rb`, `import/*.rb` |

The consequence is that shared vocabulary lives wherever it was first needed. `balance` is the de facto kernel: 5 of 7 `package.blood` files depend on it for `Calendar`, `SCALE` and `AccountKind`. `series` depends on `balance` for `Calendar` and one doc reference. Anchor depends on `series` only for `Day`; income and sheet depend on `transfer` for `Kind`, `AccountStatus` and `ExchangeRates`.

### Proposed package map

1. **`core`** (new; pure, depends only on `decimal`)
   - Contents: `Day` (from `series`), `Calendar`, `Scale`/`SCALE`, a refined `Stored` amount type with `stored()` and `mul_stored()`, the column limit, `AccountKind`, `Classification`, `AccountStatus`, `EntryKind`, transaction `Kind`, and `Code` if it can be separated from the table check.
   - Cost: mechanical moves and renames across all 7 packages plus the 4 in-progress ones. The large part is switching `i64` dates to `Day` in signatures and fixture readers. No fixture changes.
   - Buys: removes the 6 rounding copies and 5 date conversions, and breaks the `series`→`balance` and income/sheet→`transfer` dependencies.

2. **`rates`** (new, or inside `money`)
   - Contents: one service returning the raw stored decimal with exact keys (the transfer semantics, which is what the database holds), plus `Positive` and `NonNegative` refinements applied at the call site. Case-folding becomes an explicit adapter.
   - Cost: moderate. Three services have behaviour pinned by fixtures (`balance` rejects rates <= 0, `money` accepts 0, `transfer` accepts anything), so each caller keeps its rule but states it locally.
   - Buys: one store-backed layer instead of two (three once income lands), and the Rails inconsistency becomes visible in types.

3. **`ledger`** (merge `balance`, `holding`, anchor)
   - Contents: one `Account`/`Entry`/`Trade`/`Holding` vocabulary; calculators as submodules.
   - Cost: the highest. `holding` uses `money.Code`/`Money` and `balance` uses `str`/`Decimal`; unifying touches every test.
   - Buys: `forward` and `reverse` for balances and holdings share `today`, rates and gapfill, and materialize stops translating between two shapes.

4. **`store`** stays the only package with `sql`. It maps rows to `core`/`ledger` types (parse `accountable_type` once) and supplies the `Rates` and `SecurityPrices` layers. The pure-calculation-versus-persistence line is already mostly right; keep it.

5. **`reports`** (`series`, sheet, income) and **`intake`** (`csvimport`, rules, market) as groupings. Low cost, mostly dependency tidying.

6. **`testkit`** as a test-dep for `fixture_path` and `dec`. Trivial, provided Blood allows cross-package test helpers; I did not verify that.

### Sequencing

Do 1 and 6 immediately after the batch-3 merges, before a fourth batch copies the patterns again. Do 2 next. Defer 3 until anchor and materialize land, since they show what the ledger shape needs to be.

---

## Architecture lens: effects
## Effects, services and data flow in blood-trial

Read-only review; nothing was compiled or run. All paths are under `/Users/abed/Junk/maybe/blood-trial/`.

### Verdict
The pure calculators use Blood well. The services are thin but real seams, and the same capability is modelled three different ways across packages. There is no application layer at all: no `main`, no `bundle`, no database-backed layer for any domain service, no concurrency and no `linear` type anywhere in the workspace. The Rails shape survives mainly in `store` and in stringly-typed boundaries.

### Are the services real seams?
- **Yes, as seams.** `money.Currencies` has two real layers, `Memory` and `File`, and the `File` layer loads state and can fail (`money/currencies.blood:6-35`). `balance.Calendar` has `Fixed` and `Utc` (`balance/calendar.blood`).
- **Wrappers around a parameter in practice.** Every rates and prices service has only `Memory` and `Empty` layers (`balance/rates.blood:44-66`, `transfer/rates.blood:7-46`, `money/exchange.blood:36-60`, `holding/prices.blood:20-38`). The public `*_at` entries just re-wrap arguments in `provide` (`balance/forward/forward.blood:74-78`, `balance/reverse/reverse.blood:71`, `holding/calculate.blood:149-159`). Until a `sql.Db`-backed layer exists, each service is a list lookup.
- **`balance.ExchangeRates.Memory` scans linearly per lookup** (`balance/rates.blood:51-60`), called once per foreign entry from `balance/daily.blood:184-191`. `transfer` already indexes with a `Map` (`transfer/rates.blood:24-41`).

### Inconsistent modelling of the same capability
| Capability | Variants | Where |
|---|---|---|
| Exchange rates | 3 services: `balance.ExchangeRates` (`str`, `i64`, rate > 0, case-insensitive), `money.Rates` (`Code`, `std.time.Date`, rate >= 0), `transfer.ExchangeRates` (`str`, raw `Decimal`, exact case) | `balance/rates.blood`, `money/exchange.blood`, `transfer/rates.blood:3-6` |
| Clock | 3 forms: `balance.Calendar` service, `std.sys.Clock` directly, `now: Timestamp` parameter | `balance/calendar.blood`, `money/exchange.blood:65,92`, `store/balances.blood:105,155` (reason in `store/README.md:91-93`) |
| Dates | 4 forms: `i64` days, `std.time.Date`, `series.Day`, `store.Date` | `balance/ledger.blood`, `money/exchange.blood`, `series/day.blood:6`, `store/types.blood` |
| Currency | `str` in balance, transfer, csvimport; `Option<str>` in store; `money.Code` in money, holding | `balance/account.blood:80`, `store/accounts.blood:10`, `holding/row.blood:15` |

The differences are faithful to Ruby quirks, but they mean one sync needs three rate layers over one table. `holding` already pays for this, needing both `balance.Calendar` and `money.Rates` and converting `i64` to `Date` (`holding/book.blood:86-90`). The in-progress worktrees add no new services and keep `now: Timestamp` in their `store` copies, so the split is being inherited.

### Good Blood use
- **Typed change lists.** `csvimport.plan` returns a `Plan { creates, records }` rather than writing (`csvimport/plan.blood:5-30,111-139`). `transfer.draft` returns a `Draft` with an `ensures` on signs (`transfer/draft.blood:68-75`). `store.materialize` returns `Materialized` (`store/balances.blood:29-35`).
- **Contracts on calculators.** `ensures { rows => is_daily(rows) }` (`balance/forward/forward.blood:34`, `holding/calculate.blood:63`) and `ensures { r => r.currency == to }` (`money/exchange.blood:77`).
- **Refinements.** `FlowsFactor`, `Scale`, `DaysApart`, `Precision` (`balance/account.blood:27`, `balance/ledger.blood:4`, `transfer/matching.blood:7`, `money/currency.blood:9`).
- **Ambient transaction.** `sql.tx` plus `provide { sql.InTx(tx.id()) }` lets three helpers join a transaction with no handle passed (`store/balances.blood:155-164`).
- **Parameterised `sql"..."` literals and `@derive(sql.Row)`** throughout `store`.

### Rails-shaped leftovers
1. **`store` is ActiveRecord by another name.** It has `Account.insert`, `Account.find`, `Entry.for_account` and nullable-everything rows (`store/accounts.blood:5-18`, `store/entries.blood:5-17`). Nothing in non-test code converts `store.Entry` to `balance.Entry`; that glue lives only in `store/fixture_tests.blood:115-116`.
2. **Load, compute, write back.** `materialize` takes rows computed outside the transaction (`store/balances.blood:155`), so the read snapshot and the write are not one unit of work.
3. **In-place mutation mirroring tables.** `transfer.Ledger` is public `Vec`s mutated by `record`, `confirm`, `unlink`, `reject` (`transfer/ledger.blood:18-25,48-91`), unlike `csvimport`'s plan.
4. **Scale enforced by convention.** `stored()` is duplicated privately in `balance/ledger.blood:56` and `holding/ledger.blood:43`, and `stored_product` in `transfer/draft.blood:45`, each with the same "this arm never runs" catch. `store.Numeric` wraps any `Decimal` (`store/types.blood:11-13`) although the columns are `numeric(19,4)` (`store/schema.blood:60-77`).
5. **Schema as a string.** The DDL is a string constant and column lists are hand-kept `sql.frag` strings (`store/accounts.blood:28-30`, `store/entries.blood:29-31`). Nothing ties struct fields to columns at compile time. `@derive(sql.Table)` was tried and rejected over generated columns (`store/README.md` problem 10).
6. **No concurrency.** There is no `scope`, `fork` or `par_map` in non-test code, and no family-level sync exists yet.

### Improvements, ranked by value
1. **One `app` package with a production bundle** (high value, small). Write `bundle Live` plus `sql.Db`-backed layers for rates, prices and currencies, and a `sync_account` that reads, calculates and materialises. This is the first real test of whether the services are seams, and it supplies the missing `store` to `balance` conversion.
2. **Unify rates** (high). Keep one table-level service with raw `Decimal`, exact codes and a `Map` index, as `transfer` has. Express `balance.ExchangeRates` and `money.Rates` as adapter layers that `needs` it, so the per-caller quirks sit in the adapters.
3. **Shared boundary types** (high, mechanical). Use one `Day`, use `money.Code` everywhere, and add a `StoredAmount` type owning the scale-4 rounding. Decode them once in `store` so the `Option<str>` currency and three `stored()` copies go away. Batch-3 ports should adopt them before merging.
4. **One clock** (medium). Use `Calendar` everywhere, or a `Now` service giving both day and timestamp, replacing the `now:` parameter and direct `std.sys.Clock` use.
5. **Change lists for transfer and materialise** (medium). Have `Ledger` operations return `Vec<Change>` applied by `store` in one transaction, and move the reads inside that transaction.
6. **Structured concurrency for family sync** (medium, after 1). Use `scope(max_concurrency = N)` or `par_map` over accounts; the calculators are already pure given layers. Check that the layers are `shareable` and that the pool is larger than one connection (`store/README.md:173-175`).
7. **Compile-time SQL and linear unit of work** (low for now). I could not locate the `sql` package source to confirm any schema-checked SQL feature. `sql.Batch` is already linear (`store/balances.blood:106-108`). Treat this as an upstream request for generated-column support in `sql.Table`.

---

## Architecture lens: fidelity
## Fidelity versus improvement: Ruby behaviour the Blood ports reproduce on purpose

Paths are relative to `/Users/abed/Junk/maybe/blood-trial`. Read-only: nothing was run or changed. The eight in-progress worktree ports were not audited.

### Reproduced quirks that reach stored figures

| Quirk | Where | Correct behaviour |
|---|---|---|
| Historical prices converted at today's rate, so past holding values shift on every sync | `holding/book.blood:81-88`; `holding/README.md` "Ruby behaviour kept on purpose" | Use the rate of the price's date, as `avg_cost` already does |
| Missing exchange rate counts as 1 | `balance/README.md` difference 5 | Fail, or mark the row unconverted |
| Auto-matched card and loan payments stored as `funds_movement`, so not counted as spending | `transfer/README.md` "Decision needed: the outflow's kind"; `spec/transfer.md` "Automatic matching" | Take the kind from the destination account, as `draft` does (`transfer/draft.blood:67`) |
| Auto-match overwrites existing kinds, `one_time` included | `spec/transfer.md:54` | Preserve user-set kinds |
| Reverse calculator lists opening-day flows with no adjustment, storing `end_balance` 474 against `balance` 500 | `balance/README.md` "Findings about the Ruby code"; `spec/balance_reverse.md:58` | Record the adjustment so the row identity holds |
| Foreign-currency anchor: forward opens unconverted and closes converted (100 to 120, adjustment 20); reverse never converts | `spec/balance_forward.md:97-99`; `spec/balance_reverse.md:62` | Convert once, the same way in both |
| Trade on a loan: forward records an adjustment, reverse nothing | `balance/README.md` findings | One rule |
| Reverse holdings: today's trades lost without a holding today, stale or future holding taken as today's, negative quantities | `holding/README.md` kept-on-purpose list | Refuse or flag inconsistent inputs |
| Mint amounts cut (`1,234.56` becomes 1, `$5.00` becomes 0); `(45.99)` becomes +45.99; `1e5` becomes 15; `12.50` becomes 1250 | `csvimport/number.blood:189-193`; `csvimport/README.md` findings 3-4 | Parse properly or refuse the row |
| Extra cell or empty header fills every unmapped field; trailing text after a date ignored; `ten` shares imported as 0; `eur` stored lower-case; blank names stored | `csvimport/README.md` findings 5, 6, 8, 11, 12 | Refuse the row; normalise codes |
| Tie orders. Ruby leaves them to the database; ports use input order | `balance/README.md` difference 8; `spec/transfer.md` "Left undefined" 1; `spec/holding.md:136-144`; `spec/import.md:144-149` | Define a stable key (date, then created_at, then id) |

On ties, the ports already differ from production: Ruby's plain query chose other pairs in 11 of the oracle's matching cases (`transfer/README.md` difference 1), and Ruby picks the anchor with the smallest UUID.

### Reproduced quirks in computed or displayed values

| Quirk | Where | Correct behaviour |
|---|---|---|
| Mixed-currency `add`, `sub`, `ratio` and comparison without conversion (USD 1000 + EUR 500 = USD 1500) | `money/README.md` difference 3; `spec/money.md:15` | Fail `CurrencyMismatch`; the `*_strict` methods already exist |
| `1000 - Money(300)` gives `Money(-700)` | `money/operand.blood:40-48` | `Money(700)` |
| `avg_cost` ignores quantity and carries the wrong currency label | `holding/README.md` kept-on-purpose | Quantity-weighted, in the account's currency |
| Zero balance gives weight 1, shown as 1% | same | 0 or none |
| Trend: `＋∞` beside a down arrow; wrong sign with a negative previous value (-100 to -50 is `-50.0%`); `-0.0%`; cross-currency "up by 0"; second rounding above about 10^14 | `series/README.md` "Ruby behaviour kept on purpose" | Divide by the absolute previous value; normalise zero; refuse mixed currencies |
| Dry run never shows new accounts | `csvimport/README.md` finding 7 | Show them |
| Deleting a twice-rejected transaction fails (`RejectedTwice`) | `transfer/ledger.blood:91-98` | Cascade |

The Money primitives become stored figures wherever a caller sums across currencies, which matters for the income statement, balance sheet and budget ports now in progress. `avg_cost` is display-only but drives the unrealised gain shown to the user.

### Already not reproduced

The policy is not applied uniformly today:
- Cross-family mapping deletion and choice reset (`csvimport/README.md` findings 1-2).
- Zero or negative rates (`balance/README.md` difference 6).
- Transfer dated 30 or more years ago that saves with no entries (`spec/transfer.md` undefined 4).
- NaN trades and ` 0x1A` amounts (`csvimport/README.md` differences 12-13).
- Division by zero returning Infinity (`money/README.md` difference 15).
- `bs`, `pl` and `hu` number formatting (`money/README.md` difference 9).

Each of these is recorded only as README prose.

### What exact matching buys

- A mechanical check that needs no judgement: the fixtures from `tools/oracle/*.rb` either match or they do not.
- It exposed port errors, such as the single rounding of converted amounts (`balance/README.md` difference 3) and a wrong sign in a Ruby test (`balance/README.md` findings).
- It allows Rails and Blood to run side by side on one database.

### What it costs

- Known-wrong money figures are carried forward and locked in by tests.
- Typed APIs are bent to express nonsense (`Operand.sub`, non-strict Money operations).
- Where Ruby is undefined, "matching" is illusory, as the tie cases show.
- Every later port built on these (materializers, income statement, budgets) inherits and compounds them.

### Options for a divergence policy

1. **Stay frozen until the port is complete, then fix in Blood only.** Simplest for the oracle; the wrong figures persist longest.
2. **Fix Rails first, regenerate fixtures, then port.** The oracle stays the single truth, as `transfer/README.md` suggests for the outflow kind. Requires maintaining the Ruby app.
3. **Diverge in Blood behind a named register.** The pieces would be:
   - A decisions file (for example `blood-trial/notes/`) with one entry per divergence: id, Ruby behaviour, chosen behaviour, reason, affected stored columns, owner sign-off, migration.
   - Oracle cases tagged with that id, keeping both `ruby_expected` and `expected`. The harness asserts the port against `expected` and asserts that every difference from Ruby is covered by a tag, so unplanned drift still fails. This replaces ad-hoc `skip_list()` entries (`series/README.md` "Skipped cases").
   - A quirk-compatible mode (a layer or flag) kept where a side-by-side run is needed.
4. **Hybrid by class.** Diverge now on undefined behaviour and input refusals; defer anything that changes stored history.

### Migrating stored data

- Derived tables (balances, holdings) can be recomputed by a full re-sync. Expect historical net-worth charts to shift, most visibly from the rate-date fix.
- `transactions.kind` needs a backfill that must not overwrite user edits.
- Imported amounts cannot be recovered without the original files. Fix forward and flag suspect imports.

### Cases where matching Rails looks clearly wrong

- Today's-rate history.
- A missing rate counted as 1.
- The auto-match outflow kind.
- Mint and parenthesis amount parsing.
- Unweighted `avg_cost`.
- The trend sign with a negative base.
- Unchecked mixed-currency sums.

The owner's two open "Decision needed" items in `transfer/README.md` are the natural first entries for any register.

---

## Architecture lens: shape
## Shape of the finished application: three candidates

Paths are relative to `/Users/abed/Junk/maybe` unless absolute.

### Where we are
- **Rails scale:** 59 tables (`db/schema.rb`), 277 lines of routes (`config/routes.rb`), 56 controller entries, 16 job classes (`app/jobs/`), 316 ERB templates, 45 JS files.
- **External services in the `Gemfile`:** Redis, Sidekiq and sidekiq-cron, Doorkeeper, rack-attack, Stripe, Plaid, OpenAI, S3, Sentry.
- **Blood side:** no `package.blood` has an `entry`, so there is no executable. `blood-trial/workspace.blood` lists eight library members.
- **The logic packages are database-free.** `money`, `balance`, `holding`, `transfer`, `series` and `csvimport` depend only on `decimal`, `csv`, `uint` and each other (each `blood-trial/*/package.blood`). They reach data through services such as `Rates`, `balance.Calendar` and `SecurityPrices`. `csvimport` keeps state as caller-owned values (`blood-trial/csvimport/README.md:75`).
- **Only `store` knows the Rails schema.** It hand-copies 3 of the 59 tables for tests and says "Rails owns the real schema" (`blood-trial/store/schema.blood:3-6`).

### (a) Drop-in replacement: same Postgres schema and URLs
- **Survives:** everything, including `store` and the in-progress materializers. The bug-for-bug fidelity and the Rails oracle fixtures (`blood-trial/README.md`) exist for this case.
- **Redo or add:**
  - Row wrappers and queries for about 56 more tables; every non-trivial column type needs a hand wrapper (`blood-trial/store/README.md`, "Postgres types").
  - 316 templates. `blood guide packages` lists no HTML templating package.
  - Sessions, OAuth, API keys, Plaid, Stripe and the job runner.
- **Depends on:** `http`, `sql.pg`, `redis`, `jwt` and `tls` (`blood guide packages`).
- **Readiness:**
  - Crypto and TLS, and "anything built on them, such as `jwt`", are flagged "unaudited. Don't use them in production" (`blood guide packages`).
  - The pool has no `search_path` or connect hook, errors are coarse, and `@derive(sql.Table)` breaks on generated columns (`store/README.md` obstacles 4, 8, 10).
  - `sql.migrate`'s `schema_migrations` table collides with Rails' (obstacle 11), so Blood cannot own migrations in a Rails schema.
  - Data written by Rails has never been read from Blood (`store/README.md`, "Not tested").
- **Migration:** none; point at the existing database, and Rails can run alongside.
- **Risks:** the largest surface, sitting on the least-ready packages. It ports Rails' shape (polymorphic `accountable`/`entryable`, `jsonb` `locked_attributes`) and its bugs permanently, and uses little that is distinctive to Blood.

### (b) Blood-native: own schema, single binary
An append-only entry ledger with balances derived, embedded storage (`sql.sqlite` on `bsqlite`, or `kv`), background work in-process, and a `ui` or `tui` front end.

- **Survives:** the six pure packages, because they take services rather than tables. The calculators already are "derive balances from entries".
- **Redo:**
  - `store` and the in-progress materializers. A small `sql`-level part may carry over since `sql` spans both adapters, but the Postgres type wrappers and OID tagging do not.
  - All UI.
- **Drop or defer:** multi-tenant features — Stripe, impersonation, invitations, OAuth apps, rack-attack.
- **Open question:** whether "reproduce Ruby bugs" stays a requirement. Without drop-in compatibility it mostly loses its purpose.
- **Depends on:**
  - `sql.sqlite` / `bsqlite` or `kv` (listed in `blood guide packages`).
  - `scope`/`fork`, `with_timeout` and `schedule` instead of Sidekiq (`blood guide concurrency`).
  - `ui.app.run` or `tui` (`blood guide ui`), which needs `allow_ffi`.
- **Readiness:**
  - The docs carry no maturity marker for any of these, and nothing in this workspace has used them. `blood-trial/notes/blood-data.md` records only `decimal` as marked "early".
  - Concurrency caveat: cancellation does not wake `Channel.recv` or `Semaphore.acquire` (`blood guide concurrency`).
  - A local-only build avoids the unaudited TLS path for storage, but Plaid or market-data fetches would still need `http.tls`.
- **Migration:** a one-time importer reading the Rails Postgres through the existing `store` code. That keeps `store` alive as a migration tool.
- **Risks:**
  - Losing the oracle: there is no Rails answer for a new schema.
  - `ui` is a native toolkit, not a web app, so the product changes from hosted web to desktop/local.
  - The embedded storage packages are unproven here.

### (c) Hybrid: native core, Postgres as one adapter (my recommendation)
One binary with an `entry`. The domain packages stay as they are. Persistence sits behind app-defined services with two providers: the existing Postgres/Rails-schema `store`, and later an embedded one. Jobs run in-process via structured concurrency. The front end starts as a `cli` or `tui`, with an `http` JSON API mirroring `/api/v1` only where wanted.

- **Survives:** all eight packages and most in-progress work.
- **Redo:** materializers get re-seated behind a service boundary rather than calling `sql` directly.
- **Depends on:** the same packages as (b), plus `sql.pg` already proven for three tables.
- **Migration:** run against the existing database first for read-only parity with Rails, then offer export to the native store.
- **Risks:** two storage back ends to keep honest; the service boundary must be designed before more store code lands.

### Decide before more code is written
1. **Is running against an existing Rails database a requirement?** This fixes who owns the schema, and whether bug-for-bug fidelity is a goal or only a test oracle.
2. **The persistence boundary.** The store materializers, anchors, rules, budgets and search in `/Users/abed/Junk/maybe-worktrees/` will each either bake in `sql.pg` and Rails table shapes or go through services. This is the only decision that makes current work throwaway.
3. **Product shape:** multi-tenant hosted web, or single-user self-hosted. It decides whether auth, Stripe, OAuth and Redis are ported at all.
4. **A thin executable now.** One `entry` that wires `provide` blocks end to end (load → calculate → materialize → print) would test `http`, `tui` and `sql.sqlite` before committing to them.

### Can wait
- Web UI versus `ui` versus `tui`.
- `kv` versus SQLite.
- Plaid and AI chat.
- TLS, until Blood's is audited or a proxy terminates it.
- Fixing the reproduced Ruby bugs; keep them catalogued in `blood-trial/spec/`.

Not verified: I ran no builds or tests (read-only task), and did not read the worktree code or the `http`, `kv`, `bsqlite` or `ui` package READMEs. Readiness claims for those rest on the guide pages alone.
