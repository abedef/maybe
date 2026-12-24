# Blood alternatives for the Rails app's integrations

Surveyed on 2026-12-23 against Blood 0.0.19 (`blood --version`: `0.0.19 (#54f5e63e)`), the Blood repository `anomalyco/blood` at branch `dev`, and GitHub search. Read-only research: nothing in the workspace depends on what is listed here yet.

## Summary

- **Blood has first-party packages for most of the app's infrastructure, and none for its vendors.** PostgreSQL (`pg`, `sql`, `sql.pg`), Redis (`redis`), an HTTP server and client (`http`), JSON (`std.json`), JWT, CSV, ZIP, Markdown, YAML, `.env` config, image resizing, rate limiting, cron expressions, logging, Prometheus metrics and OpenTelemetry tracing all ship from the Blood repository and are fetched with `blood pkg add <name>`. There is no SDK for Stripe, Plaid, OpenAI, Synth, GitHub, Intercom, Sentry, Logtail or Skylight, first-party or community: each would be hand-written on the `http` client.
- **The missing pieces are the ones a Rails app takes for granted.** No ORM (only `@derive(sql.Row)` / `@derive(sql.Table)` single-table helpers), no job queue, no HTML template engine, no session store, no CSRF, no `multipart/form-data` parser, no bcrypt, no SMTP, no S3 client, no OAuth provider, no i18n, no browser test driver. Several are open pull requests in the Blood repository (bcrypt and CSRF, S3, HTML templates, MySQL), none merged.
- **Everything is days old and says so.** The Blood repository was created on 2026-12-12; 0.0.19 was released 2026-12-22 and 0.0.21 on 2026-12-23. Every release note repeats: "early pre-alpha ... no backward compatibility before 1.0" and "cryptography and TLS are ... unaudited ... Do not use them in production", and the 0.0.20 notes add: "For production TLS, terminate TLS in front of Blood (for example Caddy, nginx, HAProxy, or Cloudflare) or link an audited native library over FFI." That warning covers `pg` (SCRAM), `redis`/`http` TLS and `jwt`. Community packages exist (174 repositories carry the `blood-lang` topic) but the relevant ones were created between 2026-12-21 and 2026-12-23 and have 0 to 1 stars.

## How to read this report

Evidence labels, used in every table:

| Label | Meaning |
|---|---|
| **ran** | I executed it. All runs were in the scratch project `S/survey` (below) |
| **src** | I read the package's README or source after `blood pkg add`. Path given as `S/by-name/<pkg>/<file>` |
| **doc** | The installed toolchain's docs say it exists (`blood guide packages`, which prints the repository's `pkg/README.md`); I did not open the package |
| **gh** | Seen on GitHub through the API (`gh api ...`): a URL is given. For community repositories I read the description and, where stated, the README head only. None was fetched, built or run |
| **not found** | Looked for and found nothing; the search is named |

`S` = `/private/tmp/claude-501/s/372815572624/scratchpad/integrations-survey` (a scratch folder outside the repository; it may be cleaned up by the OS). `S/survey` is a `blood new` project with 40 first-party packages added; `S/by-name/<pkg>` are symlinks into its `.blood/pkgs/`. All first-party packages report version `0.1.0`.

