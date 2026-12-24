# budget

Monthly budgets: which months can have one, what is planned, allocated, spent and earned, and the donut charts. A port of `app/models/budget.rb` and `app/models/budget_category.rb`. The behaviour and what was found in the original are in [`../spec/budget.md`](../spec/budget.md).

29 tests pass: all 1,056 fixture cases (6 from Ruby tests, 1,050 from Rails; 5 of those are known differences), 9 property laws and 14 hand-written tests.

Nothing here reads a database or saves. The month's totals and the medians come from the income statement, which is another part of the application, as plain values.

## Public API

```
Month                     Copy, Eq, Ord, Hash, Show
  Month.of(day) / Month.parse("dec-2026") fails { InvalidMonth }
  m.start() / m.end() / m.period() / m.plus(n) / m.param() / m.name()
  m.is_current(now) / m.previous(window) / m.next(now, window)      Option<Month> for the last two

Now { today, host_today, west_of_utc = false }
  Now.utc(day) / Now.read()                       needs { balance.Calendar }
Window                    the months a family can budget for
  Window.of(now, oldest_entry: Option<Day>) / w.oldest() / w.newest() / w.contains(month)

Budget { month, currency, budgeted_spending: Option, expected_income: Option, categories }
  Budget.open(existing, month, window, categories, family_currency) -> Option<Opening { budget, changes }>
  b.category_changes(categories, family_currency) -> Changes { add, remove }
  b.is_initialized() / b.allocated_spending() / b.available_to_allocate() / b.allocated_percent() / b.allocations_valid()
  b.actual_spending(actuals) / b.available_to_spend(actuals) / b.percent_spent(actuals) / b.overage_percent(actuals)
  b.actual_income(actuals) / b.actual_income_percent(actuals) / b.remaining_expected_income(actuals) / b.surplus_percent(actuals)
  b.estimated_spending(history) / b.estimated_income(history)
  b.groups() / b.uncategorized(family_currency) / b.siblings(bc) / b.subcategories(bc)
  b.max_allocation(bc) -> Option<Money>           fails { ParentNotBudgeted, std.Overflow }
  b.donut(actuals) -> Vec<Segment>

BudgetCategory { id, category, budgeted: Money }
  bc.is_subcategory() / bc.actual_spending(actuals) / bc.available_to_spend(actuals) / bc.percent_spent(actuals)
  bc.median_monthly_expense(history) / bc.avg_monthly_expense(history) / bc.donut(actuals)
Group.of(budget_categories)                       Group { budget_category, subcategories }
Category { id, name, color, parent, classification } / Category.uncategorized() / c.is_subcategory()

Percent                   Finite(Decimal), Infinite; p.value() -> Option<Decimal>
Segment { id, color, amount } / Segment.list_to_json(segments)

Actuals { expense, income: PeriodTotal { total, categories: Vec<CategoryTotal { category, total, weight }> } }
  p.breakdown() / p.of_category(id)
History { median_expense, median_income, categories: Vec<CategoryHistory { category, median, average }> }
  h.of_category(id)
```

Figures are `money.Money`. The ones that read a plan fail `NotPlanned { plan }` before it is filled in; anything that adds or divides can fail `std.Overflow`.

```blood
let now = budget.Now.read()
let window = budget.Window.of(now, oldest_entry)
let month = budget.Month.parse("dec-2026")?
if budget.Budget.open(on_record, month, window, categories, currency) is .Some(opening) {
    // Save opening.changes, load the budget again, then:
    b.available_to_spend(actuals)?        // Money
    b.percent_spent(actuals)?             // .Finite(69.61801)
}
```

Notes for callers:

- `west_of_utc` is whether the family's zone was behind UTC when the month two years ago began. Leave it `false` to be rid of the Ruby bug it reproduces.
- `Actuals` and `History` are in the family's currency. `PeriodTotal.categories` must have a member for every category, and a parent's total must include its children's.
- `History.categories` holds expenses only.
- `Budget.open` does not check that `existing` is for `month`. Look it up by family and month, as Ruby does.

## Files

`month.blood`, `window.blood` (dates and navigation), `category.blood` (categories, groups), `actuals.blood` (what the income statement supplies), `budget.blood`, `percent.blood`, `donut.blood`, `sync.blood` (opening a month), `bench.blood`.

## Running

From `blood-trial/`: `blood test budget`, `blood lint budget`, `blood bench budget`. The gate is `bin/dx test` at the repository root. More laws: `blood test budget -k law --seeds 64`.

Regenerate the fixture (the output is the same every time; every case runs on emptied tables in a transaction that is rolled back):

```
bin/dx oracle test/models/budget_test.rb     # once per database, loads the schema
bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/budget.rb
```

The script writes what each Ruby test asserts and stops if Rails disagrees. Ruby tests used: all six in `test/models/budget_test.rb`. There are none for budget categories.

### What the fixture test compares

66,752 values in the 397 budget cases, and 2,754 in the others. The counts are asserted. Two comparisons are not exact, and how often is asserted as well:

- **Percentages** may differ by a relative 1e-26 (Ruby has 32 digits, a `Decimal` 28). In 21 places the difference is larger, up to 1e-15, because Ruby divided by a double; all 21 divisors have 17 or more digits.
- **Categories with equal shares** may come in another order (10 rows).

### Known differences

Five cases have another answer here than in Ruby. The test states the exact answer for each, and fails if it changes or comes to agree with Ruby.

- `budget-param-072` to `-075`: years of a million and more. `Month.parse` stops at `Month.MAX_YEAR`, 999,999, and refuses them.
- `budget-month-029`: October 1582, which Ruby ends on November 10.

