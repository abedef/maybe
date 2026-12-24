# Journal spike (ledger package only)

Question: can the ledger's six writes be kept as an append-only journal with who, when and previous values, with undo and redo of one specific event, and with period snapshots that go dirty, without changing what the ledger decides? Authority: `blood-trial/DECISIONS.md` sections 8 to 11 and 14. Several things there are marked implementer's choices; if the spike shows one is wrong, say so rather than work around it.

Two parts. **Part A** (journal, replay, undo, redo) is the session's job. **Part B** (period snapshots) does not depend on undo and may be handed back unfinished, with what was learned.

## Before starting
- Load the `blood` skill. Do not guess syntax; use `blood guide`, `blood show --docs`.
- Start from the integration branch after `port-edit` has merged. The spike needs edit, delete and never-reused ids: `ledger/book.blood` (`create_account` :63, `edit_account` :83, `delete_account` :104, `add_transaction` :117, `edit_transaction` :131, `delete_transaction` :145; `Book.last_account`, `Book.last_transaction` :10-12). Line numbers are from `origin/port-edit`.

## Scope
- New files in `blood-trial/ledger/`: `event.blood`, `journal.blood`, `snapshot.blood`, `journal_tests.blood`, `snapshot_tests.blood` (names are suggestions).
- One permitted change to an existing file: **add** restore functions to `ledger/book.blood`, for example put back a transaction with its id, put back an account with its id and its transactions, re-add with a given id for redo. This is needed because `add_transaction` and `create_account` always assign `last + 1` (:65, :120) and the checks (`Book.check` :170, `Book.account_at` :17, `Book.transaction_at` :24) are private methods on the type, which another file cannot call (`.claude/skills/blood/references/language.md:61`). Each restore function is checked by those same private rules. No existing function, signature or rule changes. `book.blood` stays the only place that decides; the journal never repeats a rule.

## Out of scope
- `db`, SQLite, any `events` table; `screen`, `app`, `web`; the server, wire or JSON forms, logins, idempotency keys.
- `categories`, `rates`, `portfolio*` and the Rails-faithful libraries (`balance` internals, `store`, `holding`, `sheet`, `income`, `budget`, `series`).
- Changing `service Ledger` (`ledger/types.blood:142-154`, eight calls) or `ledger.Request`/`Reply` (`ledger/request.blood`). History, undo and redo go in a second service (working name `Journal`).
- Estimates for dirty values, multi-currency, performance numbers, compatibility of stored events, export and import events.

## Event shape
Every event carries:
- `id`: its position in the journal, from 1, never reused.
- `author`: a member id from a service in `needs` (working name `Member`); tests provide a fixed one. One member for now; the field is never optional.
- `at`: read through a clock service in `needs` (`std.sys.Clock`, as `app/host.blood:19` does); tests provide a fixed or stepping clock. No other source of time.
- `version`: the format version, a constant.
- `payload`: the decided result, not the request, so replay never re-runs trimming or id assignment. Reversible changes carry the previous values:
  - `AccountCreated { account }` (the full `Account`, id and currency included)
  - `AccountEdited { before, after }`
  - `AccountDeleted { account, transactions }` (every removed `Transaction` with its id; today only a count is returned)
  - `TransactionAdded { transaction }`
  - `TransactionEdited { before, after }`
  - `TransactionDeleted { transaction }`
  - `Undone { event }` and `Redone { event }`, each naming the id of the original event.

## Replay
A pure function from a list of events to a `Book` (no services, no clock). `Book`'s fields are public, so replay applies recorded results directly and does not ask `Book` to decide again. `last_account` and `last_transaction` are the highest ids in any `AccountCreated` or `TransactionAdded` event, undone or not; nothing else stores them. `Undone` and `Redone` are replayed from the payload of the event they name. A journal that cannot be applied is a typed failure, not a trap.

