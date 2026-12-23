# money

> **After the merge into the workspace** (supersedes anything below that says otherwise):
> `../ci.sh` now lints our own packages by name (`blood lint money money.laws balance store`),
> so dependencies that fail Blood's lint (`verify`, `tls`) no longer block the gate. `ci.sh`
> passes with 161 tests across the workspace. `money/laws` is an ordinary member of the root workspace, so its `verify` tests run in `ci.sh`; the nested `money/workspace.blood` is gone.

A Blood port of the Ruby `Money` value type from `lib/money.rb`: exact decimal amounts in a currency, with arithmetic, comparison, display formatting and currency exchange. Amounts are `decimal.Decimal` throughout; there is no floating point anywhere in the package.

A `Money` is a `Copy` value of 24 bytes (a 16-byte decimal and a one-word currency code). Everything that comes from outside the program is a service: the currency table (`Currencies`), the exchange-rate store (`Rates`) and the clock (`std.sys.Clock`). Functions that use one say so in `needs`; whoever starts the program, or a test, supplies a layer with `provide`.

## Files

| File | Contents |
|---|---|
| `currency.blood` | `Code` (the packed ISO code), `Precision`, `Currency`, `UnknownCurrency`, `DEFAULT_CURRENCY` |
| `table.blood` | `CurrencyTable` (plain data, loaded from JSON), `InvalidTable` |
| `currencies.blood` | The `Currencies` service, its layers `Currencies.Memory` and `Currencies.File`, and the lookups built on it (`Code.of`, `Currency.find`, `Currency.options`, `Currency.popular`) |
| `money.blood` | `Money`, typed arithmetic, strict variants, `InvalidAmount`, `CurrencyMismatch` |
| `exchange.blood` | `Rate`, the `Rates` service and its layers `Rates.Empty`, `Rates.Fixed`, `Rates.Memory`, `Money.exchange_on`, `Money.exchange_to`, `today`, `ConversionError`, `NegativeRate` |
| `format.blood` | `FormatOptions`, `Currency.format_options`, `Money.format`, `Money.format_with` |
| `operand.blood` | `Operand`: Ruby's run-time operator dispatch (Money or number on either side), `TypeMismatch` |
| `bench.blood` | `bench_add`, `bench_cmp`, `bench_format` for `blood bench` |
| `world_tests.blood` | What the tests provide: the fixture table layer, a clock stopped on a known day, a four-currency in-memory table |
| `fixture_tests.blood` | Runs all 64 cases of `../fixtures/money.json` (19 tests) |
| `money_tests.blood` | Tests for behaviour the fixtures do not pin (25 tests; see "What the fixtures do not pin") |
| `operand_tests.blood` | `Operand` with a plain number on both sides, and the `TypeMismatch.kind` each refused pairing reports (3 tests) |
| `services_tests.blood` | The services with in-memory and fixed layers, the table checks, and the zero-allocation budget (11 tests) |
| `laws_tests.blood` | Eleven laws on generated amounts, as seeded tape tests |
| `laws/` | A second package, `money.laws`: nine property tests run by `pkg/verify` through the public API |
| `workspace.blood` | Joins `.` and `laws` so that `laws` can depend on `money` (see "Running the tests") |

## Running the tests

The workspace gate is `../ci.sh` (check, lint with zero findings, every test without the verdict cache). From the workspace root, `blood test money` should end with a line containing `picked=69`, `passed=69` and `failed=0`; `executed` drops when a test that reads no files is served from the cache.

From this folder:

```
blood check
blood lint money laws      # name the packages: a bare `blood lint` here also reports 12 findings inside verify's own source
blood test                 # money (69) and the verify suite (9): picked=78
blood test laws            # the verify suite alone
blood test . --seeds 64 -k "law:"    # the tape laws on 64 seeds instead of 8
blood bench
```

The fixture tests read `../fixtures/money.json`, `../fixtures/currencies_full.json` and `../fixtures/currencies.json` through the `fixture_path` helper, with the real file system provided as `std.sys.SystemFs`. `fixture: every case is executed or explicitly skipped` asserts that exactly 64 cases ran minus the entries of `skip_list()` in `fixture_tests.blood`, which is empty. The 18 `fixture: <operation>` tests each assert their group's case count.

Two things about the property tests are forced by blood 0.0.19 and are worth knowing before copying the pattern:

- **The verify suite is not part of `ci.sh`.** `blood lint` with no target reports advice findings inside dependencies, `verify` has twelve, and `ci.sh` requires zero. A root `blood-lint.json` can only allow those rules for every package, so `verify` is not a test dependency of `money`. It is a dependency of `money.laws`, which the root workspace does not list. The laws in `laws_tests.blood` need no dependency and do run in `ci.sh`.
- **Tape tests run on the VM engine, which refuses a layer that owns heap state** (`host effects require native execution`). `laws_tests.blood` therefore calls the pure core (`Money.new`, `format_with`, `parse_amount`, `Currency.format_options`); the verify suite runs natively and exercises the same laws through `Currencies.Memory` and the `Rates` layers. `blood test --guard`, `--asan` and `--release` refuse the eleven tape tests for the same reason and run the other 58.

## Currency data

`CurrencyTable.from_json(text)` and `CurrencyTable.load(path)` read `{ "currencies": { "<code>": { ...fields } } }`. The member name is the lookup key, with letter case ignored, and must spell the entry's `iso_code`.

`../fixtures/currencies_full.json` is the full 179-entry table. It was generated from `config/currencies.yml` with Ruby's own YAML loader, so it holds exactly what the Ruby class reads:

```
ruby -ryaml -rjson -e 'd = YAML.safe_load(File.read("config/currencies.yml"), aliases: true); File.write("blood-trial/fixtures/currencies_full.json", JSON.pretty_generate({ "currencies" => d }))'
```

(the checked-in file also carries `source`, `note` and `full_table_count` members).

## Public API

```
money.DEFAULT_CURRENCY                      Code           USD
money.DEFAULT_LOCALE                        "en"
money.DIVISION_ROUNDING                     decimal.Rounding.HalfAwayFromZero
money.Precision                             u8 where self <= 28

service Currencies                          get(code) / contains(code) / len() / all()
  layer Currencies.Memory(move table)       a CurrencyTable already in memory
  layer Currencies.File(move path)          reads the JSON file once; needs { std.sys.Fs } fails { std.sys.IoError, std.Malformed, InvalidTable }
service Rates                               find(from, to, date) -> Option<Rate>
  layer Rates.Empty                         holds no rate
  layer Rates.Fixed(move rate)              answers every lookup with one rate
  layer Rates.Memory(move quotes)           a Vec<Quote { from, to, date, rate }>
std.sys.Clock                               read by today() and exchange_to

CurrencyTable.from_json(text)               -> CurrencyTable   fails { InvalidTable }
CurrencyTable.load(path)                    -> CurrencyTable   needs { std.sys.Fs } fails { std.sys.IoError, std.Malformed, InvalidTable }
table.get(code) / table.contains(code) / table.len() / table.to_vec()

Code                                        Copy, Eq, Ord, Hash, Show; no public constructor
Code.of(text)                               -> Code            needs { Currencies } fails { UnknownCurrency }
Code.is_known(text)                         -> bool            needs { Currencies }
code.to_str()                               -> str             "USD"

Currency { code, name, symbol, priority, iso_numeric, html_code, minor_unit,
           minor_unit_conversion, smallest_denomination, separator, delimiter,
           default_format, default_precision: Precision }
Currency.find(text)                         -> Currency        needs { Currencies } fails { UnknownCurrency }
Currency.options()                          -> Vec<Currency>   needs { Currencies }   by priority, then name
Currency.popular(count)                     -> Vec<Currency>   needs { Currencies }   lowest priority numbers first
currency.step()                             -> Decimal         0.01 for USD
currency.unit()                             -> str             "$", "CA$", "€"
currency.format_options(locale)             -> FormatOptions
==, <, > on Currency                        by code

Money { amount: Decimal, currency: Code }   Copy, Eq, Ord, Hash, Show
Money.new(amount, currency)                 -> Money
Money.of(amount, code: Option<str>)         -> Money           needs { Currencies } fails { UnknownCurrency }
Money.parse(text, code: Option<str>)        -> Money           needs { Currencies } fails { InvalidAmount, UnknownCurrency }
Money.from_optional(amount, code)           -> Option<Money>   needs { Currencies } fails { UnknownCurrency }
==, <, <=, >, >= on Money                   amount, then code on a tie
m.is_zero() / m.is_negative() / m.is_positive()
m.neg() / m.abs()
a.add(b) / a.sub(b)                         -> Money           left currency, no check
a.add_scalar(n) / a.sub_scalar(n) / a.mul(n)
a.div(n)                                    -> Money           fails { std.DivByZero, std.Overflow }
a.div_rounded(n, places: Precision, rounding) -> Money
a.ratio(b)                                  -> Decimal
a.add_strict(b) / a.sub_strict(b) / a.ratio_strict(b) / a.cmp_strict(b)
                                            fail CurrencyMismatch on two different currencies

Rate.new(value)                             -> Rate            fails { NegativeRate }
Rate.ONE / rate.value()
today()                                     -> std.time.Date   needs { std.sys.Clock }   UTC
m.needs_rate(to)                            -> bool
m.exchange_on(to, date, fallback: Option<Rate>)
                                            -> Money           needs { Rates } fails { ConversionError, std.Overflow }
m.exchange_to(to, fallback: Option<Rate>)   -> Money           needs { Rates, std.sys.Clock }   exchange_on for today

m.format(locale)                            -> str             needs { Currencies } fails { UnknownCurrency, std.Overflow }
m.format_options(locale)                    -> FormatOptions   needs { Currencies } fails { UnknownCurrency }
m.format_with(options)                      -> str             fails { std.Overflow }
FormatOptions { unit, precision: Precision, delimiter, separator, format }

Operand.Amount(Money) | Operand.Scalar(Decimal)                Copy
left.add(right) / left.sub(right)           -> Operand
left.mul(right) / left.div(right)           -> Operand         fails { TypeMismatch, ... }
left.equals(right)                          -> bool            fails { TypeMismatch }
left.cmp(right)                             -> Ordering        fails { TypeMismatch }
```