## Differences from Ruby

1. **A budget covers a calendar month.** The Rails model accepts any two dates, though nothing in the application gives it others.
2. **Unset plans fail `NotPlanned`** and a missing parent fails `ParentNotBudgeted`, where Ruby raises `NoMethodError`.
3. **Percentages are exact decimals** to about 28 digits. Ruby's divisor passes through a double.
4. **An infinite percentage is `.Infinite`.** Ruby answers a BigDecimal infinity, which reaches the page as `Infinity%`.
5. **Nothing is saved.** `open` answers the changes to make. Saving them together in one database transaction, and one budget per family and month, are the caller's job.
6. **Orders Ruby leaves open** are defined: donut segments, siblings and additions follow the input; equal shares and equal names keep their order.
7. **Bounded amounts.** A result beyond a 96-bit decimal fails `std.Overflow`. One that needs more than about 28 digits is rounded by the decimal package without a signal. Neither can happen to sums of `numeric(19,4)` amounts of any realistic number. Totals that the income statement converted can have more digits, as each rate adds its own: 123,456,789,012,345.6789 at a rate of 16543.123456789123 has 35 in Rails.
8. **JSON amounts are always text**, with the digits the amount has: `100` or `100.0000` where Rails writes `100.0`. Rails writes a category without transactions as the number `0` and the placeholder as `1`. The chart's JavaScript converts either.
9. **Dates are Gregorian throughout**; Ruby's switch to the Julian calendar before October 15, 1582. Month names, starts and ends agree, except that Ruby ends October 1582 on November 10. Rails refuses entries more than 30 years old, so no budget gets there.
10. **Not ported:** `Budget#transactions` (a query), the uniqueness validations (the store's), and the parsing of form input.

## Ruby behaviour kept on purpose

All reproduced and covered by fixtures; details in the spec.

- West of UTC the month two years ago cannot be opened.
- "Current" goes by the server's date and everything else by the family's.
- The donut counts a subcategory's spending twice and leaves out uncategorized spending.
- A median leaves out subcategories; actual spending includes them.
- Amounts are relabeled, not converted, when the family changed currency.
- Nothing refuses a subcategory amount above `max_allocation`.
- The uncategorized budget category answers all top-level ones as its subcategories.

## Blood features used

| Feature | Where |
|---|---|
| Service | `balance.Calendar`, in `Now.read` only; the rest is pure |
| `priv` fields | a `Month` always starts on the 1st; a `Window` is never empty |
| `ensures` | a month ends after it starts, a window's ends are ordered, allocated spending is in the budget's currency, a donut has a segment |
| Typed failures | `InvalidMonth { text }`, `NotPlanned { plan }`, `ParentNotBudgeted { parent }` |
| `Option` | plans not filled in, no category, no previous or next month |
| `std.json.Writer`, `Set` | segments, category changes |
| `verify.property` | nine laws, native, with shrinking |

Not used: a service for the income statement (its answers are plain inputs by design); `series.Percent` (a rounded double for display); refined types for amounts (a budget may be negative in Rails); a `verify` model (no state transitions).

## Blood problems

1. **A closure type can only forward one failure variable.** `ask: () -> T fails { NotPlanned, std.Overflow }` as a parameter: `syntax_error: a closure type forwards `fails E``. Written out as a `try` at each call.
2. **`.None` in one branch of an `if` takes no type from the other.** `let x = if c { Option.Some(d) } else { .None }`: `unsupported_type: .None has no expected type here to name its enum`. Annotate the `let`.
3. **`??` on a borrowed `Option<str>` answers a view.** `Row { id: c.id ?? "", .. }` in a comprehension over `categories` keeps `categories` borrowed, and the next use of it is refused with `live_view`; in a comprehension's own result it is `convention_mismatch`. Write `(c.id ?? "").clone()`.
4. **`u64` has no `.min`**: `dot_call: no method `.min` on `u64``. Use `std.num.min(a, b)`.
5. **A raw string ends at the first `"#`**, so JSON with a color such as `"#a"` in `r#"..."#` breaks off. The error is `a comment starts with `//``, far from the cause.
6. Known and met again: a `priv fn Type.method` cannot be called from another file of the package, so `PeriodTotal.of_category` and `History.of_category` are public.

## Toolchain

| Command | Result |
|---|---|
| `blood lint budget` | `ok: 0 lint findings` |
| `blood lint --dead budget` | `3 dead`, the two benchmarks and their input; the rest is reached only by tests, as no application calls this package yet |
| `blood map --smells budget` | `max_cc=12` (`year_at`); `zero_prod_callers` lists the public API |
| `blood test budget --guard`, `--asan`, `--release` | 29 passed each |
| `blood test budget -k law --seeds 64` | 9 passed |
| `blood test budget --slowest 5` | slowest 183 ms, the donut law; the 287 budget cases 93 ms |
| `blood bench budget` | 60 budget categories: donut 3.9 µs, groups 2.6 µs |

**Mutation check.** An audit tried 112 one-line breaks on a copy; 110 fail a test. The other two change no result: dropping `is_initialized()` from `allocations_valid` (without a plan nothing can be both allocated and within it), and answering `.Greater` for equal shares (the sort swaps only on `.Less`). Each `ensures`, the calendar service and each law was also broken on its own and failed.

**Audit.** The generator was also run once with another random seed and more random cases (not kept): 900 random budgets and 150 random synchronizations, 164,107 and 1,677 values with the fixed cases. The port agreed on all of them, within the two allowances above.
