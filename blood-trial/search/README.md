# search

The transaction list's search, order, pages and totals, in Blood. It ports `Transaction::Search`, `EntrySearch`, the ordering scopes of `Entry` and what `TransactionsController#index` does with them.

The Ruby app builds SQL. Here a search is a pure function over a `Book` of plain rows and gives the same rows, NULLs, letter case and `ILIKE` included. Only `totals` asks for anything: exchange rates and the currency table, through services.

Specification, with everything found in the Ruby original: `../spec/search.md`. Fixtures: `../fixtures/search.json` and `../fixtures/search_oracle.json`.

## Decision needed: bugs kept on purpose

| What | To fix it |
|---|---|
| A transaction with two of the chosen tags is counted and summed twice, so the header can say 9 above a list of 6 | in `Filters.times`, return 1 for any match |
| Totals are rounded to whole units, then shown as `$161.00` | in `whole_sum`, round to the currency's precision |
| A missing exchange rate counts as 1, so 10,000 JPY adds 10,000 USD | in `Book.totals`, report the entries without a rate |
| The API search treats `%` and `_` as wildcards | use `TextFilter.Name` for the API too, or escape |

After any of these the oracle fixture disagrees and has to come from a fixed Rails.

The task for this package described the page's search as covering notes and merchants. It covers names only; the public API's search covers all three. Both are here: `TextFilter.Name` and `TextFilter.Anywhere`.

## Files

| File | Contents |
|---|---|
| `book.blood` | `Book` and its rows, `Family`, `Book.version` |
| `filters.blood` | `Filters`, `EntryFilters`, `Types` |
| `text.blood` | `TextFilter`, `ILIKE` patterns |
| `amount.blood` | `AmountFilter`, `Size`: numbers as Ruby's `to_f` reads them |
| `params.blood` | `Params`: request text to `Filters`, and the cache key |
| `find.blood` | which entries pass, and their order |
| `page.blood` | `Paging`, `Page` |
| `totals.blood` | `Totals` and the exact sum |
| `bench.blood` | benchmarks |
| `../tools/oracle/search.rb`, `search_cases.rb` | generate the fixtures by running Rails |

## Public API

```blood
let params = search.Params { search: "coffee", amount: "4.50", amount_operator: "less", types: ["expense"] }
let filters = params.filters()?
let ids = book.transactions(family.id, filters, .NewestFirst)
let page = search.Page.of(ids, search.Paging.from_params(page_text, per_page_text)?)

provide { money.Currencies.File(path), transfer.ExchangeRates.Memory(quotes) } {
    let totals = book.totals(family, filters)?      // Totals { count, income, expense }
    totals.expense.format("en")?                    // "$1,204.00"
}
let key = params.cache_key(family.id, book.version(family.id))
```

- `Params { search, amount, amount_operator, start_date, end_date, active_accounts_only, accounts, account_ids, categories, merchants, types, tags }`, all text. `cleaned()` is what the Ruby app stores and shows. `filters() fails { InvalidDate }`. `cache_key(family, version) -> str` equals the Ruby app's key.
- `Filters { entry: EntryFilters, active_accounts_only = true, types: Types, categories, merchants, tags }` and `EntryFilters { text: TextFilter, amount: Option<AmountFilter>, since, until, accounts, account_ids }`. The defaults keep everything in active accounts. `UNCATEGORIZED` is the name for no category.
- `Book.transactions(family, filters, order) -> Vec<str>`: ids, each once. `Book.entries_matching(family, entry_filters, order) -> Vec<str>`: entries of every type, for an account's activity list.
- `Book.totals(family, filters) -> Totals needs { money.Currencies, transfer.ExchangeRates } fails { money.UnknownCurrency, std.Overflow }`.
- `Book.version(family) -> i64`: the second of the last change to an entry.
- `Paging.from_params(page, per_page) fails { InvalidPage }`, `FIRST_PAGE`, `Page.of(ids, paging) -> Page { ids, count, number, pages }`.
- `Types.from_names(names)`, `Types.accepts(kind, amount)`, `AmountFilter.accepts(amount)`, `Size.of(decimal)`, `Size.parse(text)`.

Three rules for callers:

- Ids are unique within each list of a `Book`, and account ids are lower-case UUIDs with dashes if accounts are filtered by id.
- Amounts are as the column stores them: at most 4 decimals and below 10^15.
- `ExchangeRates` must answer from **stored** rates with exact letter case, as `transfer.ExchangeRates.Memory` does. The SQL query never fetches a rate.

