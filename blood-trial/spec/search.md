# Transaction search

What the Ruby app does in `Transaction::Search`, `EntrySearch`, the ordering scopes of `Entry` and `TransactionsController#index`, in language-neutral terms. Every rule has a case in `fixtures/search_oracle.json`, except where noted.

## Inputs and outside dependencies

| Ruby | Here |
|---|---|
| Tables `accounts`, `entries`, `transactions`, `categories`, `merchants`, `tags`, `taggings` | plain rows |
| Table `exchange_rates` | a lookup by exact source, target and date |
| `config/currencies.yml` | the currency table (`money.Currencies`) |
| `Rails.cache` | not kept; the key is computed |
| `family.entries.maximum(:updated_at)` for the cache key | the latest `updated_at` of the family's entries |
| Session (last used filters) | not ported |
| Clock, network | none |

The database compares text by bytes (`=` and `IN`), and folds case for `ILIKE` with `lower()` under the collation `en_US.utf8`.

## From the request to the filters

`search_params` takes `q` and drops blank texts and empty lists. Blank is Rails' `blank?`: empty, or only Unicode white space. It then drops `amount_operator` if there is no `amount`. A list that holds only an empty text is not blank and stays.

| Filter | Reading |
|---|---|
| `active_accounts_only` | false for `0 f F false FALSE off OFF`, true for any other text (`False`, `Off` and `no` included) and when missing |
| `types` | see below |
| `amount` | Ruby's `String#to_f`: the number at the start of the text, 0 if there is none. Then its absolute value |
| `amount_operator` | `equal`, `less`, `greater`; with any other text there is no amount filter |
| `start_date`, `end_date` | handed to PostgreSQL as text, which reads it |

`to_f` skips ASCII spaces, takes one sign, digits with single `_` between them, a fraction and an exponent, and ignores the rest. `1,234.56` is 1; `$10`, `NaN` and `0x0A` are 0; `1e400` is infinite. When other text follows a number of 60 characters or more, Ruby drops what comes after about the 59th, the exponent included (checked by hand; the port reads all of it). The result is a 64-bit float, sent to PostgreSQL in its shortest decimal spelling. An amount of 16 digits or more may so be compared with a neighbouring number.

A date that is not a day fails the whole request: `PG::DatetimeFieldOverflow` for `2025-02-30`, `PG::InvalidDatetimeFormat` for `garbage`, also when there is nothing to search. PostgreSQL reads many forms: `2025-1-1`, `2025/01/01`, `20250101`, `Jan 1, 2025`, `today`, `infinity`. The app's date fields send `YYYY-MM-DD`.

## The transaction search

Start from the transactions whose entry is in an account of the family. Apply each filter that is present; all must hold.

1. **Active accounts**: `accounts.status` is `draft` or `active`. A NULL status fails.
2. **Categories** (names N). Left join the category.
   `category.name in N or (category is NULL and kind not in (funds_movement, cc_payment))`,
   and, unless N contains `Uncategorized`, `category_id is not NULL`.
3. **Types**. *Transfer* is kind `funds_movement`, `cc_payment` or `loan_payment`.

   | Types, in any order | Condition |
   |---|---|
   | income | `amount <= 0` and not transfer |
   | expense | `amount >= 0` and not transfer |
   | transfer | transfer |
   | income, expense | not transfer |
   | income, transfer | `amount <= 0` or transfer |
   | expense, transfer | `amount >= 0` or transfer |
   | anything else | none: all three, one twice, an unknown or empty name |

