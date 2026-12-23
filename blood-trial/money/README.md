# money

A Blood port of the Ruby `Money` value type from `lib/money.rb`: exact decimal amounts in a currency, with arithmetic, comparison, display formatting and currency exchange. Amounts are `decimal.Decimal` throughout; there is no floating point anywhere in the package.

## Files

| File | Contents |
|---|---|
| `currency.blood` | `Currency`, `CurrencyTable` (loaded from JSON), `UnknownCurrency`, `InvalidTable` |
| `money.blood` | `Money`, typed arithmetic, strict variants, exchange, `InvalidAmount`, `CurrencyMismatch`, `ConversionError` |
| `format.blood` | `FormatOptions`, `Money.format`, `Money.format_with`, `Money.format_options` |
| `operand.blood` | `Operand`: Ruby's run-time operator dispatch (Money or number on either side), `TypeMismatch` |
| `fixture_tests.blood` | Runs all 64 cases of `../fixtures/money.json` |
| `money_tests.blood` | Tests for behaviour the fixtures do not pin (22 tests; see "What the fixtures do not pin") |

## Running the tests

From this folder:

```
blood check
blood lint
blood test
```

`blood test` should end with a line containing `picked=41`, `passed=41` and `failed=0` (for example `ok listed=0 picked=41 executed=40 passed=41 failed=0 skipped=0 refused=0 cached=1`; `executed` drops when a test that reads no files is served from the cache). The tests read `../fixtures/money.json`, `../fixtures/currencies_full.json` and `../fixtures/currencies.json` relative to this folder.

`fixture: every case is executed or explicitly skipped` asserts that exactly 64 cases ran minus the entries of `skip_list()` in `fixture_tests.blood`, which is empty. The 18 `fixture: <operation>` tests each assert their group's case count.

## Currency data

`CurrencyTable.from_json(text)` and `CurrencyTable.load(path)` read `{ "currencies": { "<code>": { ...fields } } }`. The member name is the lookup key, with letter case ignored.

`../fixtures/currencies_full.json` is the full 179-entry table. It was generated from `config/currencies.yml` with Ruby's own YAML loader, so it holds exactly what the Ruby class reads:

```
ruby -ryaml -rjson -e 'd = YAML.safe_load(File.read("config/currencies.yml"), aliases: true); File.write("blood-trial/fixtures/currencies_full.json", JSON.pretty_generate({ "currencies" => d }))'
```

(the checked-in file also carries `source`, `note` and `full_table_count` members).

## Public API

```
money.DEFAULT_CURRENCY                      "USD"
money.DEFAULT_LOCALE                        "en"
money.DIVISION_ROUNDING                     decimal.Rounding.HalfAwayFromZero

CurrencyTable.from_json(text)               -> CurrencyTable   fails { InvalidTable }
CurrencyTable.load(path)                    -> CurrencyTable   needs { std.sys.Fs } fails { std.sys.IoError, std.Malformed, InvalidTable }
table.find(code)                            -> Currency        fails { UnknownCurrency }
table.default_currency()                    -> Currency        fails { UnknownCurrency }
table.contains(code) / table.len()
table.as_options()                          -> Vec<Currency>   by priority, then name
table.popular(count)                        -> Vec<Currency>   lowest priority numbers first

Currency { iso_code, name, symbol, priority, iso_numeric, html_code, minor_unit,
           minor_unit_conversion, smallest_denomination, separator, delimiter,
           default_format, default_precision }
currency.step()                             -> Decimal         fails { decimal.InvalidScale }
currency.unit()                             -> str             "$", "CA$", "€"
==, <, > on Currency                        by ISO code

Money { amount: Decimal, currency: Currency }
Money.new(amount, move currency)            -> Money
Money.of(table, amount, code: Option<str>)  -> Money           fails { UnknownCurrency }
Money.parse(table, text, code: Option<str>) -> Money           fails { InvalidAmount, UnknownCurrency }
Money.from_optional(table, amount, code)    -> Option<Money>   fails { UnknownCurrency }
==, <, <=, >, >= on Money                   amount, then ISO code on a tie
m.is_zero() / m.is_negative() / m.is_positive()
m.neg() / m.abs()
a.add(b) / a.sub(b)                         -> Money           left currency, no check
a.add_scalar(n) / a.sub_scalar(n) / a.mul(n)
a.div(n)                                    -> Money           fails { std.DivByZero, std.Overflow }
a.div_rounded(n, scale, rounding)           -> Money
a.ratio(b)                                  -> Decimal
a.add_strict(b) / a.sub_strict(b) / a.ratio_strict(b) / a.cmp_strict(b)
                                            fail CurrencyMismatch on two different currencies
m.needs_rate(to)                            -> bool
m.exchange_to(to, date, store_rate, fallback_rate)
                                            -> Money           fails { ConversionError, std.Overflow }

m.format(locale)                            -> str             fails { decimal.InvalidScale, std.Overflow }
m.format_options(locale)                    -> FormatOptions { unit, precision, delimiter, separator, format }
m.format_with(options)                      -> str

Operand.Amount(Money) | Operand.Scalar(Decimal)
left.add(right) / left.sub(right)           -> Operand
left.mul(right) / left.div(right)           -> Operand         fails { TypeMismatch, ... }
left.equals(right)                          -> bool            fails { TypeMismatch }
left.cmp(right)                             -> Ordering        fails { TypeMismatch }
```