Dates are day numbers from 1970-01-01, as in `balance`; times are microseconds.

## Running

```sh
bin/dx test                                  # the gate, from the repository root
cd blood-trial && blood test search          # this package: 24 tests
blood bench search
```

Regenerating both fixtures (the output is the same every time):

```sh
bin/dx oracle test/models/transaction/search_test.rb     # once per database, loads the schema
bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/search.rb
```

## Tests

- **Fixtures.** 23 cases from the Ruby tests and 1,512 from Rails: 1,174 lists with their order, page, totals and cache key, 183 API searches, 97 entry searches, 57 parameter sets and one for letter case. The tests pin the number of cases per operation and of expected fields compared (33 and 8,390), and fail on an expected field they do not know.
- **Skipped**, 11 of the oracle cases: start dates PostgreSQL reads and this package does not, such as `today`, `01/01/2025` and `2025-01-01 10:30`. Each is checked to work in Rails and to be refused here as `Unreadable`.
- **Laws** (`laws_tests.blood`, with `verify`): a search agrees with the SQL query written as nested loops (2,500 books); filters together keep what each keeps alone; newest first is oldest first backwards, whatever the order of the book; the pages put together are the list; negating every amount swaps income and expense; totals are the plain sums rounded once; a pattern matches as the definition of `ILIKE` says; an escaped text finds what the plain search finds; numbers up to 15 digits and dates read back; cleaning changes no result. One more test checks that the generated searches find, drop and repeat rows.
- **By hand** (`search_tests.blood`): ties in `created_at`, failures with their contents, sums at and beyond the edge of a decimal, numbers no column holds.
- **Case folding**: `lower()` of all 1,112,063 characters is compared with PostgreSQL's (difference 3).
- **Fuzzing against Rails** (not kept): 7,600 further generated inputs (books with filters, number, date, id and page texts, patterns, cache keys) went through Rails and this package. 7,310 gave the same result. The other 290 are dates refused here as `Unreadable`; PostgreSQL reads 12 of them, such as `210205` and `2/2//2-01`.
- **Mutation check.** 92 one-line breaks of the code were tried. 14 passed at first. Oracle cases were added for five of them, and three were in code that did nothing and is gone. The remaining six change no result for a stored amount: where a failed pattern goes on inside a character, a lower limit for large numbers, a page size of 0, one more decimal in the sum, a bit more before an overflow the decimal package also reports, and a zero amount added to income.
- **Second review**, by another agent. It regenerated the fixtures byte for byte and wrote 402 further cases (`edges` and `crowded_case` in `search_cases.rb`), now part of the oracle fixture; the code needed no change. Another 7,789 generated inputs (not kept) went through Rails and this package: 7,681 agreed. Of the rest, 107 are date texts refused here as `Unreadable` (PostgreSQL reads 12 of them and calls 95 out of range) and one is difference 10 below. Of 172 one-line breaks, eight passed the suite as it was. Four of them mattered: a dash after any even number of digits in an account id, a year of fewer than four digits, a day of three, and a missing overflow check, which gave a wrong total. Each has a test now. The other four change no result. The law about plain sums drew almost no sum near a half, so it did not notice when rounding was taken out; its amounts now include halves.

## Differences from Ruby

1. **Ties** in `created_at` are broken by the order of the book. Ruby leaves them to the query plan.
2. **Dates**: only year-month-day forms are read (see `InvalidDate`). Every other text is `Unreadable`, where PostgreSQL reads some and calls others, such as `322023`, a day that does not exist. It reads `01-02-03` as 2 January 2003 and `2025-01-001` as 1 January; both are refused here.
3. **Letters new in Unicode**: 48 capital letters from recent Unicode versions are lowercased here and not by the C library of the reference PostgreSQL (glibc 2.41). Another PostgreSQL may differ from both.
4. **Wrong input is a typed failure.** Rails answers with a server error.
5. **A total above about 7.9 * 10^28** fails `std.Overflow`. A rate has at most about 28 significant digits; the column has no limit.
6. **Not representable**: a nil inside a list (`accounts: [nil]` finds accounts without a name in Ruby; no request can send it), and a family without a currency.
7. **An empty text or list means "no filter" in the cache key** as after `search_params`. The assistant skips that step, so its keys can differ.
8. **Nothing is cached.** The key is computed for whoever does.
9. **Not ported**: the session's memory of filters and `clear_filter`, the other filters of the public API, grouping the page by date and hiding one side of a transfer, which are display.
10. **An amount filter of 60 characters or more followed by other text**: Ruby's `to_f` then drops what comes after about the 59th character, the exponent included. `0.` with 58 zeros, `1` and `x` is 0 there and a very small number here.

