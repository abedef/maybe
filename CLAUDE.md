# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Common Development Commands

### Development Server
- `bin/dev` - Start development server (Rails, Sidekiq, Tailwind CSS watcher)
- `bin/rails server` - Start Rails server only
- `bin/rails console` - Open Rails console

### Testing
- `bin/rails test` - Run all tests
- `bin/rails test:db` - Run tests with database reset
- `DISABLE_PARALLELIZATION=true bin/rails test:system` - Run system tests only, as CI does (use sparingly - they take longer)
- `bin/rails test test/models/account_test.rb` - Run specific test file
- `bin/rails test test/models/account_test.rb:42` - Run specific test at line

### Linting & Formatting
- `bin/rubocop` - Run Ruby linter
- `npm run lint` - Check JavaScript/TypeScript code
- `npm run lint:fix` - Fix JavaScript/TypeScript issues
- `npm run format` - Format JavaScript/TypeScript code
- `bin/brakeman` - Run security analysis

### Database
- `bin/rails db:prepare` - Create and migrate database
- `bin/rails db:migrate` - Run pending migrations
- `bin/rails db:rollback` - Rollback last migration
- `bin/rails db:seed` - Load seed data

### Setup
- `cp .env.local.example .env.local`, then `bin/setup` - Initial project setup (installs dependencies, prepares database). Requires PostgreSQL and Redis.
- `rake demo_data:default` - Load demo data (log in with `user@maybe.local` / `password`). `db:seed` alone does not create a user.

## Blood Port (`blood-trial/`)

