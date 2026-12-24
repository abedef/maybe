# Budgets

What `app/models/budget.rb` and `app/models/budget_category.rb` do, in language-neutral terms. Cases: `../fixtures/budget.json`; every rule below has one unless it says otherwise. Generator: `../tools/oracle/budget.rb`.

## Data

- **Budget**: family, first and last day, currency, budgeted spending (may be unset), expected income (may be unset). Amounts are `numeric(19,4)`. In the application a budget always covers one calendar month. The model itself accepts any two dates.
- **Budget category**: budget, category, budgeted amount (never null), currency. One per budget and category.
- **Category**: name, color, optional parent, classification (`expense` or `income`). One level of nesting; a child has its parent's classification and color, checked when the child is saved.

"Filled in" (`initialized?`) means the budgeted spending is not null. Zero counts.

## Months

- Address form: `%b-%Y` in lower case, `dec-2026`. The year has at least four digits.
- Reading it: an English month name, short or full, in any letter case, then `-`, then a year with an optional sign and any number of digits. No white space is allowed before the year. **Everything after the year is ignored.** Anything else raises `Date::Error` ("invalid date"). `dec-26` is the year 26.
- Display form: `December 2026`.
- First and last day are the calendar's. Ruby's dates turn Julian before October 15, 1582, and it ends October 1582 on November 10. An entry must be less than 30 years old when it is made, so no budget reaches that far back.

## Which months can have a budget

A month is allowed when `oldest <= month <= this month`, where `oldest` is the earlier of the month two years ago and the month of the family's earliest entry. A family with no entries counts as having one today.

Exception, reproduced: Ruby compares a `Date` (taken as midnight UTC) with `2.years.ago.beginning_of_month` (midnight in the family's zone). West of UTC the second is later, so **the month two years ago is refused** unless an entry is at least as old as that month. What counts is the zone's offset at the start of that month (the Azores lose it in winter, not in summer).

- **Current**: the budget's dates are the month of `Date.today`, the server's date.
- **Previous**: the month before, if allowed.
- **Next**: nothing for the current budget; otherwise the month after, if allowed.

"Allowed" uses `Date.current`, the family's date, so around the turn of a month the rules disagree: at 23:30 UTC on December 31 a family in Paris may open January, but December is still "current" and offers no next month.

## Opening a budget

`find_or_bootstrap(family, date)`:

1. Not an allowed month: nothing, even if a budget is on record.
2. Find the family's budget for the month, or create one in the family's currency with nothing filled in.
3. Synchronize: create a budget category of 0, in the family's currency, for each expense category that has none; delete budget categories whose category is no longer an expense category. Other rows are left alone.

## Figures

`spent` and `earned` are the income statement's expense and income totals for the month; `total(c)` is its total for a category, in which a parent includes its children.

| Figure | Rule |
|---|---|
| allocated | sum of budgeted amounts of top-level budget categories |
| available to allocate | budgeted (or 0) - allocated |
| allocated percent | 0 unless budgeted > 0, else allocated / budgeted |
| allocations valid | filled in, available to allocate >= 0, allocated > 0 |
| available to spend | budgeted (or 0) - spent |
| percent spent | 0 unless budgeted > 0, else spent / budgeted. Error when not filled in |
| overage percent | 0 unless available to spend < 0, else its size / **spent** |
| remaining income | expected - earned. Error when not filled in |
| income percent | 0 unless expected > 0, else earned / expected. Error when not filled in |
| surplus percent | 0 unless remaining < 0, else its size / **expected**. Error when not filled in |
| estimated spending, income | the family's median month, or 0 |
| breakdowns | top-level categories with a total other than 0, by share, largest first |

For a budget category: spent is `total(category)`; available, percent spent as above; median and average are of the category's own transactions only.

Percentages are not rounded. Money figures carry the record's own currency; **nothing is converted** when the family's currency is another one.

### Subcategories

- Siblings: the other budget categories with the same parent. For a top-level one, the other top-level ones.
- Largest allocation: none for a top-level category; otherwise the parent's budgeted amount less the siblings', at least 0. It is a bare number, compared across currencies without converting, and only the `max` attribute of a form field. **No validation compares a budgeted amount with the parent's**, on either side.
- Groups: top-level budget categories by name, each with its children by name, in byte order. A child whose parent is not budgeted is in no group.

### Uncategorized

A budget category that is never stored: id `3b9e8797-e104-5ff0-8114-3c41210d93c6`, name "Uncategorized", color `#737373`, budgeted amount = available to allocate but at least 0, in the family's currency. Its figures are those of transactions without a category.

### Donut segments

- Budget: a single gray segment (`unused`, amount 1) unless allocations are valid. Otherwise one segment per budget category, then `unused` with what is available to spend if that is positive.
- Budget category: the single gray segment unless something was spent. Otherwise what was spent, then `overage` with the excess, or `unused` with the rest, which may be 0.

## Outside world

| Ruby | In the port |
|---|---|
| `Date.current`, `2.years.ago` (clock and time zone) | `Now.today`, `Now.west_of_utc` |
| `Date.today` (server clock) | `Now.host_today` |
| `family.oldest_entry_date` (query) | an argument |
| `IncomeStatement` totals and statistics (cached SQL) | `Actuals`, `History` |
| budgets, budget categories, categories (queries) | plain values |
| `find_or_create_by!`, `create!`, `destroy_all` | `Changes`, for the caller to save |

There is no network access. Rates are applied inside the income statement's SQL, where a missing rate counts as 1.

## Left undefined by Ruby and SQL

- The order of `budget.budget_categories`, hence of donut segments and siblings: the association has no `ORDER BY`. The generator raises if rows do not come back in insertion order.
- The order in which missing budget categories are created. One case showed it differing from the order `family.categories` gives.
- The order of categories with equal shares: `sort_by` is not stable.
- The order of categories with equal names. Names are unique by validation, not by index.
- What happens when two requests open the same new month at once: `find_or_create_by!` relies on the unique index.

## Bugs and surprises in the original

1. **Income beyond an expectation of zero gives an infinite percentage.** Expected income 0 with anything earned makes `surplus_percent` `Infinity`, and `_budgeted_summary.html.erb` writes `width: -Infinity%`. A negative budget with nothing spent does the same to `overage_percent`.
2. **Two years is one month less west of UTC** (above). `test/models/budget_test.rb` misses it because it runs in UTC and passes a time, not a date.
3. **Two notions of today** (above).
4. **The budget donut counts subcategories twice**: a parent's segment includes its children's spending, and each child has a segment too.
5. **Uncategorized spending has no segment** in the donut, though it reduces the gray one.
6. **A category's median and average leave out its subcategories**, while its actual spending includes them, so the suggestion next to a parent's field is too low.
7. **`max_allocation` raises NoMethodError** when a subcategory is budgeted and its parent is not. Changing a parent's classification to `income` leads there, because only the child's validation compares the two.
8. **Several figures raise NoMethodError** before a budget is filled in: `percent_of_budget_spent`, `actual_income_percent`, `remaining_expected_income`, `surplus_percent`. A budget with only spending filled in is possible.
9. **A budget keeps its currency when the family changes its own.** Its totals are then in the new currency and labeled with the old one, new budget categories get the new one, and allocations are added across currencies.
10. **`uncategorized.subcategories`** answers every top-level budget category (`parent_id IS NULL`).
11. **Addresses are read leniently**: `/budgets/dec-2026-anything` works.
12. **Percentages divide by a double.** A divisor of more than about 15 digits makes them slightly wrong: 459,092,293.898934263 spent against nothing gives an overage of `100.0000000000000137...` percent. Invisible on screen.