4. **Merchants**: inner join, `merchant.name in names`.
5. **Tags**: inner join through taggings, `tag.name in names`. The join returns a transaction **once per matching tagging**.
6. **Text**: `entries.name ILIKE '%text%'` with `%`, `_` and `\` in the text escaped. Spaces at the ends count. Only the name is searched.
7. **Dates**: `date >= start`, `date <= end`. A NULL date fails either.
8. **Amount** a, on `|amount|`, unconverted: equal is `||amount| - a| <= 0.01`; less and greater are strict.
9. **Accounts**: `accounts.name in names` and `accounts.id in ids`. An id is a UUID in any case, with a dash allowed after every four digits, in braces or not; other text matches nothing.

Names compare exactly: letter case, spaces and wildcards are literal. Category, merchant and tag names are not limited to the family.

`ILIKE` is `lower(text) LIKE lower(pattern)`; `lower` maps one character to one. So `ẞ` finds `ß`, `İ` becomes `i`, `ς` and `σ` differ, and `é` differs from `e` plus an accent.

## The entry search

`EntrySearch` (an account's activity list) applies rules 6 to 9 to entries of every type. It joins the account but does not look at its status. It accepts `types` and ignores it.

## The search of the public API

`GET /api/v1/transactions?search=` keeps the transactions of draft and active accounts where the name, the notes or the merchant's name is `ILIKE '%text%'`, with the text **not escaped**: `%` and `_` are wildcards and `\` escapes. A `\` at the end of the text escapes the closing `%`. NULL notes and a missing merchant don't match. The API's other filters differ from the ones above and are not described here.

## Order

| | date | then | then |
|---|---|---|---|
| `reverse_chronological` | descending, NULL first | valuations first | `created_at` descending |
| `chronological` | ascending, NULL last | valuations last | `created_at` ascending |

The page lists `reverse_chronological`; the assistant can ask for either.

## Pages

`per_page` and `page` are read with `to_i`. A `per_page` below 1 is 20, and there is no upper limit. A missing `page` is 1; one below 1 fails (`Pagy::VariableError`); one past the end shows the last page. An empty list has one page. With a tag filter Rails loads the list with `DISTINCT`, so there each transaction appears and counts once.

## Totals

Over the rows of the search, all pages, repeated rows included:

- `count` = number of rows.
- For rows of kind other than `funds_movement` and `cc_payment`: `v = |amount * rate|`, with the stored rate from the entry's currency to the family's on the entry's date, or 1 when there is none.
- `expense` = sum of v where `amount >= 0`; `income` = sum of v where `amount < 0`.
- Both sums are exact, then rounded to a **whole number**, half up, and shown with the currency's decimals: `$161.00` for 160.50.

`loan_payment` and `one_time` count. The rate is looked up with exact letter case, and also when both currencies are the same. A family currency the app does not know fails.

## Cache key

`transaction_search_totals/<family id>/<sha256 of filters>/<version>`

- The filters are the JSON object of all twelve attributes in alphabetical order, null when missing, `active_accounts_only` as true or false. Rails also escapes `<`, `>`, `&`, U+2028 and U+2029.
- The version is the latest `updated_at` of the family's entries in whole seconds, rounded down; 0 without entries. Every entry type and account status counts.

## Left undefined by Ruby or SQL

- The order of entries created at the same microsecond. No oracle case has such a tie.
- Which date forms are read depends on PostgreSQL's settings, case folding on its operating system's C library.
- The order in which wrong inputs are reported.

## Bugs and surprises in the original

1. **A transaction with two of the tags asked for is counted and summed twice.** The total above the list says 9 where the list has 6. It takes two chosen tags, or one tag given twice.
2. **Totals lose their cents.** `result.income_total.round` rounds to whole units, and the page then prints `.00`.
3. **Excluded entries are listed and summed** like any other.
4. **A parent category does not find its children.** Choosing Food leaves out Restaurants.
5. **Choosing "Uncategorized" with type "transfer" finds loan payments only.** Other uncategorized transfers can't be found by category.
6. **Zero amounts are income and expense for the filter, expense for the totals.**
7. **A repeated or unknown type switches the filter off** instead of narrowing it.
8. **A wrong date in the address is a server error**, and so is `page=0`.
9. **An amount that is not a number means 0.** `$10` with "less" finds nothing; `1,234` means 1.
10. **A missing rate counts as 1.** 10,000 JPY adds 10,000 USD. Nothing tells the user.
11. **The cached totals can be stale.** The key does not cover exchange rates, account status and name, category, merchant and tag names, the family's currency, or deleting an entry other than the last changed one. Two changes in one second share a version. (Read from the code; the test environment has no cache.)
12. **With a tag filter a row carries only the tags asked for.** Rails reuses the filtered join to load them, so the assistant reports a transaction tagged x and y as tagged x. (Checked by hand; the port returns ids.)
13. **The assistant's `get_transactions` fails when it follows its own schema.** `page_size` is required there but not removed before the search is built: `ActiveModel::UnknownAttributeError: unknown attribute 'page_size'`. (Checked by hand.)
14. **The API search passes wildcards on**: a search for `%` finds everything, where the page finds names with a percent sign.
15. **A NUL character in a search text is a server error** (`ArgumentError: string contains null byte`).

## Regenerating the fixtures

```sh
bin/dx oracle test/models/transaction/search_test.rb     # once per database: loads the schema
bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/search.rb
```

The inputs are in `tools/oracle/search_cases.rb`; random worlds have fixed seeds. The script writes both files, stops if Rails disagrees with what a Ruby test asserts, and leaves the database as it was. The output is the same every time.

Ruby tests used: `transaction/search_test.rb` (9 of 10; the tenth passes a Hash where a family belongs), `transactions_controller_test.rb` (the four on filters, totals and pages), `account/entry_test.rb` (searching and the visible scope), `api/v1/transactions_controller_test.rb` (searching). The controller tests need `bin/dx rails bin/rails tailwindcss:build` first.