**One floating-point value.** `Size.parse` goes through an `f64`, because the Ruby app calls `to_f` and compares with that; an oracle case of 19 digits depends on it. It is a number to compare with. No amount or total passes through a float.

## Blood features used

- **Services** for rates and currencies, in `needs` of `totals` alone. The type shows that everything else is pure.
- **Enums where Ruby has text**: `Types`, `Comparison`, `TextFilter`, `Order`, and `Subject` for the entry types, so a trade cannot carry a category.
- **`Option` for each column that may be NULL**, so the compiler asks about it at every use.
- **`priv` fields**: a `Size` is never negative and stays in the range where adding a cent is exact.
- **A refined type**, `Positive = u64 where self >= 1`, for page numbers and sizes.
- **Contracts**: `Page.of` never returns more than asked nor a page past the last; totals are not negative; a search returns no more hits than there are entries.
- **Typed failures** that carry the text: `InvalidDate { text, problem }`, `InvalidPage { text }`.
- **`uint.U512`** for the sums. A product can have 56 decimals and `Decimal` would round it silently; an oracle case is a tie only after that rounding.
- **`std.crypto.sha256`** for the cache key only. The crypto is unaudited and nothing here relies on its security.
- **`transfer.Kind`, `transfer.AccountStatus` and `transfer.ExchangeRates`**, `money.Money`.

## Considered and not used

- **`std.text.find_fold_from` and `eq_fold`** compare by case folding, which is not what `lower()` does: they would equate `ς` and `σ`.
- **`pkg/regex` for `ILIKE`**: a pattern has three kinds of step.
- **`std.SecureMap`**: the keys are ids from the database.
- **`balance.ExchangeRates`, `money.Rates`**: they ignore letter case and refuse negative rates; the SQL does neither.

## Blood problems

1. **Defaults on fields of a refined type don't work.** `struct Paging { number: Positive = 1, size: Positive = 20 }` checks, but every use of a default (`Paging {}`, `Paging { size }`) is refused: `unsupported construct: refinement`. Fields without defaults and a constant `FIRST_PAGE` instead. *Fixed in Blood 0.0.22.*
2. **A refined `u64` has no methods**: ``no method `.to_u64` on `search.Positive` ``. Bind it to a `u64` first. Known from `transfer`.
3. **A private method can't be called from another file of its package.** `needle_of`, `is_like`, `hits_in`, `pattern_around` and `whole_sum` are free functions for that reason. In a test the message is misleading: ``no trait impl providing `around` for `search.Pattern` ``.
4. **`try f()` takes one failure type.** With two, a `catch` or an `Option` is needed; the message says so.
5. **`[a, b, texts[t.pick(3)]][t.pick(3)]`** with `mut t` is refused with `mut_place_empty: a mut argument names an empty or missing place`, which points at the enclosing `verify.property` call. Writing the choices out in one list works.
6. **`std.text.Char` widens to `u32` only in a typed place**: `out.push(c)` into a `Vec<u32>` is a bare `type_mismatch`; `let code: u32 = c` first works.
7. **`.None` as the last value of a `try` block** has no type even when the `catch` arm gives one: write `Option<InvalidDate>.None`.

## Toolchain

| Command | Result |
|---|---|
| `blood check`, `blood lint search` | no findings |
| `blood lint --dead search` | the benchmarks and their helpers; everything else is reached only by tests, since no application calls the package yet |
| `blood map --smells search` | highest complexity 16, `EntryFilters.prepare`; `zero_prod_callers` lists the public API |
| `blood test search --guard`, `--asan`, `--release` | 24 passed each |
| `blood test search --slowest 5` | slowest about 0.4 s, the nested-loop law; then 0.3 s, the Rails cases |
| `blood bench search`, ten years (21,900 transactions) | first page 0.3 ms, three filters 0.6 ms, totals 0.6 ms |
