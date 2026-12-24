# csvimport

The CSV import pipeline of the Ruby app in Blood, up to but not including the database writes: parse a file, map columns to fields, clean numbers and dates, check rows, find the values that need a record, and produce the records to write.

Specification, including what the Ruby code does after this point: `../spec/import.md`. Cases: `../fixtures/import_tests.json` and `../fixtures/import.json`.

## Layout

| File | What it holds |
|---|---|
| `config.blood` | `Kind`, `Field`, `Columns`, `Separator`, `Signage`, `AmountRule`, `Resource`, `Config` |
| `table.blood` | `Table`, `Malformed`: CSV text to cells |
| `number.blood` | `NumberFormat`, Ruby's `to_d` and `Float()` readings |
| `date_format.blood` | `DateFormat`: the `strptime` subset |
| `row.blood` | `Row`, `read_rows`, amounts, `Problem`, `Rule` |
| `mapping.blood` | `Mapping`, `Catalog`, `find_mappings`, `DryRun` |
| `plan.blood` | `plan`, `Plan` and the drafts in it |
| `text.blood` | Ruby's `strip` and Rails' `blank?` |
| `bench.blood` | benchmarks |

## Public API

```blood
let config = csvimport.Config {
    kind: .Transactions,
    default_currency: "USD",
    columns: csvimport.Columns { date: .Some("Date"), amount: .Some("Amount"), category: .Some("Category") },
    date_format: csvimport.DateFormat.from_pattern("%Y-%m-%d")?,
}
let table = csvimport.Table.parse(text, config.separator)?
let rows = csvimport.read_rows(config, table)?
let mappings = csvimport.find_mappings(config, rows, catalog)
// The user corrects rows[i].date and so on, and sets mappings[i].target.
provide { balance.Calendar.Utc, money.Currencies.File("currencies.json") } {
    let problems = rows[0].problems(config)
    let made = csvimport.plan(config, rows, mappings)?
}
```

- `Table.parse(text, separator) -> Table fails { Malformed }`. `Malformed { line, kind }` is `UnclosedQuote`, `MixedLineEnds` or `TooLarge`. `table.rows` holds `Option<str>` cells; `headers()`, `is_usable()` (what an upload must be), `distinct(label)`.
- `read_rows(config, table) -> Vec<Row> fails { NumberTooLong }`. A `Row` is thirteen public text fields. `row.get(field)`, `row.tags_list()`, `row.day(config) -> Option<i64>`, `row.signed_amount(config) -> Decimal fails { NumberTooLong, std.Overflow }`.
- `row.problems(config) -> Vec<Problem> needs { balance.Calendar, money.Currencies }`. `Problem { field, rule }` with `message()` and `full_message()` in the app's words.
- `find_mappings(config, rows, catalog) -> Vec<Mapping>`. `Mapping { kind, key, uses, target }`; the target is `Nothing`, `Create`, `Existing(Resource)` or `Type(balance.AccountKind)`. `is_complete(config)`, `creates_record()`, `has_unassigned_account(mappings)`.
- `dry_run(config, rows, mappings) -> DryRun`.
- `plan(config, rows, mappings) -> Plan needs { balance.Calendar, money.Currencies } fails { TooManyRows, NotPublishable, RowRefused }`. `Plan { creates, records }`: first make `creates`, then write `records` (`TransactionDraft`, `TradeDraft` or `AccountDraft`). A `Link` in a draft is an existing record or the name of one in `creates`.
- `Config.mint(currency)` is what a Mint import starts with; the app lets the user change its columns, date format and signage. `Kind.from_name`, `NumberFormat.from_name` and `DateFormat.from_pattern` read what the Ruby app stores and fail with the name they do not know. `kind.required_fields()`, `kind.fields(into_one_account)`, `kind.mapping_kinds(into_one_account)`, `kind.max_rows()`.

Dates are day numbers from 1970-01-01, as in `balance`.

## Running

```sh
cd blood-trial
blood test csvimport                                         # 31 tests
blood test csvimport/laws_tests.blood --seeds 0:200          # the laws on 200 seeds each
blood bench -k csvimport
```

## Tests

