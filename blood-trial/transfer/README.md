# transfer

Finds, checks and drafts transfers: pairs of transactions that move money between two accounts of one family. A port of `Family::AutoTransferMatchable`, `Transfer`, `Transfer::Creator` and `Transaction::Transferable`.

The Ruby candidate search is one SQL query. Here it is a function over a `Ledger` held in memory; the only thing it asks for is an exchange rate, through a service. Nothing in this package reads a database or a clock.

Specification: `../spec/transfer.md`. Fixtures: `../fixtures/transfer.json` and `../fixtures/transfer_oracle.json`.

## Decision needed: the outflow's kind

Rails gives a credit card payment two different kinds depending on how the transfer was made, and this port reproduces both:

| Made by | Outflow kind comes from | Checking pays credit card |
|---|---|---|
| `Transfer::Creator`, here `draft` | the account the money goes **to** | `cc_payment` |
| `Family#auto_match_transfers!`, here `auto_match` (also `TransferMatchesController`) | the account the money **left** | `funds_movement` |

The second looks like a bug: an automatically matched loan payment is not counted as spending, as the comment on `loan_payment` in `transaction.rb` says it should be. To fix it, read the inflow's account in `Ledger.auto_match`; the oracle fixture would then have to be regenerated from a fixed Rails.

## Decision needed: transactions that cannot be deleted

In Rails, deleting a transaction that has been rejected twice in the same role (say, an inflow whose first two suggested outflows were both dismissed) fails with `ActiveRecord::InvalidForeignKey`: `has_one :rejected_transfer_as_inflow, dependent: :destroy` removes one row, and the foreign key of the second refuses. `Ledger.delete_transaction` reproduces this as the failure `RejectedTwice`. To fix it, drop the check; Rails would need `has_many`, or `on_delete: :cascade` as `transfers` has.

## Files

| File | Contents |
|---|---|
| `account.blood` | `Account`, `AccountStatus`, what a transfer to an account is called |
| `transaction.blood` | `Transaction`, `Kind`, `Purpose` |
| `ledger.blood` | `Ledger`, `Pair`, `Link`, `Status`, and the changes to a recorded transfer |
| `rates.blood` | the `ExchangeRates` service, its layers, `Quote` |
| `tolerance.blood` | the 5% rule with PostgreSQL's rounding |
| `matching.blood` | `candidates`, `candidates_of`, `auto_match` |
| `validation.blood` | `problems`, `Party`, `Side`, `Problem` |
| `draft.blood` | `draft`, `Request`, `Draft`, `NewTransaction` |
| `bench.blood` | benchmarks |
| `../tools/oracle/transfer.rb` | generates the oracle fixture by running Rails |

## Public API

```blood
let ledger = transfer.Ledger { accounts, transactions, links, rejected }

provide { transfer.ExchangeRates.Memory(quotes) } {
    let matches = ledger.auto_match(family)      // Vec<Match>, closest first
    ledger.record(matches)                       // adds pending links, sets the kinds
    let choices = ledger.candidates_of(id)       // for picking by hand; rejected ones are marked
}

provide { money.Currencies.File(path), transfer.ExchangeRates.Memory(quotes) } {
    let made = transfer.draft(accounts, family, transfer.Request { source, destination, date, amount })?
}
```

- `Ledger.candidates(family) -> Vec<Candidate> needs { ExchangeRates }`. `Candidate { pair, days_apart: DaysApart, rejected }`. Ordered by days apart, then the inflow's place in `transactions`, then the outflow's.
- `Ledger.candidates_of(transaction) -> Vec<Candidate> needs { ExchangeRates }`.
- `Ledger.auto_match(family) -> Vec<Match> needs { ExchangeRates }`. `Match { pair, inflow_kind, outflow_kind }`.
- `Ledger.record(matches)`; `Ledger.confirm(pair)`, `unlink(pair)` and `reject(pair)`, each failing `NotLinked { pair }`. `confirm` checks the rules again, as `update!` does, and also fails `Refused { problems }`. `Ledger.delete_transaction(id) fails { RejectedTwice }`.
- `problems(inflow: Party, outflow: Party, links) -> Vec<Problem>`: every rule broken, in Rails' order; `problem.message()` is Rails' text. `Party` is `.Missing`, `.Unposted(id)` (no entry) or `.Posted { transaction, side }`. `Ledger.side(id) -> Option<Side>` builds the side.
- `draft(accounts, family, request) -> Draft needs { money.Currencies, ExchangeRates } fails { AccountNotFound, money.UnknownCurrency, Refused, std.Overflow }`. `Refused { problems }`.
- `Kind.for_account(kind)`, `Kind.purpose()`, `Account.transfer_title()`, `is_liability()`, `is_categorizable()`.
- `is_within_tolerance(inflow, outflow, rate) -> bool`.
- `service ExchangeRates { fn find(from, to, date) -> Option<decimal.Decimal> }`. Layers: `Memory(quotes)`, `Empty`.
- `Kind.from_name`, `AccountStatus.from_name` read the names Rails stores and fail `UnknownKind`, `UnknownAccountStatus`.