`code: .None` means `DEFAULT_CURRENCY`. Every failure is a struct: `UnknownCurrency { code }`, `InvalidTable { reason }`, `InvalidAmount { text }`, `CurrencyMismatch { left, right }`, `ConversionError { from, to, date }`, `TypeMismatch { operation, reason }`, plus `std.Overflow`, `std.DivByZero` and `decimal.InvalidScale` from the decimal package.

Example:

```blood
let table = money.CurrencyTable.load("currencies_full.json")?
let price = money.Money.parse(table, "1000.899", .None)?
price.format("en")?                                   // "$1,000.90"
let yen = price.exchange_to(table.find("jpy")?, "2025-01-15", rate_from_store, .None)?
let whole = money.FormatOptions { precision: 0, ..price.format_options("en") }
price.format_with(whole)?                             // "$1,001"
```

### Two layers

Ruby decides at run time what `a + b` means. This port splits that in two:

- The `Money` methods are the typed API. `mul` and `div` take a number, `ratio` takes Money, so "Money times Money" and "number divided by Money" cannot be written.
- `Operand` reproduces Ruby's operator dispatch for callers whose operand kinds are only known at run time, and is what the fixtures exercise. Ruby's `TypeError` is the `TypeMismatch` failure.

### Exchange

`exchange_to` does no lookup. The caller asks its rate store for (from, to, date) and passes the answer as `store_rate`, with `.None` for "no rate found". Use `needs_rate` first to skip the lookup when the currencies match, as Ruby does.

## Differences from the Ruby behaviour