`code: .None` means `DEFAULT_CURRENCY`. Every failure is a struct with typed fields: `UnknownCurrency { code: str }` (the text asked for), `InvalidTable { reason }`, `InvalidAmount { text }`, `CurrencyMismatch { left: Code, right: Code }`, `ConversionError { from: Code, to: Code, date: std.time.Date }`, `NegativeRate { value }`, `TypeMismatch { kind }` where `kind` is `.MoneyTimesMoney`, `.NumberOverMoney`, `.NumberBeforeMoney` or `.NonZeroNumber`, plus `std.Overflow` and `std.DivByZero` from the decimal package. `decimal.InvalidScale` no longer appears in any signature: a `Precision` cannot be an invalid scale.

Example (a program entry or a test; a helper would name the services in `needs` instead):

```blood
provide { std.sys.SystemFs, std.sys.Clock.Live, money.Currencies.File("currencies_full.json"), money.Rates.Fixed(rate) } {
    let price = money.Money.parse("1000.899", .None)?
    price.format("en")?                                   // "$1,000.90"
    let yen = price.exchange_to(money.Code.of("jpy")?, .None)?
    let whole = money.FormatOptions { precision: 0, ..price.format_options("en")? }
    price.format_with(whole)?                             // "$1,001"
}
```

A layer's arguments are evaluated outside the `provide` block they appear in, so an argument that itself needs a service (a path found through `std.sys.Fs`, say) is computed in an outer block first.

### Two layers

Ruby decides at run time what `a + b` means. This port splits that in two:

- The `Money` methods are the typed API. `mul` and `div` take a number, `ratio` takes Money, so "Money times Money" and "number divided by Money" cannot be written.
- `Operand` reproduces Ruby's operator dispatch for callers whose operand kinds are only known at run time, and is what the fixtures exercise. Ruby's `TypeError` is the `TypeMismatch` failure.

### Exchange

`exchange_on` asks the `Rates` service for (from, to, date) and falls back to the caller's rate when the store has none; `exchange_to` does the same for today's date, read from `std.sys.Clock`. When the currencies match, neither consults the store, as in Ruby. The application provides a layer over its rate table; tests provide `Rates.Fixed`, `Rates.Empty` or `Rates.Memory`.

### Pure core, thin service wrappers

Each operation that needs a service is a short wrapper over a pure function: `Money.format` is `Currencies.get` then `Currency.format_options` then `Money.format_with`; `Money.parse` is `parse_amount` then `Code.of`. Tests that cannot provide a layer (the tape tests, see above) and the benchmarks call the pure half.

## Blood features used and why