- `fixture_tests.blood` runs both layers: 20 of 20 and 1583 of 1586 cases. It pins the number of cases per operation and the number of values compared (18,614 in all), and fails on a member of an expected row, mapping, plan or record it does not know. Three cases are on the skip list. In two a row type of NULL equals an inflow value of NULL: a `Row` has no NULL, and only a Mint row read from a file has a NULL type, where the app offers no type column. The third is a hexadecimal amount after a space (difference 12).
- When a write fails, the reason in `RowRefused` is checked against the cause Ruby's message names; the rest of the wording is not. Ruby's ISO text is not compared for years outside 1583 to 9999, which `Row.day` does not hold.
- `import_tests.blood` covers what fixtures cannot: error lines and kinds, numbers too long for a decimal, the 10,000-row limit, orders Ruby leaves to the database, stale mappings.
- `laws_tests.blood`: a number written in a format reads back; cleaning gives a number or nothing; a file written by the `csv` package reads back cell for cell; a day in any offered format reads back and passes exactly when in range; turning the signage around negates every amount; every value has exactly one mapping and the uses add up; a plan has one record per row and creates what its links need.
- Two rounds of single-line breaks of the implementation were tried, 37 by the author and 122 by a reviewer. Four passed at first in each round: the width of a space-padded day, `%%` after a year, a no-break space as an account and the rounding mode of a trade amount; then the first and last of the days dropped in 1582, a trade amount rounded twice, and a fixed clock in `plan`. Oracle cases were added and all are now caught. Each contract, service and law was also shown to fail when the code behind it is broken.
- Every expected value of the oracle layer was altered once, one at a time (about 18,500), to see that the tests notice. They do, except for members with no meaning here: the type of a mapping that is no account type, and the create flag of one that is.
- About 140,000 generated inputs were run through Rails and this package. What they found is fixed or is difference 12.

What the tools said: `blood lint` 0 findings. `blood test --guard` and `--asan` pass the 24 native tests and refuse the 7 tape tests ("tape, search and trace require VM execution"). `blood lint --dead` lists only the benchmarks and their helpers, and 133 definitions that only tests use, because no program calls this library yet. `blood map --smells`: the most branches in one function are 20, in `read_civil`. The slowest test takes 0.5 s.

`blood bench`, 10,000 rows of six columns, -O3, median: parse 2.6 ms, map to fields 1.2 ms, check 1.0 ms, find mappings 1.4 ms.

## Differences from the Ruby behaviour

1. **State is the caller's.** Ruby stores rows and mappings in tables; here they are values. The status machine, templates, revert and the UI's option lists are not ported.
2. **No NULL in a row.** Fields Ruby leaves NULL (five of them in a Mint row) are `""`.
3. **Number range.** A `Decimal` holds about 28 digits. A longer number fails `NumberTooLong` (`RowRefused` in `plan`) and is never rounded silently. For Mint this fails in `read_rows`, so one such cell stops the file. `NaN` and `Infinity` fail the same way where Ruby computes with them; as a Mint amount they stay text, and the row is refused as `is not a number`, as in Ruby. The exact product in `signed_amount` can be rounded by the decimal package beyond 28 digits; `plan` rounds once, from the operands.
4. **Date patterns** may use `%Y %m %d %e %%` and plain text, and must name year, month and day. That covers the nine formats the app offers. Ruby accepts any `strptime` pattern a request sends, and fills in missing parts from today.
5. **Failures are typed and earlier.** What Ruby finds out while writing (no account, a number of 10^15 or more, and for Mint a blank name or the oldest day) is `RowRefused { row, reason }` from `plan`. The outcome is the same: nothing is imported.
6. **Order is defined**: rows in file order, values in order of appearance. Ruby leaves both to the database.
7. **Choices are kept.** Editing a row does not touch the mappings; call `find_mappings` again if the values changed, and carry over the choices. Ruby resets them all (see findings).
8. **Zero has no sign**, except in the text of a Mint amount, which is `-0.0` as in Ruby.
9. **Currency codes** are compared in ASCII. Ruby lower-cases Unicode, so a code spelled with the Kelvin sign for K passes there.
10. **An account import's create flag** is not kept. Ruby sets it and nothing reads it.
11. **`TradeDraft.ticker`** is as the file has it. Ruby's security resolver upper-cases it.
12. **A hexadecimal amount after a space** (` 0x1A`, possible only by an edit) is `is not a number`. Rails looks for `0x` at the very start only, so it lets this one through and imports 0.
13. **A trade quantity or price edited to `NaN`** is refused by `plan`. Ruby stores a trade of NaN shares; Postgres accepts it.
14. **A NUL character** in a file is accepted (`Table.parse` strips it at the ends). In the app such a file cannot be uploaded: Postgres text cannot hold it, and the request fails with an `ArgumentError`. Whoever stores these rows must expect that.

## Findings in the Ruby code

Reproduced here unless noted. All were seen in a run, not only read.

