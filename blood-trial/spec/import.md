# CSV import, up to the database writes

Source: `app/models/import.rb`, `app/models/import/row.rb`, `app/models/import/*_mapping.rb`, `app/models/{transaction,trade,account,mint}_import.rb` at Ruby 3.4.13, csv 3.3.5, date 3.4.1, bigdecimal 3.2.2, Rails 7.2.2.1.

Every statement below without a file reference was observed by running those models (`tools/oracle/import.rb`). Cases: `fixtures/import_tests.json` (20, transcribed from the Ruby tests) and `fixtures/import.json` (1586, recorded).

## Regenerating the fixtures

```sh
bin/dx oracle test/models/account_import_test.rb      # creates the test schema, once
bin/dx rails sh -c 'RAILS_ENV=test bin/rails runner blood-trial/tools/oracle/import.rb'
```

The tool first runs the 20 transcribed cases and stops if the app disagrees with one, then rewrites `import.json` from the inputs in `tools/oracle/import_cases.rb`. Each case runs in a transaction that is rolled back, with time stopped at the case's `today`; the tool checks that the row counts of nine tables are unchanged. One thing is replaced: `Security::Resolver#resolve`, which calls a price provider. Rows are loaded in file order, by the ids their insert returned, so running the tool again gives the same file.

## Stages

1. The user uploads text and picks a separator. It must parse, with at least one header and one data row (`uploads_controller.rb`).
2. The user maps fields to header labels and picks formats and signs. Every data row becomes an `Import::Row` of text fields. Nothing is checked yet.
3. The values that must become records (accounts, categories, tags, account types) are collected as mappings.
4. The user corrects rows and completes mappings. A row is valid or not each time it is looked at; validity is not stored.
5. Publishing requires at least one row, all rows valid, all mappings valid and not too many rows. It then writes everything in one database transaction.

## Parsing

- Text is stripped at both ends of ASCII whitespace and NUL. (A file with a NUL never gets this far in the app: storing the upload fails with an `ArgumentError`.) A byte order mark is not removed and becomes part of the first label.
- Separator: `,` or `;`. Quote: `"`.
- The line ending is decided by the first `\n`, `\r\n` or `\r` in the text, even one inside quotes. Any other line ending outside quotes makes the file malformed. Inside quotes all are kept.
- An unclosed quote makes the file malformed.
- Misplaced quotes are text. `x"y` stays `x"y`. A quoted cell with text after its closing quote keeps its outer quotes and has inner doubled quotes halved: `"a""b"c` is `"a"b"c`; `""""x` is `"""x`. A space before an opening quote makes the quote plain text, so a separator inside then splits the cell.
- The first row is the header. Labels are not trimmed: `date, amount` has the label ` amount`. An empty label is nil, a quoted empty one is `""`.
- Data cells are stripped (ASCII whitespace and NUL; a no-break space stays). A cell with nothing between its separators is nil; `""` and a cell of spaces are the empty string.
- A blank line between rows is a row of nils. Short rows are filled with nil. Long rows keep their extra cells.
- `csv_headers` is the header row plus one nil for each extra cell of the first data row.

## Rows

Fields: account, date, qty, ticker, exchange_operating_mic, price, amount, currency, name, category, tags, entity_type, notes.