| Feature | Where | What it bought |
|---|---|---|
| Services in `needs`, layers in `provide` | `Currencies`, `Rates`, `std.sys.Clock`, `std.sys.Fs` | The table, the rate lookup and today's date were parameters threaded through every call (`Money.parse(table, ...)`, `exchange_to(to, date, store_rate, fallback_rate)`). Now a signature says what it reaches outside the program, and a test swaps it in one line. The fixture's `store_rate` is literally a store: `provide { Rates.Fixed(stored) }` |
| Layer with a `let` step and a `fails` row | `Currencies.File` | The file is read once when the layer is provided; a missing or invalid file fails at the `provide`, not at the first lookup |
| `bundle` | `FullTable`, `FixtureWorld` in `world_tests.blood` | One name for "real files, the fixture table and a stopped clock" in 39 tests |
| Standard test layers | `std.sys.Clock.Fixed`, `std.sys.SystemFs` instead of `std.sys.Host` | Tests hold only the capabilities they use |
| `@derive(Copy, Eq, Ord, Hash, Show)` | `Money`, `Code`, `Rate`, `Operand` | The hand-written `Eq` and `Ord` for Money are gone: field order (amount, then code) is the Ruby ordering. `Money` keys a `Set` or `Map`. Copying replaced a clone of a 13-field `Currency` on every arithmetic result |
| `priv` field with a checked constructor | `Code { priv packed }`, `Rate { priv value }`, `CurrencyTable { priv by_code }` | Another package cannot build a `Code` except through `Code.of`, which asks the provided table, or by reading one off a `Currency`; a `Rate` cannot be negative |
| Refinement type | `Precision = u8 where self <= 28` | `default_precision`, `FormatOptions.precision` and `div_rounded`'s `places` cannot be an invalid decimal scale; the checker proves literals (`precision: 0`) and `Precision.check` covers table data. `decimal.InvalidScale` left four signatures |
| `requires` / `ensures` | `Money.neg`, `abs`, `add`, `sub`, `exchange_on`, `Rate.new`, `Code.to_str`, `Currency.step`, `Currency.popular`, `grouped` | Postconditions that always hold (the result keeps the left currency, `abs` is never negative, `exchange_on` lands in the target currency). They are runtime checks: breaking `abs` on purpose trapped `ensures_violation in money.Money.abs` |
| Typed failures | every `fails` row | Error fields are `Code`, `std.time.Date`, `decimal.Decimal` and an enum, not text; `TypeMismatch { operation: str, reason: str }` became `TypeMismatch { kind }` |
| `std.time.Date` | `exchange_on`, `Quote`, `ConversionError` | The date was a `str` that was only echoed back; now the store is asked for a real date |
| Seeded tape tests `(seed: u64, mut t: std.Tape)` | `laws_tests.blood` | Eleven laws on generated amounts in `ci.sh`, with shrinking and `bt1_` replay tokens, no dependency |
| `pkg/verify` (`verify.property`, `verify.compare`) | `laws/laws_tests.blood` | The seven requested laws and the half-rounding law through the public API and the services, 300 trials each, and grouping checked against a second implementation |
| `@budget(max_heap_allocs: 0)` | `arithmetic_off_the_heap` in `services_tests.blood` | Arithmetic, comparison and `Operand` dispatch are checked to allocate nothing; adding one long string to the wrapper trapped `heap_budget_exceeded` |
| `blood bench` | `bench.blood` | `bench_add` 8.9 ns (the first port, which cloned the currency: 22.4 ns on the same machine), `bench_cmp` 1.3 ns, `bench_format` 131 ns |
| Comprehensions, `is` patterns, `let ... else`, tuple `match`, `expr catch { .. }`, `..base` struct update, leading-dot variants | throughout | `Operand` matches `(left, right)` in four flat arms instead of nested matches; `CurrencyTable.to_vec` is one comprehension |

## Features considered and not used