The app is being rebuilt in [Blood](https://blood-lang.org), a pre-alpha language, in `blood-trial/` (a Blood workspace; one folder per package). The Rails app is the frozen reference and benchmark: do not change Rails code to suit the port.

**Read `blood-trial/DECISIONS.md` first.** In short: this is an experimental, Blood-native rebuild with its own schema, designed for a family and built for one person first, moving to a journal of every change (DECISIONS.md sections 8 to 15) and Blood's own UI toolkit, self-hosted on Linux. It is not a drop-in replacement, Rails is only a reference and benchmark, and pre-alpha Blood packages (TLS, crypto, UI) are to be used, not avoided.

**Before writing any Blood, load the `blood` skill** (`.claude/skills/blood/`, copied from the installed toolchain). No model was trained on Blood: do not guess syntax from Rust or Swift. Use `blood guide <topic>`, `blood map --sig 'pkg.*'` and `blood show --docs SYM`.

### Commands (`bin/dx help` lists all)
- `bin/dx test [-k TEXT]` - check, lint and test the Blood workspace (starts Postgres and Redis if needed)
- `bin/dx mutate FAULTS.json [-j N] [--run CMD] [-- test args]` - fault injection: each one-line fault runs in its own fresh copy of the workspace, so runs can never collide. `--run CMD` runs a shell command in each copy instead of `blood test`: `--run 'WEB_SMOKE=require web/smoke.sh'` tries faults in `web/page/*.js`
- `bin/dx on dell <cmd>` - copy this checkout to the build machine `dell` over ssh and run `bin/dx <cmd>` there (`test`, `linux`, `mutate`, `oracle`). Prefer it for gates and fault injection when this machine is loaded; a file argument must be a path inside the checkout
  - `bin/dx on dell linux` is the full gate there (all tests, as CI runs them). `bin/dx on dell test` runs natively and is faster, but `dell` has the Wayland headers installed, which makes Blood 0.0.19's `ui` fail to compile, so the `screen` and `app` tests are refused there and it exits non-zero; use it for every other package
  - `dell` is also a media centre: never start anything there that opens a window or plays sound, and never run the desktop app on it
- `bin/dx linux` - the same in a Linux container on a clean copy, as CI runs it
- `bin/dx linux-sh [-p] [-o DIR] '<cmd>'` - run a command in that container on a writable copy of `blood-trial/`; `/out` is `tmp/linux-out` here, `-p` publishes port 8443
- `bin/dx linux-build ENTRY -o PATH` - build a Linux executable and bring it back, e.g. `serverproof.server.main`
- `bin/dx app [-- FILE]` - build and open the desktop app (macOS) on its SQLite ledger file; `bin/dx app-shoot DIR` writes pictures of a scripted session without a display
- `bin/dx web` - build the app for the browser (WebAssembly) and serve it on this checkout's port (`bin/dx status` shows it) until Ctrl+C. Needs LLVM 23's `wasm-ld`, and on Linux `clang-23` (see `blood-trial/web/README.md`)
- `bin/dx web-test [--only=TEXT] [--headed]` - build the page and drive it in a headless browser with Playwright. `ci.sh` runs it last; it is skipped, with the reason, where LLVM 23, node, Playwright or a browser is missing, so it is the only gate over `web/page/*.js` and the WebAssembly build
- `bin/dx oracle [test files]` - run Rails tests in a container on the Ruby version in `.ruby-version` (default: the tests the fixtures came from). The Rails app does not run on the host Ruby
- `bin/dx rails <cmd>` - any command in the Rails container, e.g. `bin/dx rails bin/rails runner '...'` to get a reference value
- `bin/dx up | down [-v] | status | env | psql` - this checkout's Postgres and Redis
- `bin/dx wt new <name> | ls | rm <name>` - git worktrees in `../maybe-worktrees/`
- `bin/dx skill` - refresh the skill after upgrading Blood

Inside `blood-trial/`, the inner loop is edit then `blood test`; `./ci.sh` is the finish gate and is exactly what CI runs.

### Working in parallel
Every checkout (the main one and each worktree, including ones Claude creates) gets its own Docker project, ports and database on first `bin/dx` use, stored in the git-ignored `.env.dev`. Never hard-code a port or database URL: read `DATABASE_URL` (`eval "$(bin/dx env)"`). Tests that touch Postgres must create their own uniquely named schema and clean up.

### Rules for the port
- For fault injection (mutation testing) always use `bin/dx mutate`. Never write a script that edits files in place in a shared or scratch copy: two runs of such a script corrupt each other's results
- The pinned toolchain version is `blood-trial/.blood-version`; the Docker image and CI install exactly that
- `blood lint` exits 0 even with findings; `ci.sh` fails on any finding in our packages. Do not bypass it. It lints members by name because some Blood packages (`verify`, `tls`) fail a bare `blood lint`: add new workspace members to that line in `ci.sh`
- Fixtures in `blood-trial/fixtures/` were transcribed from Ruby tests and are the contract. Never edit an expected value to make a test pass; if one looks wrong, confirm against Rails with `bin/dx rails` and say so
- Implementation code must never read fixture ids or contain tables of expected answers
- Money is `decimal.Decimal`, never a float. Blood's decimal silently rounds past about 28 significant digits
- Write Blood the Blood way: outside dependencies (clock, database, rate lookup) are services in `needs` supplied by `provide` layers, failures are typed in `fails`, and laws are checked with `verify` property tests
- Each package README lists its differences from the Ruby behaviour; keep it current

## Pre-Pull Request CI Workflow

ALWAYS run these commands before opening a pull request:

1. **Tests** (Required):
   - `bin/rails test` - Run all tests (always required)
   - `bin/rails test:system` - Run system tests (only when applicable, they take longer)

2. **Linting** (Required):
   - `bin/rubocop -f github -a` - Ruby linting with auto-correct
   - `bundle exec erb_lint ./app/**/*.erb -a` - ERB linting with auto-correct

3. **Security** (Required):
   - `bin/brakeman --no-pager` - Security analysis

4. **JavaScript** (when JS changed; CI runs both):
   - `npm run lint`
   - `bin/importmap audit`

Only proceed with pull request creation if ALL checks pass.

## General Development Rules

### Authentication Context
- Use `Current.user` for the current user. Do NOT use `current_user`.
- Use `Current.family` for the current family. Do NOT use `current_family`.

### Development Guidelines
- Prior to generating any code, carefully read the project conventions and guidelines
- Ignore i18n methods and files. Hardcode strings in English for now to optimize speed of development
- Do not run `rails server` in your responses
- Do not run `touch tmp/restart.txt`
- Do not run `rails credentials`
- Do not automatically run migrations

## High-Level Architecture

`.cursor/rules/` has longer versions of these guidelines, but `project-design.mdc` is partly outdated (e.g. it references `sync_data`, `balance_calculator.rb` and `provider/concepts/`, which no longer exist). Trust the code over it.

### Application Modes
The Maybe app runs in two distinct modes:
- **Managed**: The Maybe team operates and manages servers for users (Rails.application.config.app_mode = "managed")
- **Self Hosted**: Users host the Maybe app on their own infrastructure, typically through Docker Compose (Rails.application.config.app_mode = "self_hosted")

The mode is set by the `SELF_HOSTED=true` env var. Third-party providers are optional in self-hosted mode, so code must handle a missing provider (`nil`).

### Core Domain Model
`Family` is the tenant. It owns accounts, categories, tags, merchants, rules, budgets, imports and the Stripe subscription; users only belong to a family (as `admin` or `member`). Always scope queries through `Current.family`.

Two Rails delegated types form the core of the schema:
- **`Account`** → `accountable`: `Depository`, `Investment`, `Crypto`, `Property`, `Vehicle`, `OtherAsset` (assets); `CreditCard`, `Loan`, `OtherLiability` (liabilities). `classification` is a DB-generated column. The per-type controllers share `AccountableResource`.
- **`Entry`** → `entryable`: `Transaction`, `Trade`, `Valuation`. Shared fields (`date`, `amount`, `currency`, `name`) live on `Entry`; type-specific ones (category, merchant, tags, qty, price) live on the entryable. The per-type controllers share `EntryableResource`.

**Sign convention:** a negative `Entry#amount` is an inflow to the account (income, or paying down a credit card); a positive amount is an outflow (an expense). For a `Valuation`, `amount` is the absolute account value on that date.

**Transfers** pair an inflow and an outflow `Transaction`, and are auto-matched after syncs. `Transaction#kind` decides budget treatment: `funds_movement`, `cc_payment` and `one_time` are excluded from budget analytics, while `loan_payment` counts as an expense.

**User edits win:** models including `Enrichable` track `locked_attributes`. Automated sources (Plaid, rules, AI) must write through `enrich_attribute(s)`, which skips locked fields; user-facing edits should call `lock_saved_attributes!`.

### Balances and Syncs
Daily `Balance` and `Holding` records are derived data, recalculated from entries by `Balance::Materializer` and `Holding::Materializer`. Don't edit them directly: change entries, then call `entry.sync_account_later` or `account.sync_later`.

- **Manual accounts** calculate *forward* from the `opening_anchor` valuation, and `reconciliation` valuations reset the balance on their date
- **Linked (Plaid) accounts** calculate in *reverse* from the `current_anchor` valuation and ignore reconciliations

`Family`, `PlaidItem` and `Account` are `Syncable`. `sync_later` creates a `Sync` record (or widens the window of an incomplete one) and enqueues `SyncJob`, which calls that model's `Syncer#perform_sync`. Syncs nest: a family sync applies rules and spawns children for its Plaid items and manual accounts; a Plaid item sync imports raw data, processes it into domain models, then spawns account syncs. A parent only finalizes, and runs `perform_post_sync`, once all its children have. The daily auto-sync on page load (`AutoSync` concern) is currently commented out.

### Data Providers
External services live in `app/models/provider/` and are resolved at runtime by `Provider::Registry` from env vars or `Setting`:
- Swappable "concepts" (`exchange_rates`, `securities`, `llm`) have interfaces in `provider/*_concept.rb`
- Domain models access providers through their own `Provided` concern (e.g. `ExchangeRate::Provided`), not the registry directly
- Provider methods wrap work in `with_provider_response`, which turns raised errors into a `Provider::Response`; callers check `response.success?`

### CSV Imports
`Import` is an STI base class for `TransactionImport`, `TradeImport`, `AccountImport` and `MintImport`. An upload is parsed into `Import::Row` records, values are matched to domain records via `Import::Mapping` subclasses, then `ImportJob` publishes it. Imports can be reverted.

### AI Chat
`AssistantResponseJob` → `Assistant` → LLM provider. The assistant reads family data only through the functions in `app/models/assistant/function/`; register new ones in `Assistant::Configurable`.

### External API
`/api/v1/` controllers inherit from `Api::V1::BaseController`, which accepts Doorkeeper OAuth tokens or an `X-Api-Key` header (plain API keys, not JWTs).
- Scopes are `read` and `read_write`; enforce with `authorize_scope!(:read)` or `authorize_scope!(:write)`
- Responses use Jbuilder templates
- Rate limits: `Rack::Attack` (`config/initializers/rack_attack.rb`) and, per API key, `ApiRateLimiter`

### Background Jobs
Sidekiq queues are listed in `config/sidekiq.yml` and cron jobs (market data import, stale sync cleanup, security health checks) in `config/schedule.yml`.

### Frontend Architecture
- **Hotwire Stack**: Turbo + Stimulus. JavaScript is served by importmap with no bundler; add packages with `bin/importmap pin`
- **ViewComponents**: `app/components/DS/` holds design system primitives (`DS::Button`, `DS::Dialog`, `DS::Menu`...), `app/components/UI/` holds app-specific components
- **Stimulus Controllers**: Handle interactivity, organized alongside components
- **Charts**: D3.js for financial visualizations (time series, donut, sankey)
- **Styling**: Tailwind CSS v4.x with custom design system
  - Design system defined in `app/assets/tailwind/maybe-design-system.css`
  - Always use functional tokens (e.g., `text-primary` not `text-white`)
  - Prefer semantic HTML elements over JS components
  - Use `icon` helper for icons, never `lucide_icon` directly

### Multi-Currency Support
- Accounts and entries are stored in their own currency; conversion to `family.currency` happens at query time by joining `exchange_rates` (see `BalanceSheet`, `IncomeStatement`)
- Exchange rates come from the `exchange_rates` provider concept (Synth)
- `Money` objects handle currency conversion and formatting
- Historical exchange rates for accurate reporting

### Development Workflow
- Feature branches merged to `main`
- Docker support for consistent environments
- Environment variables via `.env` files
- Lookbook for component development (`/lookbook`)
- Letter Opener for email preview in development

## Project Conventions

### Convention 1: Minimize Dependencies
- Push Rails to its limits before adding new dependencies
- Strong technical/business reason required for new dependencies
- Favor old and reliable over new and flashy

### Convention 2: Skinny Controllers, Fat Models
- Business logic in `app/models/` folder, avoid `app/services/`
- Use Rails concerns and POROs for organization
- Models should answer questions about themselves: `account.balance_series` not `AccountSeries.new(account).call`

### Convention 3: Hotwire-First Frontend
- **Native HTML preferred over JS components**
  - Use `<dialog>` for modals, `<details><summary>` for disclosures
- **Leverage Turbo frames** for page sections over client-side solutions
- **Query params for state** over localStorage/sessions
- **Server-side formatting** for currencies, numbers, dates
- **Always use `icon` helper** in `application_helper.rb`, NEVER `lucide_icon` directly

### Convention 4: Optimize for Simplicity
- Prioritize good OOP domain design over performance
- Focus performance only on critical/global areas (avoid N+1 queries, mindful of global layouts)

### Convention 5: Database vs ActiveRecord Validations
- Simple validations (null checks, unique indexes) in DB
- ActiveRecord validations for convenience in forms (prefer client-side when possible)
- Complex validations and business logic in ActiveRecord

## TailwindCSS Design System

### Design System Rules
- **Always reference `app/assets/tailwind/maybe-design-system.css`** for primitives and tokens
- **Use functional tokens** defined in design system:
  - `text-primary` instead of `text-white`
  - `bg-container` instead of `bg-white`
  - `border border-primary` instead of `border border-gray-200`
- **NEVER create new styles** in design system files without permission
- **Always generate semantic HTML**

## Component Architecture

### ViewComponent vs Partials Decision Making

**Use ViewComponents when:**
- Element has complex logic or styling patterns
- Element will be reused across multiple views/contexts
- Element needs structured styling with variants/sizes
- Element requires interactive behavior or Stimulus controllers
- Element has configurable slots or complex APIs
- Element needs accessibility features or ARIA support

**Use Partials when:**
- Element is primarily static HTML with minimal logic
- Element is used in only one or few specific contexts
- Element is simple template content
- Element doesn't need variants, sizes, or complex configuration
- Element is more about content organization than reusable functionality

**Component Guidelines:**
- Prefer components over partials when available
- Keep domain logic OUT of view templates
- Logic belongs in component files, not template files

### Stimulus Controller Guidelines

**Declarative Actions (Required):**
```erb
<!-- GOOD: Declarative - HTML declares what happens -->
<div data-controller="toggle">
  <button data-action="click->toggle#toggle" data-toggle-target="button">Show</button>
  <div data-toggle-target="content" class="hidden">Hello World!</div>
</div>
```

**Controller Best Practices:**
- Keep controllers lightweight and simple (< 7 targets)
- Use private methods and expose clear public API
- Single responsibility or highly related responsibilities
- Component controllers stay in component directory, global controllers in `app/javascript/controllers/`
- Pass data via `data-*-value` attributes, not inline JavaScript

## Testing Philosophy

### General Testing Rules
- **ALWAYS use Minitest + fixtures** (NEVER RSpec or factories)
- Keep fixtures minimal (2-3 per model for base cases)
- Create edge cases on-the-fly within test context
- Use the helpers in `test/support/` for larger setups (e.g. `LedgerTestingHelper#create_account_with_ledger` for balance calculations)
- Shared behavior is tested by including modules from `test/interfaces/` (e.g. `SyncableInterfaceTest`, provider interfaces)
- External API calls are recorded with VCR in `test/vcr_cassettes/`; recording new ones needs live keys (see `.env.test.example`)
- Use `with_self_hosting` to test self-hosted behavior

### Test Quality Guidelines
- **Write minimal, effective tests** - system tests sparingly
- **Only test critical and important code paths**
- **Test boundaries correctly:**
  - Commands: test they were called with correct params
  - Queries: test output
  - Don't test implementation details of other classes

### Testing Examples

```ruby
# GOOD - Testing critical domain business logic
test "syncs balances" do
  Holding::Materializer.any_instance.expects(:materialize_holdings).returns([]).once
  assert_difference "@account.balances.count", 2 do
    Balance::Materializer.new(@account, strategy: :forward).materialize_balances
  end
end

# BAD - Testing ActiveRecord functionality
test "saves balance" do 
  balance_record = Balance.new(balance: 100, currency: "USD")
  assert balance_record.save
end
```

### Stubs and Mocks
- Use `mocha` gem
- Prefer `OpenStruct` for mock instances
- Only mock what's necessary