1. **`Import#sync_mappings` deletes other families' mappings.** `mapping_class.where.not(id: ...).destroy_all` has no import scope. Configuring or editing any import destroys every mapping of the same kinds in the whole database. Checked with two families: 4 mappings before, 0 after. Not reproduced: this package holds no shared state.
2. **Editing a row discards the user's choices.** The same method overwrites each mapping's record and create flag. Not reproduced.
3. **Mint amounts with a thousands separator are cut**: `1,234.56` is imported as 1, `$5.00` as 0. A missing amount is 0 and passes the required check.
4. **Parentheses lose their meaning**: `(45.99)` becomes +45.99. `1e5` becomes 15. `12.50` in the whole-number format becomes 1250.
5. **An extra cell or an empty header fills every unmapped field**, including currency and account.
6. **"Must exactly match the format" does not**: anything after the date is ignored.
7. **The dry run never shows new accounts**: the merged count is thrown away.
8. **Entry validations are skipped** for transactions: blank names and the oldest day are stored. Mint validates, and so fails the whole import on rows its own cleaning screen calls valid.
9. **A Mint import with an account set** counts a blank account as fine, then fails with `undefined method 'entries' for nil`.
10. **Rows are shown in random order**: `ordered` sorts by a random uuid.
11. **qty and price are never checked to be numbers.** An edited `ten` is imported as 0.
12. **Lower-case currencies are stored as typed** (`eur`).
13. **A trade can be stored with a quantity, price and amount of NaN** by editing a row (see difference 13).
14. **An amount of ` 0x1A` passes the number check and is imported as 0** (see difference 12).

## Blood features used and why

- **Services.** `balance.Calendar` and `money.Currencies` are reused, so a program provides one clock and one currency table for all packages. Only `problems` and `plan` need them; everything before is pure.
- **Enums for choices**: `Mapping.Target` replaces three nullable columns (`mappable`, `create_when_empty`, `value`), `AmountRule` holds the inflow value only where it means something, `Records` ties the draft type to the import kind.
- **Typed failures** that carry the line, the row or the text.
- **Contracts**: `NumberFormat.clean` ensures plain decimal text or nothing; `read_rows` ensures one row per data row; `stored` ensures the number fits its column.
- **`priv` parts** in `DateFormat`: a value of the type is a pattern that was read.
- **The `csv` package** with spans, so that the row terminator and the broken-quote cases can be checked against the source text.
- **Tape tests**, comprehensions, `let ... else`, `catch` with returns, struct update.

Considered and not used:

- `std.SecureMap` for the values of an uploaded file. The skill recommends it for untrusted keys; it needs `std.sys.Random` and can fail with `IoError`, which `find_mappings` would pass on to every caller. `Map` is used, so a hostile file can slow it down.
- A refined type for clean number text: the user edits these fields freely.
- `verify`: it would need a separate package to keep `blood lint` clean (see `money/README.md`); the tape tests cover the laws.

## Blood problems met

1. **The `csv` package accepts mixed line endings and halves no quotes in `"a""b"c`.** Both differ from Ruby. `Table.parse` compares each terminator with the first and rewrites such cells.
2. **Text made from a slice counts as a view of it.** `out.push(raw[1..close].replace("\"\"", "\""))` with `raw: str` is refused: `view_escapes: borrowed view`, although `replace` returns an owned `str`. The hint's `.to_owned()` is then refused too: ``dot_call: no method `.to_owned` on `str` ``. `.clone()` on the slice works.
3. **A layer's `let` step takes one plain call.** `let table: money.CurrencyTable = money.CurrencyTable.load(fixture_path("..."))?` is refused with `unsupported construct: layer_step`, reported at every `provide` as well. The tests provide `money.Currencies.File(path)` instead.
4. **`std.time.Date` has no `Eq`, `Ord` or `Show`**, so a struct holding one cannot derive them, and `date <= oldest` is `invalid_operator`. Dates here are day numbers. *`==` and `<=` work in Blood 0.0.22.*
5. **A contract may not call a function with a `while` loop**: `totality_violation: a definition held to totality returns on some path`. The message does not name the loop. A `for` over a range is accepted.
6. **`(table.rows[0][0] ?? "").len()`** in an `assert` is refused with `unsupported ownership: BIR ownership rule BorrowedDef`. Comparing the `Option` works.
7. **`catch { _ as e => ... }`** does not parse; a plain name (`e => ...`) binds the failure.
8. **Private methods are private to their file**, so shared helpers are free functions (`column_of`, `day_number`), as the skill warns.