- **`verify` as a test dependency of `money` itself.** Tried: `blood pkg add verify --test`. `blood lint` then prints twelve advice findings inside `.blood/pkgs/<hash>/{conform,linear,liveness,run,space}.blood` and no `ok: 0 lint findings` line, so `ci.sh` fails. A `blood-lint.json` beside `money/package.blood` is ignored; one at the workspace root works but can only allow the four rules everywhere. Hence the separate `laws` package.
- **A layer for the currency table in the tape tests.** Tried: `provide { Currencies.Memory(move table) }` inside a `(seed: u64, mut t: std.Tape)` test. Refused: `host effects require native execution`. A layer whose state is `Copy` (`Rates.Fixed`) is accepted.
- **An enum as the error type for `TypeMismatch`.** Tried: `pub enum TypeMismatch { MoneyTimesMoney, ... }` with `fail .MoneyTimesMoney`. A `catch` arm must then name every variant (`TypeMismatch { .. }` is refused: "is an enum and cannot be matched with a struct pattern"; `TypeMismatch(_)`, a bare `TypeMismatch` and `TypeMismatch._` are refused too), which turns "any type error" into a four-way alternation at every call site. A struct holding a `Kind` enum keeps both.
- **`??` to chain two `Option`s** (`Rates.find(..) ?? fallback`). Refused: "expected `money.Rate`, found `std.Option<money.Rate>`"; `??` takes a plain default. `exchange_on` uses an `if .. is .Some` chain.
- **A model check** (`verify.spec`, `explore`). Money has no states or transitions to explore; the laws are the specification. The forward balance calculator is the natural place for one.
- **An enum for the format template.** The table holds three templates (`%u%n`, `%u %n`, `%n %u`), but the field is data that ActiveSupport defines as free text, and the fixture compares it as text.
- **A service for the locale.** Ruby reads the ambient `I18n.locale`. The naming guide keeps request-scoped values out of services, so the locale stays a parameter.
- **`@derive(std.Json)` to decode the table.** Not tried. The loader has to turn `""` into "not set", check the key against `iso_code`, build `Code` and `Precision`, and report which entry and field was wrong in the words an existing test expects.
- **`default` layer on the services.** A default layer must be stateless and take no parameters; a table or a rate store is neither.
- **`@budget` on the library functions.** The perf guide says a budget stops inlining, so it sits on a private test wrapper.
- **`@overflow(wrap)`, SIMD, arenas, `linear` types, `defer`.** Nothing here wraps on purpose, scans bytes in bulk, builds temporary slices or owns a resource.
- **A `Bytes` builder in `format_with`.** It would save the two `replace` allocations; at 131 ns a call and with formatting off the calculation path it was not worth the extra code.

## Differences from the Ruby behaviour