## Undo and redo
- Both append one event. Nothing already in the journal is changed or removed.
- Undo of an edit restores `before`; of an add, removes it; of a transaction delete, puts it back with its old id; of an account delete, puts back the account and its transactions with their old ids (one event reversed, so not a cascade).
- Redo names an undone event and restores what the undo took away, ids included.
- Whether an event is currently undone is decided by the latest `Undone` or `Redone` naming it.
- Refusal rule: the reversal is checked against the book as it is now by `Book`'s own rules, through the restore functions. If they refuse, the journal is unchanged and the caller gets the typed reason. An undo never undoes anything else to make room. Cover at least: undoing a transaction delete after its account was deleted (`UnknownAccount`); undoing an account edit that would now give `OpenedTooLate` or `HasTransactions`.
- Not undoable, each a typed refusal: `AccountCreated` (a checkpoint; delete the account instead), an event already undone and not redone, an `Undone` or `Redone` event itself, an unknown id, a redo of something not undone.
- `fails`: a new enum for these with one variant wrapping `ledger.Refusal`. No strings, no panics.
- Expect surprises (the owner's instruction is to build it as it is and let it break). Example: edit E1 then edit E2 of the same transaction, then undo E1, puts back E1's `before` and discards E2's values. Do not design around such cases; list them.

## Part B: period snapshots and dirty marking
- A snapshot holds, per account, the balance at the start of a week, month or year (the balance at the end of the day before), plus the id of the last event it includes.
- All of it lives in `snapshot.blood`. Do not edit `ledger/balances.blood`. Reuse its anchor trick (`balances.blood:16-37`): an opening anchor dated the day before the period start, carrying the snapshot's balance, then only the transactions on or after the period start. `track`, `Track` and `balance_on` are free private items and can be called from a sibling file (`language.md:55`).
- Period starts are written in `ledger` with `std.time`, which `ledger/day.blood` already uses. Do not add a dependency on `series`; copy the week, month and year rules of `series/day.blood:41-60` and say so.
- Dirty rule: an event that changes anything dated D for an account marks every snapshot of that account whose period starts after D as dirty. A change to its opening balance or opening day marks all of them. Deleting the account removes them. Other accounts' snapshots are untouched.
- Lazy: a dirty snapshot is recalculated when next read, from the nearest clean earlier snapshot or from the opening, and is then clean.
- Snapshots are derived: deleting all of them changes no answer.

## The Blood way
- Clock and member are services in `needs`, supplied by `provide` layers. The journal's store in the spike is a layer in memory; keep replay, undo checks and snapshots pure and free of `Mutex` (it does not link for WebAssembly, `web/README.md` integration note 2).
- Every failure is typed in `fails`.
- Laws are `verify` property tests over generated sequences of operations, in the style of `ledger/laws_tests.blood`.

## Pass or fail: named property tests
Part A:
1. `replay is deterministic`: replaying the same journal twice gives equal books.
2. `replay equals the ledger`: for any sequence of the six operations, refused ones included, the book reached by calling `Book` directly equals the replay of the journal those operations produced, and a refused operation appends nothing. With undo and redo mixed in, the book the journal layer holds always equals the replay of its journal.
3. `undo then redo restores exactly`: after undo and redo of any undoable event, the book equals the book before the undo, ids and last ids included.
4. `a refused undo changes nothing`: journal length and book are unchanged, and the reason is typed.
5. `every event has an author and a time, and ids only grow`.

Part B:
6. `a snapshot plus the events after it equals a full replay`: for every period start, balances computed from the snapshot forward equal balances from a full replay.
7. `a change before a snapshot marks it dirty`: every later snapshot of that account is dirty, no other is, and reading it recalculates to the full-replay value.

There is deliberately no law "an undo equals the journal without that event": it is false here, because an undone add still raises `last_transaction` and because events store results (see the E1, E2 example).

Then run `bin/dx mutate` with a handful of one-line faults in the new code (skip a refusal check, swap before and after, drop a dirty mark); each must be caught.

Report as findings, not as things to work around: a Blood limitation that blocks this shape, or a `Book` rule that makes replay and direct use disagree.

## Gates
- Inner loop: `blood test` in `blood-trial/`, narrowed to the ledger tests.
- If this machine is busy: `bin/dx on dell test -k ledger`. On `dell` the `screen` and `app` tests are refused and the command exits non-zero for that reason (CLAUDE.md). A pass there means every `ledger` test passes and lint has no finding in `ledger`; say which it was. Whether `-k` avoids the refusal there has not been checked.
- Finish gate: `bin/dx on dell linux` once (the full gate, as CI runs it).

## Existing tests and fixtures
- `ledger/ledger_tests.blood` and `ledger/laws_tests.blood` must pass unchanged. Do not edit or delete a case. They are the guard on the additions to `book.blood`.
- `db/contract_tests.blood` is where a journal layer would later be a third body. Do not touch `db`.
- Rails fixtures in `blood-trial/fixtures/` are not involved: Rails has no journal. Never edit an expected value; the spike's code must not read fixtures. Record the journal in `ledger/README.md` under the differences from Ruby.

## Hand back
The new files and the functions added to `book.blood`; test names and counts for part A and part B separately; the `bin/dx mutate` result; the list of undo cases that refuse or surprise; whether one journal with account creation as a checkpoint held up; and a recommendation for the `db` step (an `events` table with the current tables as a rebuildable projection, or the tables dropped).