What I ran (`S/survey/smoke_tests.blood`, `blood test` → `picked=5 executed=5 passed=5`): `md.to_html` renders a heading and escapes a raw `<script>`; `schedule.CronSchedule.parse("0 22 * * 1-5")` (the app's market-data cron line) parses and yields a next run; a `jwt` HS256 sign and verify round trip; `config.Loader.with_dotenv_str` reads `PORT=3000`. Nothing else in this report was run by me. `store/README.md` records what the trial already ran against PostgreSQL.

"How to get" is `blood pkg add <name>` for every first-party package. Packages that touch the outside world stop with `authority approval required` and print the `caps` and `Grant` lines to paste (**ran**: `http`, `redis`, `sql.pg`, `pg`, `config`, `log`, `schedule`, `time`, `otel`, `log.otlp`). Community packages are added with `blood pkg add github:owner/repo@tag [--path sub/folder]`; there is no central registry (**doc**: `blood guide packages`).

## 1. Database, query layer, migrations

Rails side: PostgreSQL 16, `pg` gem, ActiveRecord (59 tables, 199 migrations, `uuid` keys, `jsonb`, `numeric(19,4)`, one PG enum, 5 stored generated columns, `pgcrypto`), `activerecord-import` (bulk insert/upsert), `aasm`, `after_commit_everywhere`, raw SQL in 13 files.

| Rails uses | Blood option | Maturity (their words) | Missing for this app | Evidence |
|---|---|---|---|---|
| PostgreSQL driver (`pg` gem) | `pg`, first-party. Wire protocol v3, SCRAM-SHA-256, extended queries, pipelines, `COPY`, `LISTEN`/`NOTIFY`, transactions and savepoints | "cryptography and TLS are early pre-alpha and unaudited"; SCRAM uses that crypto even without TLS | IPv4 dial only. No `timestamp` (without zone) type. 0.0.19 has no `options`/`search_path` setting; PR #976 adding `Config.options` merged on `dev` 2026-12-23, so it may be in 0.0.21 (not checked) | **src** `S/by-name/pg/README.md`, `pg/conn.blood`, `pg/copy.blood`; **ran** by the trial (`store/README.md`); **gh** https://github.com/anomalyco/blood/pull/976 |
| Connection pool | `sql.pg` `Pool` on `pool`, first-party. Bounded, idle TTL, max lifetime, `test_on_checkout`, PgBouncer mode (`stmt_cache: .Off`) | same warning as `pg` | No on-connect hook. One `last_server_error` slot per pool, overwritten by concurrent errors | **src** `S/by-name/sql.pg/README.md` |
| ActiveRecord queries | `sql`, first-party: `sql"..."` interpolation with bound parameters, `Query` fragments and clause helpers (`where_all`, `in_list`, `order_by`), `Update` builder, `@derive(sql.Row)`, `@derive(sql.Patch)` partial updates, `Batch` (one round trip), `load_many` (child rows grouped by foreign key), `insert_many`, `tx`/`tx_retry`, `ReadOnly`/`QueryBudget`/`SlowLog`/`Recorder` layers | no maturity marker of its own | It is a query layer, not an ORM: no associations, scopes, validations, callbacks, dirty tracking, polymorphic or delegated types, STI, counter caches or `enum`. Only bool/int/float/text/bytes map; `numeric`, `date`, `uuid`, `jsonb`, timestamps need wrappers (written once in `store/types.blood`). `sql.Error` carries no message | **src** `S/by-name/sql/README.md`; **ran** by the trial |
| ActiveRecord models (CRUD by class) | `@derive(sql.Table)`, first-party: `T.find/insert/update/delete`, `T.create_table_sql` | same | No attribute for generated or DB-defaulted columns (insert fails on `balances`); emits `TEXT` for wrapper types | **src** same README; **ran** by the trial (`store/README.md`, obstacle 10) |
| Migrations (`db/migrate`, `schema.rb`) | `sql.migrate`, first-party: forward-only list of `Migration { version, name, up }`, SHA-256 checksums, each in one transaction | same | No down migrations, no schema dump, no generator, assumes one migrator. Its `schema_migrations (version, name, checksum)` table clashes with Rails' table of the same name: never point both at one schema | **src** `S/by-name/sql/README.md` ("Forward-Only Migrations") |
| `activerecord-import` (`import!`, `upsert_all`) | `sql.insert_many` / `insert_many_chunked`, first-party | same | No `ON CONFLICT`; upserts are one statement per row in a `Batch`, or hand-written SQL | **src**; **ran** by the trial (obstacle 12) |
| `aasm` state machines, `after_commit` | none | | Plain enums and functions. `verify` can model-check a state machine in tests | **not found** in `blood guide packages` |
| Community alternatives | `ericfode/blood-pgkit` (typed tables, generated models from a schema, `upsert_all`, `check_schema`, throwaway test databases; tags v0.1.0, v0.2.0, 0 stars, created 2026-12-22). `DavideCarvalho/artery` claims "an ORM" and a CLI with "models, CRUD and migrations" (v0.12.0, 1 star, created 2026-12-23, its stores are "in-memory stores behind traits") | experimental, days old | Neither read beyond the README head | **gh** https://github.com/ericfode/blood-pgkit, https://github.com/DavideCarvalho/artery |
| Other databases | `bsqlite` + `sql.sqlite` (pure-Blood SQLite), `kv` (embedded LSM store), first-party. MySQL: open PRs #884, #1025, #1232 | | Not needed by the app; `sql.sqlite.Memory` is useful as a test double | **doc**; **src** `S/by-name/kv/README.md`; **gh** https://github.com/anomalyco/blood/pull/1232 |

## 2. Cache, background jobs, scheduling

Rails side: Redis 5 gem, Sidekiq with five weighted queues, `sidekiq-cron` (3 cron jobs in `config/schedule.yml`), 16 job classes, ActiveJob `perform_later` in 14 files, `Rails.cache.fetch` (10 call sites; Redis only when `CACHE_REDIS_URL` is set), Sidekiq Web behind basic auth.

| Rails uses | Blood option | Maturity | Missing for this app | Evidence |
|---|---|---|---|---|
| Redis client | `redis`, first-party: RESP2/RESP3, typed commands (strings, hashes, lists, sets, sorted sets, `publish`/`subscribe`, `multi`/`exec`, `eval`), pipelines, `rediss://` | "Pre-1.0 / unaudited TLS" | Single blocking connection, no built-in pool ("use one `Client` per task or a pool"), no Sentinel or Cluster routing. No typed `BRPOP`/`BLPOP` or streams (`cmd` sends any command) | **src** `S/by-name/redis/README.md`, `redis/client.blood` |
| Sidekiq (queue, retries, workers) | **none first-party.** Building blocks only: `redis` lists, `pg` `LISTEN`/`NOTIFY`, SQL (`FOR UPDATE SKIP LOCKED` by hand), `schedule` retry policies with jitter and budgets, `std.tasks` / `PoolTasks` workers, channels | | The whole queue: enqueue, priorities, retries with backoff, dead set, uniqueness, graceful shutdown, a dashboard. A Blood worker cannot consume Sidekiq's own Redis format without reimplementing it | **not found**: `blood guide packages` lists no queue; issue search `repo:anomalyco/blood "job queue"`, `feat(queue`, `feat(jobs`, `sidekiq`, `background job` returned nothing relevant |
| Community job runners | `ericfode/blood-workers` (isolated worker processes with deadlines, memory limits, restarts; 0 stars), `jmeyers35/temporal-blood` (Temporal client and workers, needs a Temporal server; 0 stars, no licence), `DavideCarvalho/artery` ("durable workflows") | experimental | None is a Sidekiq-style Redis queue | **gh** https://github.com/ericfode/blood-workers, https://github.com/jmeyers35/temporal-blood |
| `sidekiq-cron` | `schedule`, first-party: `CronSchedule.parse`, `matches`, `next_after_utc`, `upcoming` | no marker | A cron expression evaluator, not a scheduler: the loop that sleeps, fires and avoids double-firing across processes is yours. Zone-aware evaluation takes an offset you supply (`time` gives it) | **ran** (parse + next run); **src** `S/by-name/schedule/cron.blood` |
| `Rails.cache` | `cache`, first-party: in-process `Lru`, `Cache` (TTL, TinyLFU), sharded variants. Or `redis` `set_ex`/`get` | no marker; "Not HashDoS-resistant" | No `fetch`-style store abstraction shared across processes; no serializer | **src** `S/by-name/cache/README.md` |

## 3. HTTP server, routing, web framework

Rails side: Puma, Rack, ActionDispatch routing, controllers and concerns, `force_ssl`, CSP and permissions-policy headers, Propshaft static assets, bootsnap, YJIT.

| Rails uses | Blood option | Maturity | Missing for this app | Evidence |
|---|---|---|---|---|
| Puma | `http` server, first-party: HTTP/1.1 and HTTP/2, poll reactor (io_uring files exist), worker pool, timeouts, body limits, overload shedding (503), graceful signals (`serve_on_signals`), Unix sockets | "TLS and cryptography used by `pkg/http` are early pre-alpha and unaudited" | Server TLS is TLS 1.3 only and unaudited: put Caddy or nginx in front, as the release notes say | **src** `S/by-name/http/README.md`; **gh** https://github.com/anomalyco/blood/releases/tag/v0.0.20 |
| Rails router | `http` `Router`/`RouterBuilder`, `Endpoint` tables, `@derive(http.Route)`, `@derive(http.Api)` (typed handlers, typed clients, OpenAPI output), reverse URLs | same | No resourceful-route conventions, no before/after filters as such (`Exchange` middleware hooks instead), no flash | **src** `S/by-name/http/app/*.blood`, `http/use_cases_tests.blood` |
| Request parsing | `http.Form.parse` (urlencoded), `http.Cookie.get/format/sign/verify`, `bearer_token`, `api_key_header`, CORS helpers | same | **No `multipart/form-data`** (open issue #2560): file uploads and CSV import uploads cannot be parsed. No nested-parameter (`a[b][]`) decoding found | **src** `S/by-name/http/form.blood`, `http/app/middleware.blood`; **gh** https://github.com/anomalyco/blood/issues/2560 |
| Static assets (Propshaft) | none found | | No file-serving handler, ETag/fingerprint pipeline. Serve assets from the reverse proxy or write a handler on `std.sys.Fs` + `std.mime` | **not found**: grep for `static_file`, `serve_dir`, `serve_file`, `sendfile` over `S/by-name` |
| A "Rails-like" framework | none first-party. Community: `DavideCarvalho/artery` ("batteries-included framework ... 58 modules", controllers, sessions, auth, payments; v0.12.0, 1 star, created 2026-12-23), `PhrolovaMoe/fasttp` ("Experimental"), `MoonKraken/ichor` ("very experimental", Leptos-style, no licence) | experimental, single-author, days old | Artery states its modules use "in-memory stores behind traits" and leave out "Lucid/Redis drivers ... vendor SDKs" | **gh** https://github.com/DavideCarvalho/artery (README head read), https://github.com/PhrolovaMoe/fasttp, https://github.com/MoonKraken/ichor |

## 4. HTML templating and UI

Rails side: 316 ERB templates, 22 ViewComponents, Lookbook, Turbo + 43 Stimulus controllers, Tailwind v4 (`tailwindcss-rails`), D3 and floating-ui through importmap, `lucide-rails` icons, `inline_svg`, `hotwire_combobox`.

| Rails uses | Blood option | Maturity | Missing for this app | Evidence |
|---|---|---|---|---|
| ERB templates, layouts, partials | `http.HtmlBuf` / `http.SafeHtml`, first-party: an HTML builder in code that escapes text and attributes; only `SafeHtml` reaches the document | part of `http` | **No template files or template language.** 316 templates become Blood functions. Open: issue #517 and PR #2003 ("runtime context-escaping templates"), PR #855 (`pkg/html`), not merged. `HtmlBuf` drags in all of `http`'s capabilities (issue #2562) | **src** `S/by-name/http/html.blood`; **gh** https://github.com/anomalyco/blood/pull/2003, https://github.com/anomalyco/blood/issues/2562 |
| ViewComponent, Lookbook | none; a component is a function returning `SafeHtml` | | No preview tool | **not found** |
| Community templating | `0xZKnw/blood-jinja` ("Bounded Jinja template interpreter ... JSON contexts", 0 stars, created 2026-12-23) | experimental | Not read | **gh** https://github.com/0xZKnw/blood-jinja |
| Turbo, Stimulus, D3, floating-ui, importmap | not a server concern: they are static JavaScript files plus an import-map `<script>` tag | | The server must answer Turbo Frame and Turbo Stream requests with the right fragments and content type, by hand. The first-party example `bench/everyday/todobackend` does the same job for HTMX ("XSS-escaped HTMX TodoMVC fragments with out-of-band counter swaps") | **gh** https://github.com/anomalyco/blood/blob/dev/bench/everyday/README.md (README read, code not) |
| Tailwind build | none | | Keep the standalone `tailwindcss` CLI as a build step outside Blood | **not found** |
| Icons, inline SVG | none needed: read SVG files with `std.sys.Fs` and emit through `SafeHtml.raw_trusted`. `svg` (first-party) parses and rasterises | | | **doc** (`svg`) |
| `pkg/ui` | first-party native GUI that also runs in the browser through WebAssembly (`ui.web`) | | A different architecture (canvas app, not server-rendered HTML); not a replacement for Hotwire | **doc**; https://blood-lang.org/ |

## 5. JSON APIs

Rails side: Jbuilder templates under `/api/v1`, `pagy` (21 files).

| Rails uses | Blood option | Maturity | Missing | Evidence |
|---|---|---|---|---|
| Jbuilder | `std.json`: `@derive(std.Json)` with `rename` and `omit_empty`, `encode`/`decode`, `Cursor`, `std.FieldPatch<T>` for PATCH bodies. `@derive(http.Api)` generates handlers and OpenAPI. `Response.error_json`, `status_problem` (RFC 9457) | part of std | Money and dates need their own encoders (`decimal` encodes as a quoted string by default) | **doc** `blood guide std`; **src** `S/by-name/http/app/*.blood`; trial packages already use `std.json` |
| `pagy` | none | | `LIMIT`/`OFFSET` and the page metadata by hand | **not found**: grep `paginat` over `S/by-name` |

## 6. Authentication and security

Rails side: `has_secure_password` (bcrypt), cookie sessions, MFA (`rotp`, `rqrcode`), Doorkeeper OAuth provider, API keys (`X-Api-Key`), `jwt` gem (only to verify Plaid webhooks, ES256), Rack::Attack, ActiveRecord encryption (`api_keys.display_key`, `plaid_items.access_token`, deterministic), CSRF, CSP, signed IDs, impersonation sessions.

| Rails uses | Blood option | Maturity | Missing for this app | Evidence |
|---|---|---|---|---|
| bcrypt password hashes | **none in 0.0.19.** `std.crypto` has Argon2 (and PBKDF2 and scrypt on `dev`, PR #885 merged 2026-12-23). bcrypt: open issue #2634 ("to check password hashes that already exist") and open PR #1110 | unaudited | Existing users' hashes cannot be verified. See Gaps | **ran** `blood map 'std.crypto.*'` (file list has no bcrypt/pbkdf2/scrypt in 0.0.19); **gh** https://github.com/anomalyco/blood/issues/2634, https://github.com/anomalyco/blood/pull/1110 |
| Cookie sessions | `http.Cookie.sign/verify` (keyed BLAKE3, constant-time compare), `Set-Cookie` defaults `HttpOnly; Secure; SameSite=Lax` | unaudited (BLAKE3 is in the warning list) | No session store, no encrypted cookies, not compatible with Rails' cookie format (existing sessions end at cut-over) | **src** `S/by-name/http/form.blood`, `http/README.md` |
| CSRF protection | none in 0.0.19; open PRs #1110, #1528 | | Token issue and check by hand | **not found**: grep `csrf` over `S/by-name`; **gh** https://github.com/anomalyco/blood/pull/1528 |
| TOTP (`rotp`) | none as a package; `std.crypto.hmac_sha1` and `std.enc.base32` exist, which is all RFC 6238 needs | unaudited | About 30 lines to write, plus backup codes | **ran** `blood map --sig 'std.crypto.hmac_sha1*'`; **not found**: grep `totp|hotp` |
| QR codes (`rqrcode`) | none first-party. Community `adonm/blood-qr` ("QR code encoder and UTF-8 half-block terminal renderer", 0 stars, created 2026-12-23) | experimental | SVG/PNG output for the MFA page not confirmed | **gh** https://github.com/adonm/blood-qr |
| Doorkeeper (OAuth 2 provider) | none first-party (open PRs #1453/#1528 are client-side PKCE/OIDC helpers). Community `ericfode/blood-oauth` ("OAuth 2.1 authorization server", 0 stars, created 2026-12-22) | experimental | Authorization-code flow, token tables, scopes, revocation | **gh** https://github.com/ericfode/blood-oauth, https://github.com/anomalyco/blood/pull/1453 |
| API keys | `http` `api_key_header`, `bearer_token`; `std.crypto` SHA-256 and `ct_eq` | | Nothing notable | **src** `S/by-name/http/app/middleware.blood` |
| `jwt` gem | `jwt`, first-party: HS256/384/512 and EdDSA, strict validation | "early pre-alpha and unaudited. Do not use it in production" | **No ES256 or RS256** ("not in `std.crypto`"), no JWKS fetch. Plaid webhook verification needs ES256. `tls.ecdsa_verify` is public and does P-256, so it could be assembled by hand | **ran** (HS256 round trip); **src** `S/by-name/jwt/README.md`, `S/by-name/tls/ecdsa.blood:44` |
| Rack::Attack | `ratelimit`, first-party: token bucket/GCRA, keyed and sharded limiters, idle pruning, `max_keys` | no marker | In-process only (Rack::Attack shares counters through the cache store); wiring into `http` and the user-agent blocklist by hand | **src** `S/by-name/ratelimit/README.md` |
| ActiveRecord encryption | none; `std.crypto` has AES-256-GCM | unaudited | Reading Rails' ciphertext envelope and reproducing its key derivation and deterministic mode, by hand | **ran** `blood map 'std.crypto.*'` (lists `aes_gcm.blood`); format work **not attempted** |
| HTTPS, HSTS, CSP headers | `Response.with_header` | | Header policy by hand; TLS at the proxy | **src** |

## 7. Outbound HTTP

| Rails uses | Blood option | Maturity | Missing | Evidence |
|---|---|---|---|---|
| Faraday, `faraday-retry` (Synth), and the HTTP inside every vendor gem | `http.Client`, first-party: `ClientFetch` (simple), `Client.Reactor` (pooling, streaming), `execute_with_retry` (idempotent methods, `Retry-After`), redirects, cookie jar, SSE streaming, `Client.Stub` for tests; HTTPS through `http.tls` | "TLS ... early pre-alpha and unaudited"; TLS 1.3 only, no client certificates | IPv4 dial only (issue #178). No transparent response decompression. Refuses `http://` and private IPs unless allowed. No multipart request builder (`faraday-multipart`) found | **src** `S/by-name/http/README.md`, `S/by-name/http.tls/README.md`; **gh** https://github.com/anomalyco/blood/issues/178 |

## 8. External services

No vendor SDK exists for any of these. "By hand" means JSON over `http.Client`.

| Rails uses | Blood option | Missing for this app | Evidence |
|---|---|---|---|
| Plaid (`plaid` gem, US and EU, webhooks) | none | The REST calls used by `Provider::Plaid`, and ES256 webhook verification (section 6) | **not found**: issue search `plaid` = 0; awesome lists |
| Stripe (`stripe` gem: checkout, portal, webhooks) | none. The first-party benchmark app `webhook-hub` implements "Stripe-style raw-body webhook ingress (HMAC-SHA256 verification before JSON decode, constant-time compare, replay window ...)" as a pattern to copy; `@http.raw_body` exists for it | Checkout session, billing portal, customer and subscription calls | **gh** https://github.com/anomalyco/blood/blob/dev/bench/everyday/README.md; **src** `S/by-name/http/app/api.blood:99`; issue search `stripe` = nothing relevant |
| Synth (market data, Faraday) | none | A small JSON client; the `etl` benchmark app shows "Paginated JSON API fetch with bearer auth and retry" | **gh** same README |
| OpenAI (`ruby-openai`, chat with streaming and function calls) | none as a client SDK. `http.HttpStream` streams SSE; first-party `examples/llm-gateway` proxies streaming chat completions; `grammar` constrains model output. Community `0xZKnw/blood-llm-api` is server-side schemas only | Request/response types, tool-call loop, stream parser | **gh** https://github.com/anomalyco/blood/tree/dev/examples/llm-gateway (README read), https://github.com/0xZKnw/blood-llm-api |
| GitHub (`octokit`, release notes lookup) | none | One or two GET calls by hand. `git` (first-party) reads local repositories only | **doc** |
| Intercom (`intercom-rails`) | none | It is a JavaScript snippet plus an HMAC-SHA256 of the user id; `std.crypto` has HMAC-SHA256 | **not found** |

## 9. File storage and images

Rails side: ActiveStorage (`Disk`, S3, Cloudflare R2), four attachments (`profile_image` with two WebP variants, account and Plaid logos, export ZIP), `image_processing` + libvips, 7-day signed URLs.

| Rails uses | Blood option | Maturity | Missing for this app | Evidence |
|---|---|---|---|---|
| ActiveStorage (blobs, attachments, variants, signed URLs) | none | | The `active_storage_*` tables and key scheme, direct uploads, signed URLs, by hand | **not found** |
| Disk service | `std.sys.Fs` | std | | **doc** `blood guide std` |
| S3 / R2 (`aws-sdk-s3`) | **none merged.** Open first-party PRs: #872 (`s3.sigv4` signer and presigned URLs), #1116 (S3-compatible client), #1286 (multipart, batch delete). Community `adonm/blood-aws` (SigV4 signer, presigned URLs, S3 XML codecs; 0 stars, Apache-2.0, created 2026-12-23) | PRs unmerged; community experimental | Until a PR lands: sign requests by hand (`std.crypto` HMAC-SHA256 is there) or use the community package | **gh** https://github.com/anomalyco/blood/pull/1116, https://github.com/anomalyco/blood/pull/872, https://github.com/adonm/blood-aws; **not found** in `blood guide packages` |
| libvips resize and WebP conversion | `image`, first-party: decode PNG/JPEG/GIF/WebP/BMP, `resample` (Lanczos), encoders | no marker | WebP encode is lossless only (the app asks for quality 80, i.e. lossy). "No EXIF rotation" applied. Crop-to-fill by hand | **src** `S/by-name/image/README.md` |

## 10. Email

Rails side: ActionMailer, 3 mailers (confirmation, invitation, password reset), SMTP with TLS on port 465, `deliver_later`, Letter Opener in development.

| Rails uses | Blood option | Maturity | Missing | Evidence |
|---|---|---|---|---|
| SMTP delivery | **none** | | An SMTP client, MIME building, multipart text+HTML | **not found**: grep `smtp` over `S/by-name` = 0; issue search `smtp`, `feat(mail`, `feat(smtp` = nothing relevant |
| Email by HTTP API instead | `http.Client` against the provider's API (the app's own docs suggest Resend). Community SDKs exist only for Bento, Inboxjot and PostShiba | experimental | Changes self-hosters' configuration from SMTP settings to an API key | **gh** https://github.com/bentonow/bento-blood, https://github.com/inboxjot/inboxjot-blood, https://github.com/postshiba/postshiba-blood |

## 11. Observability

Rails side: Sentry (errors, 25% traces and profiles, Sidekiq integration), Logtail logger, Skylight APM, tagged request-id logging, `rack-mini-profiler`, `vernier`/`stackprof`.

| Rails uses | Blood option | Maturity | Missing for this app | Evidence |
|---|---|---|---|---|
| Rails logger with tags | `std.Log` + `log`, first-party: `Stderr`, JSONL `File` with rotation, `Ring`, `Filter` (level, prefix, from env), `With` (static fields) | no marker | | **src** `S/by-name/log/README.md` |
| Logtail | no SDK. `log.otlp`, first-party: batched OTLP/HTTP exporter for logs and spans, configured by the standard `OTEL_EXPORTER_OTLP_*` variables | no marker; depends on `http` | Whether the Logtail endpoint accepts OTLP was not checked | **src** `S/by-name/log.otlp/README.md` |
| Sentry | **no SDK** | | Error grouping, breadcrumbs, release tagging. Possible route is OTLP (below); not verified | **not found**: issue search `sentry`, `feat(sentry` = 0; awesome lists |
| Tracing (Sentry traces, Skylight) | `otel`, first-party: spans, W3C propagation, samplers, OTLP/HTTP exporter with retry | "Tracing only: OTLP Metrics and Logs signals are not yet implemented" (in `otel`; logs go through `log.otlp`) | No automatic instrumentation of `http` or `sql` beyond `sql.SlowLog`; no gRPC transport | **src** `S/by-name/otel/README.md` |
| Metrics | `metrics`, first-party: Prometheus counters, gauges, histograms, text exposition | no marker | Needs a scrape endpoint and a Prometheus | **src** `S/by-name/metrics/README.md` |
| Profilers | `blood profile`, `blood bench`, `@budget` | toolchain | | **doc** `blood guide list` (topic `perf`) |

## 12. Realtime

Rails side: ActionCable over Redis in production, Turbo Streams broadcasts (`broadcast_*`, `turbo_stream_from` in 14 files).

| Rails uses | Blood option | Maturity | Missing | Evidence |
|---|---|---|---|---|
| ActionCable (WebSocket) | `http` WebSocket frame codec, accept-key and a client (`ws_client`); upgrade through `Outcome.Upgrade` | part of `http` | No channel/subscription layer and no ActionCable protocol, so the stock Turbo JavaScript client cannot subscribe unchanged | **src** `S/by-name/http/websocket.blood`, `http/client/ws_client.blood` |
| Turbo Streams broadcasts | `http` SSE: `sse_writer`, in-memory `SseHub` (one reactor), plus `redis` pub/sub or `pg` `LISTEN`/`NOTIFY` to fan out between processes | part of `http` | Turbo can take streams from an SSE source, but signed stream names, the broadcast helpers and rendering are by hand | **src** `S/by-name/http/sse_writer.blood`, `http/server/sse_hub.blood`, `http/README.md` |

## 13. Data formats

| Rails uses | Blood option | Maturity | Missing | Evidence |
|---|---|---|---|---|
| `csv` | `csv`, first-party | no marker | Already used by `csvimport/` | **ran** by the trial (`csvimport/README.md`) |
| `rubyzip` (family data export) | `zip`, first-party: bounded reader, deterministic writer, Deflate | no marker | Encrypted archives are refused (`Unsupported { feature: Encrypted }`); ZIP64 is handled | **src** `S/by-name/zip/README.md` |
| `redcarpet` (assistant messages) | `md`, first-party: CommonMark 0.31.2 and GFM to HTML; raw HTML escaped by default | no marker | Redcarpet option parity (autolink, tables, fenced code) not compared | **ran** (heading; raw `<script>` escaped); **src** `S/by-name/md/README.md` |
| i18n (`config/locales`, used in 176 files), `i18n-tasks` | none first-party. `yaml` reads the locale files. Community `parlajs/parla-blood` ("Experimental typed i18n ... ICU or MessageFormat 2", 0 stars) | experimental | Lookup with fallbacks, pluralisation, `l()` date and number formats. Rails' YAML format is not ICU | **not found**: grep `i18n|locale` over `S/by-name` = 0; **gh** https://github.com/parlajs/parla-blood |
| Money, `config/currencies.yml` | `decimal`, first-party ("early" in the index); the trial's own `money/` package | early | Done in the trial | **ran** by the trial |
| Dates and time zones (`tzinfo`) | `std.time` (`DateTime`), `time`, first-party (TZif reader, system zone loader) | no marker | No calendar-date type with arithmetic; the trial keeps days since epoch | **src** `S/by-name/time/README.md` |
| UUIDs | `std.uuid` (in the std file list); `pg.Uuid` | | | **ran** `blood map 'std.*'` file list |
| JSON, YAML, TOML, XML | `std.json`, `yaml`, `toml`, `xml`, first-party | | | **doc**; `yaml`, `toml`, `xml` READMEs present in `S/by-name` |

## 14. Configuration and secrets

| Rails uses | Blood option | Maturity | Missing | Evidence |
|---|---|---|---|---|
| `dotenv-rails`, `ENV.fetch` everywhere | `config`, first-party: `.env` and TOML layers, env keys, `@derive(config.Config)`, `std.Redacted<T>` so secrets stay out of errors | no marker | | **ran** (dotenv parse); **src** `S/by-name/config/README.md` |
| Rails encrypted credentials | none | | The app already falls back to env vars when self-hosted | **not found** |
| `rails-settings-cached` (settings in the DB) | none | | A `settings` table read through `sql`, cached with `cache` | **not found** |

## 15. Testing tools

| Rails uses | Blood option | Maturity | Missing | Evidence |
|---|---|---|---|---|
| Minitest (191 test files) | built-in `test "..." { }` blocks, `assert`, `std.test.assert_eq`, seeds, `--fuzz`, `--replay`; sanitizer modes | toolchain | Already in use | **ran** by the trial; **doc** `blood guide testing` |
| Fixtures | none as a framework; JSON files read in tests (the trial's `fixtures/`) | | No YAML-to-table loader | trial |
| `mocha` stubs, `climate_control` | services and `provide` layers replace mocks; test layers `Clock.Test`, `Env.Test`, `Random.Fixed`, `MemFs`, `Stdio.Capture` | std | | **doc** `blood guide testing` |
| VCR + WebMock (cassettes for OpenAI, Plaid, Stripe, Synth, GitHub) | `http.Client.Stub` (answers offline), `Call.Loopback`, in-memory `http` testkit (`call_req`), `sql.Recorder`, `sql.sqlite.Memory` | part of `http`/`sql` | **No record-and-replay**: the existing YAML cassettes cannot be loaded; responses must be turned into stub fixtures | **src** `S/by-name/http/README.md`, `http/app/testkit.blood`, `S/by-name/sql/README.md` |
| Capybara + Selenium (10 system tests) | **none** | | Browser tests stay outside Blood and drive the built binary | **not found**: `blood guide packages`; awesome lists |
| Property and model tests (no Rails equivalent) | `verify`, first-party: properties with shrinking, model checking, linearizability, simulation, mutation checks | no marker; fails bare `blood lint` (see `CLAUDE.md`) | Already in use | **ran** by the trial; **src** `S/by-name/verify/README.md` |
| SimpleCov, Brakeman, RuboCop, erb_lint | `blood lint` (also `--dead`), `blood check` | toolchain | No coverage report or security scanner found | **doc** |

## 16. Deployment

| Rails uses | Blood option | Maturity | Missing | Evidence |
|---|---|---|---|---|
| Docker image (Ruby slim + libvips + libpq), `web` and `worker` services | `blood build` gives one native binary (needs Clang 16+); `blood-trial/Dockerfile` already builds the toolchain image. Release archives exist for macOS arm64, Linux x86-64 and arm64, and (from 0.0.21) Windows x86-64 | pre-alpha | A reverse proxy container for TLS and static files becomes part of the compose file. Pure-Blood packages remove the `libpq` and `libvips` system dependencies | **doc** `blood guide packages`; **gh** https://github.com/anomalyco/blood/releases/tag/v0.0.21 |
| GitHub Actions | `.github/workflows/blood.yml` already runs `ci.sh` | | | repository |
| Community tooling | `anomalyco/bpack` (builds OCI images from Dockerfiles without a daemon), `grisetio/blood-nix`, `sakompella/blood.nix` | | Not evaluated | **gh** https://github.com/anomalyco/bpack |

## Go-to choices

Where one clearly exists. "First-party" means shipped from `anomalyco/blood` and fetched by `blood pkg add`.

| Role | Go-to | Note |
|---|---|---|
| Database | PostgreSQL through `pg` (first-party) | The only Postgres driver; already proven by `store/` |
| Query layer | `sql` + `sql.pg` (first-party) | Clear favourite: every first-party example uses it. It is not an ORM, and there is no ORM to prefer |
| Migrations | `sql.migrate` (first-party) | The only one; forward-only. While Rails owns the schema, keep using Rails migrations |
| Cache | `cache` in process, `redis` across processes (both first-party) | |
| Job queue | **none** | Build on `redis` or Postgres + `schedule`, or keep Sidekiq |
| Cron | `schedule.CronSchedule` (first-party) | Expression evaluation only |
| HTTP stack | `http` (first-party) for server, router and client, behind a TLS-terminating proxy | The vendor's own advice for production TLS |
| Templating / UI | `http.HtmlBuf` + `SafeHtml` in code; keep Turbo, Stimulus, Tailwind and D3 as static assets | No template engine yet (PR #2003 open). The first-party HTMX example is the closest precedent |
| JSON API | `std.json` + `@derive(http.Api)` | |
| Auth building blocks | `http.Cookie` signing, `std.crypto` (HMAC, SHA-2, AES-GCM, Argon2), `jwt` (HS*/EdDSA), `ratelimit` | All unaudited. No go-to for bcrypt, CSRF, sessions, TOTP or an OAuth provider |
| Outbound HTTP and vendor APIs | `http.Client` with `execute_with_retry` | No SDKs |
| Observability | `std.Log` + `log` sinks, `log.otlp` and `otel` to an OpenTelemetry collector, `metrics` for Prometheus | No Sentry, Logtail or Skylight client |
| Config | `config` (first-party) | |
| Data formats | `csv`, `zip`, `md`, `yaml`, `decimal`, `time`, `image` (all first-party) | |
| Test tooling | built-in `blood test`, `verify`, `http.Client.Stub`, `sql.Recorder`, std test layers | No browser driver, no cassette replay |
| Deployment | `blood build` binary in a slim container, reverse proxy in front | |

## Gaps with no Blood option

Three ways out are given where they apply: write it in Blood, call C through FFI (`blood guide ffi`: `extern service`, `ffi: Ffi { symbols, libs, c_sources }`, `Dep { allow_ffi: true }`), or keep it outside Blood. The C libraries named are suggestions I did not build against.

| Gap | Write by hand | C FFI | Keep outside Blood |
|---|---|---|---|
| ORM behaviour (associations, validations, callbacks, delegated types, STI) | Yes: this is the bulk of the port. Plain functions over `sql`, as `store/` does | No | Rails keeps owning the schema during the transition |
| Job queue, retries, dashboard | A Postgres- or Redis-backed queue on `sql`/`redis` + `schedule` + `std.tasks` | No | Keep Sidekiq and call Blood from it (see `notes/blood-ffi.md`: loading a Blood library from Ruby is "NOT STATED" in the docs), or run a separate Blood worker with its own queue |
| HTML templates (316 ERB files) | Functions on `HtmlBuf`; or wait for PR #2003 | No | Keep Rails rendering views and move only JSON/API endpoints first |
| `multipart/form-data` uploads | A parser (issue #2560 is open) | Possible, not needed | Let the reverse proxy or Rails take uploads |
| bcrypt verification of existing passwords | Port bcrypt (or wait for PR #1110), then rehash to Argon2 on login | Openwall `crypt_blowfish` vendored through `Ffi.c_sources`, or `crypt_r` from libxcrypt on Linux | A one-endpoint login service in Ruby |
| Sessions and CSRF | Signed-cookie session id + a `sessions` table (the app already has one); CSRF token by hand or PRs #1110/#1528 | No | |
| TOTP and QR | TOTP on `std.crypto.hmac_sha1` + `std.enc.base32`; QR via community `blood-qr` | `libqrencode` for QR | Render the QR in the browser with a JS library |
| OAuth 2 provider (Doorkeeper) | Authorization-code + token endpoints over the existing `oauth_*` tables | No | Keep Doorkeeper in Rails in front of the API |
| ES256 JWT (Plaid webhooks) | Assemble from `tls.ecdsa_verify` + `std.json` + base64url (unaudited) | OpenSSL `libcrypto` (`ECDSA_verify`), in line with the vendor's "link an audited native library over FFI" | |
| ActiveRecord-encrypted columns | Decode Rails' envelope and key derivation over `std.crypto` AES-GCM | OpenSSL `libcrypto` | Re-encrypt the two columns under a new scheme during migration |
| Production TLS (server, and client to Postgres, Redis, vendors) | No: the pure-Blood stack is the unaudited part | OpenSSL, as the vendor suggests | Proxy in front for inbound. For outbound there is no documented drop-in: `pg`, `redis` and `http` all use the Blood TLS |
| SMTP | An SMTP client over `tls.io` (port 465 implicit TLS) | `libcurl` (it speaks SMTP) | An HTTP email API, or a local relay such as Postfix that accepts plain SMTP on localhost |
| S3 / R2 | SigV4 by hand, community `blood-aws`, or wait for PRs #872/#1116 | `libcurl` (has built-in AWS SigV4) | Disk storage only, or presign in a sidecar |
| Lossy WebP thumbnails, EXIF orientation | Use PNG/JPEG output from `image` instead | `libvips` or `libwebp` | An image proxy |
| Vendor APIs: Stripe, Plaid, OpenAI, Synth, GitHub | JSON clients on `http.Client`; webhook verification pattern from `bench/everyday/webhook-hub` | No | A small Ruby service wrapping the official gems |
| Sentry, Skylight, Logtail | Sentry envelope client by hand | `sentry-native` (C SDK) | Send OTLP to an OpenTelemetry Collector and let it forward |
| i18n | YAML lookup with fallback and plural rules; or the app's own rule ("hardcode strings in English for now") | ICU4C (heavy) | |
| ActionCable protocol | SSE for Turbo Streams instead | No | |
| Pagination, settings store, state machines, flash, strong parameters | Small, by hand | | |
| Browser system tests | No | No | Capybara/Selenium (or any browser driver) pointed at the Blood binary |
| VCR cassettes | Convert recorded responses into `http.Client.Stub` fixtures | | |
| Tailwind build | No | No | Tailwind's standalone CLI in the build |

## Open questions

1. **What changed after 0.0.19.** This survey read the 0.0.19 packages. 0.0.20 and 0.0.21 shipped the same day; I read their release notes only. Whether 0.0.21 includes PBKDF2/scrypt (PR #885) and `pg` `Config.options` (PR #976) was not checked.
2. **Whether the open PRs will merge, and when.** #1110 (bcrypt, CSRF), #1528, #1453 (OAuth/OIDC client), #872/#1116/#1286 (S3), #855/#2003 (HTML templates), #884/#1025/#1232 (MySQL) were all opened 2026-12-23 by repository collaborators. There is no public roadmap: blood-lang.org is a single landing page, the repository has no Discussions, and I did not read the Discord (https://discord.gg/blood-lang).
3. **Nothing network-facing was run by me.** `http` (server and client), `redis`, TLS to any host, `otel`/`log.otlp` export and `image` were read, not executed. Docker was out of bounds for this task, so no Redis server was available.
4. **TLS 1.3 only.** Whether every endpoint the app calls (Plaid, Stripe, OpenAI, Synth, GitHub, SMTP relays, managed Postgres/Redis) accepts TLS 1.3 without client fallback was not tested.
5. **OTLP as a path to Sentry and Logtail.** Not verified against either vendor.
6. **Community packages are unvetted.** I read descriptions, and README heads for `artery` and `blood-pgkit`; I did not fetch, build, test or audit any. Their claims are their authors'. Other "awesome-blood" lists exist (`neiii`, `ExtraBinoss`, `Ucok23`, `hashgraph-online`; copies saved in `S/awesome-*.md`) and are changing daily.
7. **`artery` in particular.** It claims an ORM, sessions, auth, payments and workflows in 58 modules after one day of history and twelve tags. Whether any of it talks to a real PostgreSQL was not determined; its README says stores are in-memory behind traits.
8. **Reading Rails-written data.** Cookie sessions, signed IDs, ActiveRecord encryption and ActiveStorage keys all have Rails-specific formats. Which of them must be read by Blood, rather than reissued at cut-over, is a product decision.
9. **Calling Blood from Sidekiq (or Ruby at all).** Still "not stated" in the docs (`notes/blood-ffi.md`); it decides whether "keep Sidekiq" is a real option.
10. **`blood-qr` output formats** and **`md` versus Redcarpet option parity** were not compared.

## Sources

Commands run (all in `S/survey` unless noted): `blood guide list`, `blood guide packages`, `blood guide std`, `blood guide testing`, `blood new survey`, `blood pkg add <40 packages>`, `blood map 'std.crypto.*' --all`, `blood map 'std.*' --all --limit 100000` (351 std files), `blood map --sig ...`, `blood test` (5 passed).

GitHub, read through `gh api` on 2026-12-23:
- Repository: https://github.com/anomalyco/blood (created 2026-12-12, default branch `dev`, MIT, about 7,200 stars, 1,396 open issues and PRs, Discussions off). Directory listings of `pkg/`, `apps/`, `examples/`, `docs/`, `bench/`. `pkg/` on `dev` also has `lua` and `core`, which `blood guide packages` in 0.0.19 does not list.
- Releases: https://github.com/anomalyco/blood/releases (v0.0.19 2026-12-22, v0.0.20 and v0.0.21 2026-12-23).
- READMEs: https://github.com/anomalyco/blood/blob/dev/examples/README.md, https://github.com/anomalyco/blood/tree/dev/examples/llm-gateway, https://github.com/anomalyco/blood/blob/dev/bench/everyday/README.md.
- Issue and PR searches of the form `repo:anomalyco/blood <term>` for: stripe, plaid, sentry, S3, smtp, job queue, sidekiq, ORM, template engine, bcrypt, csrf, session, multipart, websocket, pbkdf2, totp, mysql, i18n, openai, migration, email, `feat(mail`, `feat(queue`, `feat(jobs`, `feat(auth`, `feat(html`, `feat(orm`, `feat(sentry`, `feat(stripe`, `feat(i18n`, `qr code`, `HtmlBuf`, `form-data`.
- Repository searches: `topic:blood-lang` (174 results), `"package.blood" in:readme`, `blood orm`, and a code search for `filename:package.blood "source: .Blood"` (1,041 hits). Results about blood donation, blood glucose and similar were discarded; nothing from `jkindrix/blood` was used.
- Website: https://blood-lang.org/ (landing page only; links to GitHub, Discord and `llms.txt`).