1. **Division precision.** Ruby `Money / n` on a non-terminating quotient keeps about 32 significant digits (`BigDecimal` 4.0.1: `1000 / 3` is `333.33333333333333333333333333333`, 32 digits; `2 / 3` ends in `...667`). `decimal.Decimal` holds a 96-bit mantissa with scale up to 28, so the rule here is: return an exact quotient unchanged, otherwise round half away from zero (`DIVISION_ROUNDING`, the same direction as `BigDecimal`'s default mode) to as many decimal places as fit, at most 28 places and about 28 to 29 significant digits. `1000 / 3` is `333.33333333333333333333333333` (26 places) and `2 / 3` is `0.6666666666666666666666666667` (28 places). The three divide fixtures only use exact quotients (1000 / 2, 1000 / 500, and a type error), so they do not depend on this. `div_rounded` takes an explicit scale and rounding mode.
2. **Bounded amounts, and silent rounding at the limit.** `BigDecimal` is arbitrary precision. Here an amount must fit a 96-bit mantissa (28 to 29 significant digits) with at most 28 decimal places. `Money.parse` fails `InvalidAmount` on text that does not fit exactly. `add`, `sub`, `mul` and `exchange_to` are exact while the exact result fits. When it does not, the decimal package does NOT fail as long as there are decimal places it can drop: it rounds the result half-even to the digits that fit, without any signal. That happens past 28 decimal places (`0.0000000000000000000000000001 * 0.5` is `0`), and also well before 28 places when the result has too many significant digits: `9534454710.69249018 * -4007.3798843851` is `-38208182016209.843366287217088` here and `-38208182016209.843366287217088318` in Ruby, and `0.3333333333333333333333333333 + 10000000000` is `10000000000.333333333333333333`. Only a result whose whole part exceeds the mantissa fails `std.Overflow`. A product is exact whenever the two factors' significant digits add up to 28 or fewer and their decimal places add up to 28 or fewer (an 18-digit amount times a 10-digit rate, say); a caller multiplying longer amounts by longer rates loses the digits beyond about the 28th significant one.
3. **Mixed currencies.** `add`, `sub`, `ratio`, `==` and the ordering operators follow Ruby and the fixtures: no currency check and no conversion (USD 1000 + EUR 500 is USD 1500; USD 999 < EUR 1000). The `*_strict` methods are an addition that fails `CurrencyMismatch`; Ruby has no equivalent.
4. **Type errors.** In the typed API the invalid pairings do not compile. Through `Operand` they fail `TypeMismatch`. Number-with-number pairs, which never reach Ruby's Money, do plain decimal arithmetic.
5. **Comparing with zero.** Ruby allows integer `0` and a `BigDecimal` zero but raises for float `0.0` and `nil`. There are no floats or nil here: any `Decimal` zero is accepted, whatever its scale (`0.00` included). As in Ruby, `0 == money` works, and a number on the left of an ordering comparison is a type error.
6. **`Currency#step`** returns a `Decimal` (`0.01`), not a float.
7. **`exchange_to` date and store.** As in Ruby, `exchange_to` uses today and asks the store for (from, to, date); `exchange_on` takes the date. Today is the UTC date of `std.sys.Clock`, where Ruby's `Date.current` uses the application's time zone. The store is the `Rates` service rather than a `store:` argument on each Money. A `Rate` cannot be negative (`Rate.new` fails `NegativeRate`); Ruby multiplies by whatever number it is given.
8. **`ConversionError`** carries `from` and `to` as `Code` and `date` as `std.time.Date`, but no message text.
9. **Locales** are plain strings matched exactly (`"nl"`, `"pt"`, `"en"`, `"en_IE"`); Ruby converts to a symbol. The ambient `I18n.locale` does not exist: the caller passes the locale (`DEFAULT_LOCALE` is `"en"`). Two things Ruby does with the locale are not reproduced:
   - Ruby also hands the locale to ActiveSupport, which reads `number.currency.format` from `config/locales/defaults/<locale>.yml`. Money overrides unit, precision, delimiter, separator and format, but not `strip_insignificant_zeros` or `significant`. Three of the 117 locale files set those, so in Ruby `bs` and `pl` drop trailing zeros (`$1,000`, `$1,234.5`) and `hu` treats the precision as significant digits (`$1,234.50` prints as `$1,200`). This port prints `$1,000.00`, `$1,234.50` in every locale. For all other locales the output was compared with Ruby's for all 179 currencies and matched.
   - Ruby raises `I18n::InvalidLocale` for a locale it has no file for, which includes `en_IE` (the file is `en-IE`), so the `EUR`/`en_IE` override cannot be reached through `format(locale: :en_IE)` there. Here `format("en_IE")` returns `€1,000.12`, and unknown locale names fall back to the currency's own format.
10. **Format options.** Ruby merges a hash of caller options (`format(precision: 0)`) and passes unknown keys on to ActiveSupport. Here the caller builds a `FormatOptions` from `format_options(locale)` and calls `format_with`; only unit, precision, delimiter, separator and format exist. Precision is a `Precision`, at most 28.
11. **Negative amounts that round to zero.** ActiveSupport (7.2) keeps the minus sign when `abs(amount) * 10**precision >= 0.5`, computed on the `BigDecimal`; here the sign is dropped exactly when the half-up rounded value is zero. The two rules are the same rule (`-0.004` USD is `$0.00`, `-0.005` USD is `-$0.01`).
12. **Currency lookup** lower-cases ASCII letters only, and accepts only text (Ruby also accepts a Symbol or a Currency). The table is the `Currencies` service; Ruby reads `config/currencies.yml` into a class-level cache. A code is one to eight ASCII letters or digits; any other text is `UnknownCurrency`. A Money holds the code, not the currency record, so `format` looks the record up and can fail `UnknownCurrency` if it is run under a different table from the one the Money was made with.
13. **Currency fields.** `minor_unit`, `iso_numeric`, `html_code` and `smallest_denomination` are `Option`. `smallest_denomination` is `""` for three entries in the YAML (`xpt`, `xts`, `xfu`) and null for nine; both read as `.None`. `default_precision` above 28 is rejected as `InvalidTable` (the table's largest is 8), as is an entry whose key does not spell its `iso_code` (all 179 do). `iso_code` is the `code` field, read as text with `currency.code.to_str()`.
14. **`popular`** takes the count as an argument (Ruby fixes it at 12). Among equal priorities it keeps table order (`Vec.sort_by` is stable); Ruby's `sort_by` leaves that order undefined. `as_options` is `Currency.options()`.
15. **Division by zero** fails `std.DivByZero`. Ruby with `BigDecimal` 4.0.1 returns a Money whose amount is `Infinity` (older versions raise `ZeroDivisionError`).
16. **Amount text.** `Money.parse` takes decimal text (`"1000.899"`, also `"1e3"`, `"+5"`, `".5"`); spaces, `_`, `,`, `Infinity` and `NaN` are `InvalidAmount`. Ruby's constructor takes a number and rejects a String.
17. **Not ported:** `as_json`, `to_f`, `to_s`, the ActiveModel validation of the source object, `Money.default_currency=`, and the `Monetizable` concern (only `Money.from_optional`, its nil rule, exists). Constructing from a Money is a plain copy.

## What the fixtures do not pin

The 64 fixture cases use whole-number operands for every sum, difference, product and comparison. On their own they cannot tell this library from one that rounds results to cents: deliberately breaking `add`, `sub`, `mul`, `neg`, `abs`, `Money.parse`, `==` or `<` to work at two decimal places leaves all 19 fixture tests passing. The tests in `money_tests.blood` close that gap (`arithmetic keeps every decimal place`, `comparisons and predicates see amounts below the display precision`, `exchange keeps every decimal place of the product`) along with the others found the same way: the division rounding direction on an exact tie, grouping for whole parts of exactly 3, 6 or 9 digits, currencies that share a symbol, a number on the left of a comparison, zero being neither positive nor negative, ordering by ISO code rather than name, and letter case in `contains`. Their expected values were produced by running the Ruby original (`lib/money` with ActiveSupport 7.2.3.1), except the division digits, which are this port's documented rule.

The laws in `laws_tests.blood` and `laws/` cover the same ground on generated amounts. Three deliberate breaks were run against them: dropping the "rounds to zero" test from the sign rule in `format_with`, rounding `add_scalar` to four places, and removing the same-currency shortcut from `exchange_on`. Each was caught by both suites (the first only after the generator was changed to draw the digit count before the digits, so that amounts under a cent are common).

### Second audit

An independent audit of the rework ran 106 single-line breaks of the implementation against the suite. Fifteen passed every test, and each now has a test that fails on it:

| Break that passed | Test that now catches it |
|---|---|
| `div_rounded` ignores its rounding argument | `div_rounded rounds in the direction the caller names` |
| `smallest_denomination` read from the `priority` member (USD and CAD hold the same number in both) | `smallest_denomination is read from its own table member` |
| `Currencies.File` answers `all()` with nothing | `a table read from a file serves every operation of the service`, which also checks that a missing file fails at the `provide` |
| `Currency.find` reports the upper-cased code instead of the caller's text | `an unknown currency is reported as the caller wrote it` |
| `Rates.Memory` ignores the target currency | `a stored rate answers only for its own pair` |
| Any `TypeMismatch.Kind` swapped for another (four breaks; no test read `kind`) | `each refused pairing says which rule it broke` |
| The number-with-number arms of `Operand` (six breaks: `+`, `-`, `*`, `/` rounding, `==`, ordering; unpinned in the first port too) | `two plain numbers do plain decimal arithmetic`, `two plain numbers compare as numbers` |

The audit also measured what the law generators reach. Two independently drawn amounts were equal in 3 of 512 draws over the eight default seeds, so the "code breaks ties" rule and equality across scales were nearly untested by the laws, and an amount fell exactly halfway between two displayed values in 2 of 512, on one seed. Now `draw_amount_tied_to` makes a quarter of the second amounts equal to the first at a different scale (13 to 20 equal pairs per seed, 7 to 15 of them in two different currencies), and `law: format rounds an exact half away from zero` draws only halves and builds its expected text without calling any rounding function. The same two changes are in `laws/`.

Every `ensures` and `requires` was broken on purpose and trapped. Four of them can only fail if their own function body is edited, so they document more than they guard: `Rate.new` (restates the guard two lines above it), `Currency.step` (a `Precision` cannot give a non-positive step), `Code.to_str` (no `Code` can be built empty) and `grouped` (its caller always passes a digit). The ones that catch a wrong-operand slip elsewhere are `Money.neg`, `abs`, `add`, `sub` (left operand's currency), `exchange_on` (target currency) and `Currency.popular` (at most `count`).
