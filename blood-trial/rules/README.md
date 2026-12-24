# rules

The transaction rules engine: which transactions a rule is for, what its actions change, and why a rule can't be saved or can't run. A port of `Rule`, its conditions, actions and registry, `Transaction::Ruleable` and the locks of `Enrichable`.

The Ruby app builds one SQL query per action. Here matching is a function over a list of transactions, and applying returns the changes as values. Nothing in this package reads a database.

Specification, with everything found in the Ruby original: `../spec/rules.md`. Fixtures: `../fixtures/rules.json` and `../fixtures/rules_oracle.json`.

## Decision needed: `ignore_locks` does not override locks

In Rails `apply(ignore_attribute_locks: true)`, which is what the "apply" button of a new rule calls, still changes no locked attribute: `enrich_attributes` checks the locks a second time. The name of the flag and the code around it say it was meant to. This port reproduces what Rails does. To make the flag work, change `is_locked` in `apply.blood` to answer false when `ignore_locks` is set, change the law about locks, and regenerate the fixture from a fixed Rails.

## Decision needed: inactive rules run

Rails stores `active` and never reads it when applying, and the family sync applies every rule. `Rule` here has no such field. Whoever runs the rules has to decide which to run.

## Files

| File | Contents |
|---|---|
| `rule.blood` | `Rule`, `Condition`, `Action`, `rule_name`, `is_eligible_for_category_rule` |
| `kinds.blood` | `ConditionKind`, `ActionKind`, `Operator`, `Catalog`: what can be asked and done, with labels and options |
| `transaction.blood` | `Transaction`, `Locks` |
| `problem.blood` | `Rule.problems`: why a rule can't be saved |
| `matcher.blood` | `Matcher`, `Rule.matcher`, `Rule.matching` |
| `bound.blood` | the number in an amount condition |
| `apply.blood` | `Rule.apply`, `Change`, `AiBatch`, `record` |
| `describe.blood` | `Rule.title`, `Action.value_name` |
| `fault.blood` | `Fault`: why a stored rule can't run |
| `text.blood` | blank text, ids, Ruby's `inspect` |
| `bench.blood` | benchmarks |
| `../tools/oracle/rules.rb`, `rules_cases.rb` | generate the oracle fixture by running Rails |

## Public API

```blood
let r = rules.Rule {
    family,
    effective_date: .Some(20_000),
    conditions: [
        rules.Condition { kind: "transaction_amount", operator: ">", value: "60" },
        rules.Condition { kind: rules.COMPOUND, operator: "or", parts: [
            rules.Condition { kind: "transaction_name", operator: "like", value: "whole foods" },
            rules.Condition { kind: "transaction_merchant", operator: "=", value: merchant.text() },
        ] },
    ],
    actions: [rules.Action { kind: "set_transaction_category", value: groceries.text() }],
}
for p in r.problems() { show(p.message()) }

let ids = r.matching(transactions)?
provide { balance.Calendar.Utc } {    // needs std.sys.Clock
    let done = r.apply(transactions, catalog, false)?
    rules.record(mut transactions, done.changes)
}
```

- `Rule.problems() -> Vec<Problem>`: what keeps it from being saved, in the app's order; `message()` is the app's text.
- `Rule.matcher() -> Matcher fails { Fault }` reads the conditions once; `Matcher.matches(transaction) -> bool`. `Rule.matching(transactions) -> Vec<std.Uuid> fails { Fault }` keeps their order.
- `Rule.apply(transactions, catalog, ignore_locks) -> Outcome needs { balance.Calendar } fails { Stopped }`. `Outcome { changes, batches }`. `Change { transaction, edit, is_saved }`; the edit is `Category`, `Tags`, `Merchant` or `Name`, and `edit.attribute()` is the name the app records it under. `AiBatch { task, transactions }` is a job to queue. `Stopped { fault, done }` carries what the actions before the failed one did.
- `record(mut transactions, changes)` makes the changes in a list of transactions.
- `Rule.title(catalog) -> str fails { Fault }`, `Action.value_name(catalog) -> Option<str> fails { Fault }`: what the list of rules shows.
- `CONDITION_KINDS`, `action_kinds(has_ai)`, and on a kind `key()`, `label()`, `value_type()`, `operators()`, `options(catalog)`: what a form offers.
- `rule_name(text)`, `is_eligible_for_category_rule(rules, category)`.