- A field reads the first column with exactly its label. A label that is not in the file reads nil.
- **An unmapped field has a nil label, and nil matches a nil header.** It reads the first column with an empty header or, if there is none, the first cell past the headers. A trailing separator in the header row, or one long data row, therefore fills every unmapped field with that cell.
- nil becomes `""`, except currency (the family's currency) and name (`Imported item`). An empty string is not nil: `""` as a name or currency stays empty.
- qty, price and amount go through number cleaning. Mint differs, see below.

### Number cleaning

| Format | Dropped | Thousands mark | Decimal mark |
|---|---|---|---|
| `1,234.56` | all but digits, `-`, `,`, `.` | `,` | `.` |
| `1.234,56` | all but digits, `-`, `,`, `.` | `.` | `,` |
| `1 234,56` | ASCII whitespace only | space | `,` |
| `1,234` | all but digits, `-`, `,` | `,` | none |

The thousands mark is then removed wherever it stands, the decimal mark becomes `.`, and what remains must be an optional `-`, digits, and optionally `.` and digits. Otherwise the result is `""`.

Consequences, all recorded: `(45.99)` is `45.99`; `1e5` is `15`; `.5` is `""`; `5.` is `5.`; `45.99-` is `""`; a Unicode minus is dropped, so `−5` is `5`; `12.50` in the `1,234` format is `1250`; `1.234,56` read as `1,234.56` is `1.23456`; in the `1 234,56` format a currency sign or a no-break space makes the cell empty.

### Mint

Labels, date format (`%m/%d/%Y`) and `inflows_positive` are set when the import is created. The configuration form lets the user change the labels, the date format and the signage; the `Transaction Type` column is read under that name whatever the type label says. The amount is `to_d` of the raw cell, negated unless the `Transaction Type` cell is exactly `credit`, written with at least one decimal place. The number format is not used. qty, ticker, price, exchange_operating_mic and entity_type stay NULL.

`to_d` reads the number at the start of the text and ignores the rest: `1,234.56` is 1, `$5.00` is 0, an empty cell is 0 (written `-0.0` or `0.0`, so it counts as present). The words `NaN`, `Infinity`, `+Infinity` and `-Infinity`, alone and in this letter case, are read as such and written as `NaN`, `Infinity` or `-Infinity`; the row is then not valid, because `Float()` does not know them.

### Tags

Blank tags are one empty tag. Otherwise the text is split at `|`, trailing empty parts are dropped, and each part is stripped: `a||b` is `a`, ``, `b`; `|` is no tags at all.

## Row rules

In this order, each as (field, message):

1. amount, unless blank, must be a number by Ruby's `Float()` rules (`1_000`, ` 5 `, `1.`, `5e2` pass; `0x1A`, `1,000` do not): `is not a number`. Hexadecimal is refused only at the very start of the text: ` 0x1A` passes, and counts as 0
2. currency must not be blank: `can't be blank`
3. date, unless blank:
   - must match the format and exist: `must exactly match the format: <format>`
   - must lie in [today - 30 years, today], both ends included: `must be between <oldest> and <newest>`. 30 years before 29 February is 28 February.
4. each required field must not be blank: `is required`
5. currency, unless blank, must be in the currency table, in any letter case: `is not a valid currency code`

Blank means empty or only whitespace, Unicode whitespace included. The full sentence is the field name, capitalised, then the message.

| Import | Required, in order | Row limit | Mappings |
|---|---|---|---|
| Transaction | date, amount | 10,000 | category, tag, account |
| Trade | date, ticker, qty, price | 10,000 | account |
| Account | name, amount | 50 | account type |
| Mint | date, amount | 10,000 | category, tag, account |

Transaction and trade imports with an account chosen for the whole file have no account mapping and no account column.

### Dates

`Date.strptime`. Despite the message, the match is not exact: whatever follows the date is ignored (`01/05/2024x` passes), months and days may have one digit, a day may have a space for its first digit, a year may have a sign and any number of digits, and whitespace in the format matches any amount or none. A two-digit year is that year, so `02/05/24` is out of range, not a format error. Up to 1582-10-04 the calendar is Julian and the next ten days do not exist; that only decides which of the two messages is given.

## Amounts

- Transaction, Mint: `amount.to_d`, negated for `inflows_positive`. In the ledger a positive amount leaves the account.
- With `amount_type_strategy = custom_column`: negated exactly when `entity_type == amount_type_inflow_value`. The signage convention is not used.
- Trade: `price.to_d * qty.to_d`, negated unless `inflows_positive`. The stored quantity keeps the file's sign either way.
- Account: the balance is `amount.to_d`; no sign rule applies.
- A nil signage convention behaves as `inflows_negative`.
- qty and price are only required, not checked to be numbers. After an edit, `ten` passes and counts as 0, `NaN` passes and is stored as NaN, and `Infinity` passes and is refused by Postgres.

## Mappings

One per distinct value and kind, with the number of uses. A value equal to the name of a family record, letter case included, maps to it. Otherwise `create_when_empty` is true, unless the value is blank.

- Category, tag: always valid; unmapped means none.
- Account: needs a record, or a non-blank value to create, unless the import has an account.
- Account type: needs a type; there is no default.
- `has_unassigned_account?`: there is an account mapping for `""`. `requires_account?`: that, and the family has no accounts.

## Dry run

Transaction and Mint: `transactions` (rows), `categories`, `tags` (mappings that create). Trade: `transactions`. Account: `accounts` (rows). The Ruby code also counts new accounts and discards the count (`mappings.merge(...)` without `!`).

## After this point

What `import!` does with valid rows and mappings, in one transaction:

1. **Creates mapped records**, for every mapping with a non-blank key, `create_when_empty` and no record, whether or not a row uses it. Categories and tags: `find_or_create_by!(name:)`. Accounts: `create_or_find_by!(name:)` as a `Depository` with balance 0 in the family's currency, linked to the import. The mapping row is updated to point at the record. Account imports skip this step.
2. **Writes one record per row.**
   - Transaction: one `Transaction` (category, tags) with an `Entry` (account, date, amount, name, currency, notes, import), all in bulk with `Transaction.import!(recursive: true)`. Entry validations are not run: an empty name and a date on the oldest day are stored.
   - Trade: resolves each (ticker, exchange) once per import through `Security::Resolver`, which may call a provider and otherwise makes an offline security, then bulk-inserts `Trade` (security, qty, price, currency) with an `Entry` whose amount is the signed amount.
   - Mint: `account.entries.build(...)` and `save!` per row, with validations: an empty name fails (`Name can't be blank`), and so does the oldest day (`must be greater than`). The import's own account is ignored.
   - Account: builds the account with the mapped type and the balance, saves it, then sets an opening balance through `Account::OpeningBalanceManager`: an `opening_anchor` valuation of the same amount dated two years ago.
   - amounts, quantities, prices and balances are rounded to 4 places, half away from zero; 10^15 or more is refused by Postgres.
3. Any exception rolls all of it back. `publish` then stores status `failed` and the message, and does not re-raise.
4. On success the family is queued for a sync (balances, holdings, transfer matching) and the status becomes `complete`.

`publish_later` checks the row limit, then `publishable?`, sets the status to `importing` and queues `ImportJob`. `publish` checks only the row limit.

## Database, clock and network

| Ruby | Here |
|---|---|
| `imports` columns | `Config` |
| `family.accounts / categories / tags` | `Catalog`, a plain input |
| `import_rows`, `import_mappings` | returned values the caller keeps |
| `Date.current`, `30.years.ago` | the `balance.Calendar` service. In a request Ruby uses the family's time zone, in the job UTC |
| `config/currencies.yml` | the `money.Currencies` service |
| `Security::Resolver` (network) | not reached; the plan gives ticker and exchange |

## Left undefined by Ruby

- **Row order.** Rows have random uuid keys and one shared timestamp. `rows` is read with no ORDER BY, and `Import::Row.ordered` sorts by the random id, so the cleaning screen shows rows shuffled. Postgres often gives them in insertion order, but an edited row moves. The fixtures use file order throughout.
- **Mapping order** follows from row order.
- **Two records with one name** (accounts allow it): the last one the database returns is used.
- **Which day it is** near midnight: validity is worked out again at each step and can change between them.

## Not transcribed

Ruby tests that check mocks, HTTP or job plumbing rather than behaviour of this piece: the state predicates with stubbed predecessors (`uploaded?`, `configured?`, `cleaned?`, `publishable?`), `publishes later`, `raises if not publishable`, `handles publish errors`, the interface test, and the controller, job and system tests except the two uploads. All 83 of the import model, controller and job tests were run and pass, once the CSS asset the views need has been built.
