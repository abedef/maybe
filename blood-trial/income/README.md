# income

The income statement (`IncomeStatement` and its three SQL queries in the Ruby app) and the rules of
categories (`Category`) in Blood: income and expenses by category over a period, in the family's
currency, and the median and average per month or week.

Specification: `../spec/income.md`. Cases: `../fixtures/income.json` (22, from the Ruby tests) and
`../fixtures/income_oracle.json` (741, from running the Rails code).

## Public API

```blood
let s = income.Statement { currency: money.Code.of("USD")?, categories, transactions }

provide { transfer.ExchangeRates.Memory(quotes) } {
    let all_time = s.totals()?                            // count, income, expense
    let june = s.period_total(.Expense, period)?          // june.total, june.categories
    let monthly = s.statistics(.Month)?
    let usual = monthly.family(.Expense).median
    let food = monthly.category(.Some("food"), .Expense).average
}
let saved = category.validate(stored)?                    // or InvalidCategory { problems }
```

| Item | What it is |
|---|---|
| `Statement { currency, categories, transactions }` | One family's data |
| `Statement.totals()` | All time, active and draft accounts |
| `totals(transactions, currency)` | The same for any list; the caller chooses the accounts |
| `Statement.period_total(classification, period)` | `PeriodTotal { classification, total, categories }`; one `CategoryTotal { category, total, weight }` per category in the order given, then the uncategorised bucket (`.None`) |
| `Statement.statistics(interval)` | `Statistics`; `.family(side)` and `.category(id, side)` give `Figures { median, average }`, zero for nothing |
| `Statement.replace_category(id, replacement)` | Removes a category; fails `UnknownCategory` |
| `Transaction`, `Transaction.is_counted()`, `is_budgeted(kind)` | A row, and whether it counts |
| `Classification` | `Income`, `Expense`; `of_amount(amount)` goes by the sign |
| `Interval` | `Day`, `Week`, `Month`, `Quarter`, `Year`; `interval.start(day)` |
| `Category`, `Category.validate(stored)` | The rules; the answer has the parent's colour |
| `Category.parent_in(stored)`, `has_children_in(stored)` | Its place in the tree |
| `missing_defaults(stored)`, `Category.DEFAULTS` | The categories a family starts with |
| `Category.COLORS`, `Category.ICONS`, `UNCATEGORIZED_*`, `TRANSFER_COLOR`, ... | What the screens use |

Every amount given back is a `money.Money` and a size, never below zero. Calculations fail
`std.Overflow` when a number does not fit a `Decimal`. A failure's `message()` is Rails' text.

The one service in `needs` is `transfer.ExchangeRates`, which compares codes exactly and allows any
rate, as the queries do; `money.Rates` does neither. It is asked once per counted transaction,
also for one already in the family's currency.

Dates are `series.Day`, periods `series.Period`; for "this month" use `series.Period.of(.CurrentMonth)`,
which needs `balance.Calendar`. Nothing here reads the clock.

## Files

