# Building features in parallel (2026-12-24)

Several agents build the rest of the native app at once, each in its own worktree. These rules
keep their work mergeable. They bind every feature branch until the integration pass.

## Who owns what

- `ledger/`, `db/`, `screen/`, `app/` are the running app. Only the branch that is told so may
  edit them. Every other branch reads them and depends on them, and changes nothing in them.
- The ported packages (`money`, `balance`, `holding`, `transfer`, `series`, `csvimport`, `anchor`,
  `income`, `sheet`, `rules`, `budget`, `market`, `search`, `store`) are read-only for feature
  branches too. Use them; if one is wrong for the native app, wrap it and write the reason down.
- A feature is one or more NEW packages named in its brief. Shared files (`workspace.blood`,
  `ci.sh`'s lint line, `package.lock`, `blood-trial/README.md`, `CLAUDE.md`, `bin/dx`) get the
  smallest possible change: one member, one lint name, one README row, one command.

## Shape of a feature package

1. **Rules without I/O.** Plain types and functions that decide everything, as `ledger.Book` does.
2. **A service** (`pub service X { ... }`) with typed `fails`, a layer in memory and a layer on
   SQLite (`needs { sql.Db }`). One body of contract tests runs against both layers.
3. **Its own tables only.** Export `pub fn migrations() -> Vec<sql.Migration>` using only the
   version numbers of your range (below). Refer to accounts and transactions by their ids
   (`accounts.id`, `entries.id`); do not alter those tables. A change is atomic in the file.
4. **A panel**, where the feature has something to show: state, messages, `update` and `draw` with
   no I/O, built like `screen/` and tested with the headless window (`screen.Desk` or a copy of its
   approach). Do not wire it into the app's window; the integration pass does that.
5. **`README.md`** with the API, the behaviour, differences from Rails, test counts, and a section
   **"Integration notes"**: exactly what the integration pass must do to wire the feature in
   (ledger operations it needs, where the panel goes, migrations to add, open questions).

## Migration version ranges

| Range | Owner |
|---|---|
| 1 to 99 | `db/` (the app) |
| 100 to 199 | categories and tags |
| 200 to 299 | transfers |
| 300 to 399 | budgets |
| 400 to 499 | import |
| 500 to 599 | rules |
| 600 to 699 | portfolio (trades, holdings, prices) |
| 700 to 799 | rates |
| 800 to 899 | server (sessions, settings) |

## Fidelity and the Rails reference

See DECISIONS.md. Rails is the reference for behaviour worth keeping and the source of test
values (`bin/dx rails`, `tools/oracle/`); where Rails is wrong the native app is right and the
difference is written down. One person first, a family later (DECISIONS.md section 8); no memberships or tenancy code yet.

## Tests and tools

- `bin/dx test` and `bin/dx linux` are the gates; both must pass before a branch is handed over.
- Laws go in `verify` property tests. Fault injection goes through `bin/dx mutate` only.
- Scratch files go in the private folder named in your brief, never in the repository.