1. **Division precision.** Ruby `Money / n` on a non-terminating quotient keeps about 32 significant digits (`BigDecimal` 4.0.1: `1000 / 3` is `333.33333333333333333333333333333`, 32 digits; `2 / 3` ends in `...667`). `decimal.Decimal` holds a 96-bit mantissa with scale up to 28, so the rule here is: return an exact quotient unchanged, otherwise round half away from zero (`DIVISION_ROUNDING`, the same direction as `BigDecimal`'s default mode) to as many decimal places as fit, at most 28 places and about 28 to 29 significant digits. `1000 / 3` is `333.33333333333333333333333333` (26 places) and `2 / 3` is `0.6666666666666666666666666667` (28 places). The three divide fixtures only use exact quotients (1000 / 2, 1000 / 500, and a type error), so they do not depend on this. `div_rounded` takes an explicit scale and rounding mode.
2. **Bounded amounts, and silent rounding at the limit.** `BigDecimal` is arbitrary precision. Here an amount must fit a 96-bit mantissa (28 to 29 significant digits) with at most 28 decimal places. `Money.parse` fails `InvalidAmount` on text that does not fit exactly. `add`, `sub`, `mul` and `exchange_to` are exact while the exact result fits. When it does not, the decimal package does NOT fail as long as there are decimal places it can drop: it rounds the result half-even to the digits that fit, without any signal. That happens past 28 decimal places (`0.0000000000000000000000000001 * 0.5` is `0`), and also well before 28 places when the result has too many significant digits: `9534454710.69249018 * -4007.3798843851` is `-38208182016209.843366287217088` here and `-38208182016209.843366287217088318` in Ruby, and `0.3333333333333333333333333333 + 10000000000` is `10000000000.333333333333333333`. Only a result whose whole part exceeds the mantissa fails `std.Overflow`. A product is exact whenever the two factors' significant digits add up to 28 or fewer and their decimal places add up to 28 or fewer (an 18-digit amount times a 10-digit rate, say); a caller multiplying longer amounts by longer rates loses the digits beyond about the 28th significant one.
3. **Mixed currencies.** `add`, `sub`, `ratio`, `==` and the ordering operators follow Ruby and the fixtures: no currency check and no conversion (USD 1000 + EUR 500 is USD 1500; USD 999 < EUR 1000). The `*_strict` methods are an addition that fails `CurrencyMismatch`; Ruby has no equivalent.
4. **Type errors.** In the typed API the invalid pairings do not compile. Through `Operand` they fail `TypeMismatch`. Number-with-number pairs, which never reach Ruby's Money, do plain decimal arithmetic.
5. **Comparing with zero.** Ruby allows integer `0` and a `BigDecimal` zero but raises for float `0.0` and `nil`. There are no floats or nil here: any `Decimal` zero is accepted, whatever its scale (`0.00` included). As in Ruby, `0 == money` works, and a number on the left of an ordering comparison is a type error.
6. **`Currency#step`** returns a `Decimal` (`0.01`), not a float.
7. **`exchange_to` date.** `date` is required text and is only reported in `ConversionError`; Ruby defaults it to today and passes it to the store. There is no `store:` on Money.
8. **`ConversionError`** carries `from`, `to` and `date` but no message text.
9. **Locales** are plain strings matched exactly (`"nl"`, `"pt"`, `"en"`, `"en_IE"`); Ruby converts to a symbol. The ambient `I18n.locale` does not exist: the caller passes the locale (`DEFAULT_LOCALE` is `"en"`). Two things Ruby does with the locale are not reproduced:
   - Ruby also hands the locale to ActiveSupport, which reads `number.currency.format` from `config/locales/defaults/<locale>.yml`. Money overrides unit, precision, delimiter, separator and format, but not `strip_insignificant_zeros` or `significant`. Three of the 117 locale files set those, so in Ruby `bs` and `pl` drop trailing zeros (`$1,000`, `$1,234.5`) and `hu` treats the precision as significant digits (`$1,234.50` prints as `$1,200`). This port prints `$1,000.00`, `$1,234.50` in every locale. For all other locales the output was compared with Ruby's for all 179 currencies and matched.
   - Ruby raises `I18n::InvalidLocale` for a locale it has no file for, which includes `en_IE` (the file is `en-IE`), so the `EUR`/`en_IE` override cannot be reached through `format(locale: :en_IE)` there. Here `format("en_IE")` returns `€1,000.12`, and unknown locale names fall back to the currency's own format.
10. **Format options.** Ruby merges a hash of caller options (`format(precision: 0)`) and passes unknown keys on to ActiveSupport. Here the caller builds a `FormatOptions` from `format_options(locale)` and calls `format_with`; only unit, precision, delimiter, separator and format exist. Precision is limited to 28.
11. **Negative amounts that round to zero.** ActiveSupport (7.2) keeps the minus sign when `abs(amount) * 10**precision >= 0.5`, computed on the `BigDecimal`; here the sign is dropped exactly when the half-up rounded value is zero. The two rules are the same rule (`-0.004` USD is `$0.00`, `-0.005` USD is `-$0.01`).
12. **Currency lookup** lower-cases ASCII letters only, and accepts only text (Ruby also accepts a Symbol or a Currency). `CurrencyTable` is an explicit value passed to the constructors; Ruby reads `config/currencies.yml` into a class-level cache.
13. **Currency fields.** `minor_unit`, `iso_numeric`, `html_code` and `smallest_denomination` are `Option`. `smallest_denomination` is `""` for three entries in the YAML (`xpt`, `xts`, `xfu`) and null for nine; both read as `.None`. `default_precision` above 28 is rejected as `InvalidTable` (the table's largest is 8).
14. **`popular`** takes the count as an argument (Ruby fixes it at 12) and its order among equal priorities is not defined, as with Ruby's `sort_by`.
15. **Division by zero** fails `std.DivByZero`. Ruby with `BigDecimal` 4.0.1 returns a Money whose amount is `Infinity` (older versions raise `ZeroDivisionError`).
16. **Amount text.** `Money.parse` takes decimal text (`"1000.899"`, also `"1e3"`, `"+5"`, `".5"`); spaces, `_`, `,`, `Infinity` and `NaN` are `InvalidAmount`. Ruby's constructor takes a number and rejects a String.
17. **Not ported:** `as_json`, `to_f`, `to_s`, the ActiveModel validation of the source object, `Money.default_currency=`, and the `Monetizable` concern (only `Money.from_optional`, its nil rule, exists). Constructing from a Money is `.clone()`.

## What the fixtures do not pin

The 64 fixture cases use whole-number operands for every sum, difference, product and comparison. On their own they cannot tell this library from one that rounds results to cents: deliberately breaking `add`, `sub`, `mul`, `neg`, `abs`, `Money.parse`, `==` or `<` to work at two decimal places leaves all 19 fixture tests passing. The tests in `money_tests.blood` close that gap (`arithmetic keeps every decimal place`, `comparisons and predicates see amounts below the display precision`, `exchange keeps every decimal place of the product`) along with the others found the same way: the division rounding direction on an exact tie, grouping for whole parts of exactly 3, 6 or 9 digits, currencies that share a symbol, a number on the left of a comparison, zero being neither positive nor negative, ordering by ISO code rather than name, and letter case in `contains`. Their expected values were produced by running the Ruby original (`lib/money` with ActiveSupport 7.2.3.1), except the division digits, which are this port's documented rule.