For callers:

- Ids are `std.Uuid`, dates are day numbers as in `balance`, amounts have at most 4 decimal places as in the database. Ids of transactions are unique.
- `Catalog` holds the records of the rule's family only.
- Store every `Change` as an enrichment, the ones with `is_saved` false too, and write only the others to the transaction. `Name` belongs to the entry.

## Running

```sh
bin/dx test                                 # the gate, from the repository root
cd blood-trial && blood test rules          # this package: 25 tests
blood bench -k rules
```

Regenerating the oracle fixture (the output is the same every time):

```sh
bin/dx oracle test/models/rule_test.rb      # once per database, loads the schema
bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/rules.rb
```

The script first replays `rules.json` through Rails and stops if a transcribed value disagrees. Cases run in transactions that empty the tables first and are rolled back. It takes about three minutes.

## Tests

- **Fixtures.** 13 cases from the 12 Ruby tests and 1,664 from Rails: 1,129 matching (150 random rules), 361 applying (120 random), 116 validating, 37 describing, 9 action values, 8 eligibility, 3 registry and the lower case of every character. The tests pin the number of cases and of expected fields compared (14 and 3,868), check that no other transaction changed, and fail on an expected field they do not know. Six cases are skipped, and checked to differ as documented (differences 1, 2 and 13).
- **Laws** (`laws_tests.blood`, with `verify`): `like` agrees with a LIKE matcher run on the pattern Rails builds; amounts compare as decimals do, without their sign, and a value differing from an amount in the 20th or 220th decimal falls on the right side; `and` is an intersection and `or` a union, in any order; nothing outside the family, the visible accounts or the effective date matches; moving all dates changes nothing; a locked attribute never changes; `ignore_locks` makes no difference but for a name locked at the transaction; what doesn't match at first is never touched; running again changes nothing but sets tags again; several actions are each of them in turn; batches are complete, sorted and full; an id reads back in any spelling. One more test checks that the generated rules match, edit, lock and batch.
- **By hand** (`rules_tests.blood`): when the clock is asked, the contents of failures, `record`, how a long number is cut.
- **Mutation check.** 96 one-line breaks were tried. Four passed at first. Two showed code that did nothing, now removed. Two showed missing cases, now in the oracle: a missing tag with only the tags locked, and an id with an opening brace and one digit too many. One break of the shortened code passes because it is no change (leaving a loop at the end of a function). An audit by someone else tried 165 more. Two passed at first and are now caught: the title of a condition that has parts but is no group, and an edit made to the wrong transaction by `record`.
- **More random rules.** 1,600 further random rules (900 matching, 700 applying, not kept) were run through Rails once and agreed. The audit ran 8,771 more random cases (names, spellings of numbers and ids, whole rules, validations), also not kept: no difference.

## Differences from Ruby

1. **No NULL in a type or value**: a missing one is `""`. It shows in one text: Rails says `duplicate actions [nil, nil]`, here it is `["", ""]`. A condition with a NULL value can't be saved in the app.
2. **Lower case is Unicode 17's**, `std.text.lower`. 48 capitals added to Unicode lately have a small letter here and not yet in the C library of the `postgres:16` image. The other 1,460 agree.
3. **Order is defined**: conditions and actions in list order. Ruby leaves both to the database.
4. **Failures are typed.** What is a `NoMethodError` or a PostgreSQL error in Rails is `TargetMissing`, `NotAnId` or `NumberOutOfRange`; `like` on an amount is `UnsupportedOperator` like any other operator.
5. **A number like `1e9999999999`** is `NumberOutOfRange`. Rails runs out of memory.
6. **Nothing is written**, and the enrichments, jobs and touching of records are the caller's.
7. **`Family must exist`** can't happen: a `Rule` has a family.
8. **An edit form's removal marks** (`_destroy`) are not ported: check the rule as it will be. Rails leaves marked actions out too, but still counts a marked condition when it looks for nested groups.
9. **A saved name** also needs the entry's other fields to be valid in Rails. Only the date is checked here; an import can store an entry with a blank currency, which Rails would then not rename.
10. **`inspect`** escapes control characters and the two Unicode line ends. Ruby also escapes characters its Unicode tables don't know. It matters only for two actions of the same, unknown type.
11. **`number_step`**, the step of the amount field, is a currency's and not here.
12. **Amount conditions** tell numbers apart up to 28 digits, which is more than an amount has.
13. **A bad value is always a fault here.** Rails leaves an `or` out of the query when one of its parts is also a condition before it, so a bad merchant id or number in another part of that `or` goes unnoticed. The transactions are the same.
14. **`Action.value_name`** does not know the rule, and takes it to be about transactions. In Rails an action with a value fails when the rule is about anything else.
15. **`is_eligible_for_category_rule`** is asked about a category. For a transaction without one Rails says yes, unless a rule has a category action with a NULL value.
16. **A lock is a yes or no.** In the database it is a key with a time. A key with a null or empty value, which the app never stores, protects an attribute only as long as `ignore_attribute_locks` is off.