Three rules for callers:

- Transaction ids, account ids and rejected pairs are unique.
- Amounts are as the database stores them: at most 4 decimal places. Rounding an amount on the way in belongs to whoever saves entries (`draft` does it for the two it makes).
- For matching, `ExchangeRates` must answer from **stored** rates only. The Ruby query never fetches a missing rate. The Ruby creator does, so `draft` may be given a layer that fetches.

Dates are day numbers, as in `balance`. The account type is `balance.AccountKind`.

## Running

```sh
bin/dx test                                    # the gate, from the repository root
cd blood-trial && blood test transfer          # this package: 28 tests
blood bench transfer
```

Regenerating the oracle fixture (the output is the same every time):

```sh
bin/dx oracle test/models/transfer_test.rb     # once per database, loads the schema
bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/transfer.rb
```

The script first replays `transfer.json` through Rails and stops if any transcribed value disagrees. Every case runs in a transaction that is rolled back, and the script checks the row counts afterwards.

## Tests

- **Fixtures.** 25 cases from the 22 Ruby tests (one test has four steps) and 525 from Rails: 339 matching, 64 creating, 36 describing, 49 validating, 9 kinds, 28 changes to a transfer. Twelve of the matching cases hold 360 converted pairs within a few ten-thousandths of a 5% bound. None is skipped. The tests pin the number of cases and of expected fields compared (39 and 3,628), run at two values of today, and fail on an expected field they do not know. `ties_change_pairs` and `ties_change_count` are checked one way only: when the ledger listed backwards gives another result here, Rails must have seen one too.
- **Laws** (`laws_tests.blood`, with `verify`): matching agrees with the query written as nested loops (1,500 ledgers); no transaction is used twice and no rejected pair is chosen; a candidate is passed over only for one at least as close; every candidate is a valid transfer; after recording the matches there is nothing left to match; a rejected match does not come back; the order of the ledger changes only the order of ties; moving every date changes nothing; the tolerance agrees with cross-multiplying; a drafted transfer is one matching would find. One more test checks that the generated ledgers contain matches, conflicts, rejections and conversions.
- **By hand** (`matching_tests.blood`, `ledger_tests.blood`): when a rate is asked for, the layers, the widest decimals, a rounding tie no stored amount can reach (checked in psql), and failures with their contents.
- **Mutation check.** An audit by a second agent tried 92 one-line breaks of the code; 90 fail a test. The other two change no result: removing the zero check in `is_within_tolerance`, and the fallback kind for an account that is not in the ledger. Each contract, the refined type, each rates layer and each law was also broken on purpose, and each caught its own break.
- **Audit.** The same audit ran 144 new inputs through Rails and found four differences, all fixed: a whole amount with a rate of 13 or more places, a rate written with trailing zeros, deleting a transaction rejected twice, and confirming a transfer that has become invalid. A further 850 generated ledgers (not kept) then agreed.

## Differences from Ruby