`transaction.blood` (rows, what counts), `category.blood` (rules, defaults, colours),
`statement.blood` (totals), `statistics.blood` (intervals, medians, averages), `numeric.blood`
(PostgreSQL's `avg` and `percentile_cont`), `bench.blood`.

## Running

```sh
bin/dx test                     # the whole gate, from the repository root
cd blood-trial
blood test income               # 29 tests
blood bench -k income
```

Regenerating the fixtures: see the end of `../spec/income.md`.

## Tests

- `fixture_tests.blood` runs all 763 cases: 753 agree with Rails in every value (3,612 questions,
  74,940 comparisons, both numbers pinned). Ten are on the skip list. Each entry says what the case
  does instead (refuses the currency, refuses the interval, gives another answer, and then which
  one), and the test fails if it stops doing exactly that. The 341 cases whose id starts with
  `audit-` came from a second look at the port by someone who had not written it. An expected field
  nobody compares fails too, and an expected amount
  is read with `parse_exact`, so one with too many digits cannot pass by being rounded.
- `laws_tests.blood`: thirteen laws and `the generated families exercise the laws`. A category's
  total is the plain sum of its transactions and its subcategories'; over all time the period totals
  are the totals; adjacent periods add up; top-level weights add up to 100; order does not matter;
  uncounted transactions change nothing; hidden accounts change statistics only; splitting an amount
  changes only the count; turning signs round swaps the sides; a rate of 1 is no rate; an average
  times its intervals is the total; intervals; replacing loses no money; saving only valid
  categories keeps a tree. They also held for 6,000 trials each from other seeds.
- `statement_tests.blood`: what the rate service is asked, defaults, failures and payloads, digits
  past the 28th, and that a failed `replace_category` changes nothing.
- Mutation check: 136 small changes to the library. Five survive and none can change a result: three
  are other ways to find the same PostgreSQL digit group, one lowers a floor that is never reached,
  and one was written to change nothing.
- Corrupting one expected value for each of the 64 kinds of field in the two files, one at a time,
  fails the fixture tests every time.

## Differences from Ruby

1. **No cache.** Rails caches the queries under a key that misses many changes and shows stale
   figures (specification, surprise 1). Here an answer always follows from its input.
2. **`money.Code` for the family's currency.** An unknown one is refused when the code is made; Ruby
   gives period totals and fails on `totals` (`family-unknown-currency-period`). It is always in
   capitals, so a family stored as `usd` finds rates that Ruby does not (`family-lowercase-currency`).
3. **Five intervals.** PostgreSQL also takes `decade` and longer, units below a day, and spellings
   such as `months`; those fail `UnknownInterval` (`interval-decade`, `interval-plural`). The app
   uses month and week.
4. **A parent in another family** is not among the categories, so it looks like one that is gone and
   its subcategory counts as top-level; Ruby leaves it out of the total (`tree-foreign-parent`).
   Saving under it keeps the category's own colour and does not compare classifications
   (`audit-save-parent-foreign`, `audit-save-parent-foreign-side`). The other way round, a subcategory
   of another family is not in its parent's total (`audit-tree-foreign-child`).
5. **Number range.** PostgreSQL's `numeric` is unbounded, a `Decimal` has about 28 digits. More are
   rounded silently by `checked_mul` and `checked_add` (`digits-many`), and an average keeps as many
   of PostgreSQL's places as fit. With 4 places in the amount and 8 in the rate, that leaves 16
   digits before the point. A weight is compared to 26 digits.
6. **Nulls.** `excluded` is a `bool`: pass `true` for null. A missing currency is `""`, which would
   find a rate from the empty code where Ruby's null finds none (`audit-code-null-and-empty-rate`).
   There is no transaction without a date and no account without a status.
7. **An id that is not in `categories`** is taken for another family's category, as Ruby does: it
   counts in the totals and in the weights' whole and appears in no category.
8. **`replace_category`** knows categories by id and fails for one that is not there. Budget rows,
   which Ruby deletes with the category, are not part of a `Statement`.
9. **A classification is income or expense.** Ruby saves any text.
10. **Not ported:** `Category::Group`, the scopes, `Transaction#set_category!`, and the `_money`
   variants, which every figure already is.

Kept on purpose, with a case each: the statistics' disabled accounts, a category that is its own
parent, a parent changing sides, and the others in the specification.

## Floats

Two, both private to `numeric.blood`. PostgreSQL finds a median in doubles, and Ruby puts a double
into a weight; the last digits of both show it. The same steps are taken and the result goes
straight back to a `Decimal`: for a median as its shortest text, which is what `Money.new` does with
a Float in Ruby, and for a weight as the first sixteen digits of that, which is what `BigDecimal`
does when it divides a Float. The median is the only amount that passes through one. Averages and
totals never do.

## Blood features used

- A service for rates; contracts on every total (`ensures` a size, one row per category) and on
  `Interval.start`; typed failures with payloads; `priv` fields on `Statistics`.
- A generic `sums_by<K>` with a closure for the key: the three queries are one function. `Map`
  keeps insertion order, so results do not depend on hashing.
- `verify.property` with shrinking, a test layer that asserts what it is asked, `blood bench`.

Not used: refined types (no input has a range the Ruby app enforces), `std.Tape` tests (they run on
the VM, which refuses `ExchangeRates.Memory`; `verify` runs natively).

## Blood problems met

1. **`priv fn Type.method` is visible only in its own file**, reported as ``no method `.add` on
   `income.Sum` ``. Helpers shared between files are free functions (`include`, `line_of`). Known
   from `holding`.
2. **Keys cloned from a borrowed generic map count as borrowing it.** `figures_of<K>(sums: Map<K, ..>)`
   that fills a new `Map<K, Figures>` with `keys[i].clone()` is refused: ``cannot move out of
   `figures` because it borrows read parameter `sums` ``. Taking `move sums` and walking
   `into_entries()` works and saves the clones.
3. **`Decimal.parse` rounds silently past 28 digits**, so a fixture value too long to hold compared
   equal to a rounded result. Expectations need `parse_exact`.
4. **`blood test --seeds` does not reach `verify.property`**: ``refused : no matching tests``.
   More trials mean editing `TRIALS` or a seed.
5. **A failure that leaves a test is not named**: `returned error unknown (tag 1)`. Finding it took
   a `dbg` in the loop. *Blood 0.0.22 names the type, not the case or the line.*
6. **Fixed arrays have no `.contains`** (``no method `.contains` on `[str; 41]` ``), unlike `Vec`.

## Toolchain

| Command | Result |
|---|---|
| `blood lint income` | 0 findings. It first reported two structs that could be `Copy` and a clone in a loop of a test |
| `blood lint --dead` | 3, all in `bench.blood` |
| `blood map --smells income` | Highest complexity 12, `replace_category`. Public functions have no production caller yet |
| `blood test --guard`, `--asan` | pass, all 29 |
| `blood test --slowest 5` | The oracle fixture 116 ms, the rest under 100 ms |
| `blood bench` | A family with 36,500 transactions and 40 categories: a month's total 0.08 ms, ten years of monthly statistics 3.9 ms |