## Blood features used

- **`std.Uuid`** for ids: `Copy`, ordered as PostgreSQL orders them, a `Map` key.
- **Enums that hold only what makes sense.** Stored text becomes a private `Filter`, so that matching has no failure left; `Bound` has no "invalid number"; `Step` says what an action is after its record was looked up.
- **`priv` fields**: a `Matcher` can only come from `Rule.matcher`.
- **A failure that carries the work done** (`Stopped.done`), because the app doesn't undo it. The caller can't overlook it as it could a field of a result.
- **A service** for the clock, `balance.Calendar`, asked only when a name is set. A test provides a layer that stops when it is asked.
- **A contract**: `Rule.matching` never returns more ids than transactions. It is a weak promise: it stops on an id given twice only when nearly everything matches, and the laws and fixtures see that too.
- **`transfer.AccountStatus`** is reused for which accounts are visible.
- **`verify.property`**, derived `std.Draw` for the generators, derived `Eq` to compare whole outcomes.

Not used:

- **A refined type for amounts with 4 places**: `Decimal` rows come from the caller, and the comparison is right for more places too.
- **Contracts on `apply`**: what it promises (locks, order, completeness) needs loops over two lists; the laws say it.
- **The number reader of `csvimport`**, which reads the same spellings: it is private there and fails for a number longer than a `Decimal`, where a comparison only needs to know the side. If a third package needs `String#to_d`, it should become public somewhere.

## Blood problems met

1. **`match try f(x) { ... }` reads the braces as a trailing closure.** The message is `syntax_error: expected a newline or ';'` at the first arm. Bind the result first. *Fixed in Blood 0.0.22.*
2. **A `catch` arm can't name an enum as a whole.** `fail` takes an enum, but `Fault as f => ...` and `Fault f => ...` stop with ``syntax_error: expected `=>` ``. With one failure type a plain name binds it; with several, `try` as a `Result` and match that.
3. **The binder of `for c in text.chars()` has no name you can write.** `points.push(c)` with `points: Vec<u32>` is refused with a bare `type_mismatch`, and `c.to_u32()` with `dot_call: to_u32`. `let point: u32 = c` works.
4. **A read-only `u8` is not known to be ASCII after `is_ascii_digit(b)`**: `std.text.push_ascii(mut out, b)` needs `std.text.Ascii(b)`, which checks again.
5. **`[x]` in a loop moves `x`**, so passing one-element arrays to a function that only reads them needs `.clone()`.
6. Known from the other packages: a private method is private to its file, so shared helpers are free functions.

## Toolchain

| Command | Result |
|---|---|
| `blood check`, `blood lint rules` | no findings |
| `blood lint --dead rules` | the two benchmarks and their two helpers; everything else is reached only by tests, since no application calls the package yet |
| `blood map --smells rules` | highest complexity 21, `push_inspected`, one arm per escape |
| `blood test rules --guard`, `--asan`, `--release` | 25 passed each |
| `blood test rules --slowest 5` | slowest 0.2 s, the Rails cases |
| `blood bench -k rules` | 10,000 transactions: matching three conditions 0.5 ms, two actions 1.5 ms (twice that with other work running) |