1. **Ties** are broken by input order. Ruby leaves them to the query plan. On this machine the plain Ruby query chose other pairs than this order in 11 of the oracle's matching cases.
2. **Nothing is saved.** `auto_match` and `draft` return what to create. Queuing the account syncs, and saving everything in one database transaction, is the caller's job.
3. **A request dated 30 or more years ago** is drafted like any other. Rails reports success and leaves a transfer whose two transactions have no entries.
4. **Refusals are failures.** Rails returns an unsaved record with errors; `draft` fails `Refused` with the same rules in the same order.
5. **Numbers.** A rate has at most about 28 significant digits; the Ruby column has no limit. A product too large for a `Decimal` fails `std.Overflow` before the rules are checked, where Rails would report a broken rule first.
6. **`Transfer#name` with no inflow account** ("Transfer") is not ported: a title always has an account.
7. **`transfer_match_candidates` for an unknown transaction** is an empty list.
8. **Not ported:** `Transaction#transfer?` and `#transfer`, `Transfer#sync_account_later`, and the building of a missing transaction in `TransferMatchesController`.

## Blood features used

- **A service for rates**, in `needs`; tests swap in `Memory`, `Empty` and a layer that stops the test when asked.
- **`Memory` has a `let` step** that indexes its quotes once, so a lookup does not scan the list.
- **A refined type**, `DaysApart = u64 where self <= WINDOW_DAYS`. `DaysApart.check` is also the window test in the join.
- **Contracts.** `auto_match` returns at most half as many matches as there are transactions; `draft` never returns a negative outflow or a positive inflow.
- **Enums for cases Ruby expresses with nil**: `Party` for missing, entryless and complete transactions; `Problem` for the rules.
- **Typed failures** that carry the id, pair or rules.
- **`uint.U512`** for the tolerance. The exact comparison can need about 470 bits and `Decimal` would round without a word.
- **`verify.property`**, natively, so the laws use the real `ExchangeRates.Memory`.
- **Derived `Eq` and `Hash`** on `Pair`, so rejected pairs are a `Set`.

## Considered and not used

- **`balance.ExchangeRates` or `money.Rates`.** Both ignore letter case; `balance` refuses rates of zero or less and `money` negative ones. The SQL query does none of that, and the oracle has cases for each.
- **`money.Money` for amounts.** The rules compare raw currency text. `draft` uses `money.Code` where Ruby uses `Money`.
- **`Money.exchange_on` in `draft`.** It multiplies first and rounds later, which can round twice; `mul_rounded` rounds once.
- **A contract that no transaction is used twice.** See the first problem below; it is a law instead.
- **A model check.** The ledger changes are four short functions, covered by the oracle.

## Blood problems

1. **A contract cannot use a `Set`.** `ensures { matches => uses_each_once(matches) }`, whose helper inserts into a `Set<str>`, is refused: `[check] rejected totality_violation: a definition held to totality returns on some path: make every path diverge (...) or let it return a value`. The message describes the opposite problem and points at the clause, not at the helper.
2. **A refined `u64` has no methods.** `a.days_apart.cmp(b.days_apart)` is refused: `trait_impl: no impl of the required trait for transfer.DaysApart`. It also does not widen inside a tuple or as the argument of a generic call (`Map<str, u64>.insert`). Bind it to a `u64` first.
3. **Clause order.** `-> view T fails { E } from { v }` stops with `syntax_error: expected braced item body`. `from` goes before `fails`.
4. **`t.assume(false)` does not stop the trial.** The body carries on, so `t.pick(xs.len())` after `t.assume(!xs.is_empty())` trapped with `requires_violation in std.Tape.pick`. Branch, and call `t.reject()`.
5. **A failure that ends a test is not named beyond its type.** `returned error std.NotFound (tag 10)` gave neither the case nor the line, in a test that runs 381 cases.
6. Known from the other packages and met again: a `priv fn Type.method` in one test file is invisible in the next (`dot_call: no method`).

## Toolchain

| Command | Result |
|---|---|
| `blood check`, `blood lint transfer` | no findings |
| `blood lint --dead transfer` | the benchmarks and their helpers; everything else is reached only by tests, since no application calls the package yet |
| `blood map --smells transfer` | highest complexity 11, `transfer.unmatched` |
| `blood test transfer --guard`, `--asan`, `--release` | 28 passed each |
| `blood test transfer --slowest 5` | slowest 4.0 s, the Rails cases, with other work running on the machine; then 710 ms, the tolerance law |
| `blood bench transfer` | one year (2,190 transactions) 0.34 ms, ten years 4.3 ms, one tolerance check 0.58 µs |
