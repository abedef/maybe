# Money: behaviour a port must reproduce

## Value
- Arbitrary-precision decimal amount (Ruby `BigDecimal`) plus a Currency. The stored amount is never binary floating point; only `to_f` and `Currency#step` return floats.
- Construction parses the input's decimal text, so `1000.899` is exactly 1000.899. Default currency: USD.
- Currency lookup is case-insensitive by ISO code; unknown codes fail (`UnknownCurrencyError`).
- Constructing from a Money copies amount and currency, ignoring the currency argument.

## Rounding
- None in construction, `+`, `-`, `*` or exchange (10 USD at 151.237 is 1512.37 JPY).
- Division is the exception: a non-terminating quotient (`Money(1000) / 3`) is cut at `BigDecimal`'s working precision, which depends on the library version. No test pins the digits.
- Only `format` rounds: to the currency's `default_precision` (USD 2, JPY 0), half up.

## Arithmetic
- `Money ± Money`, `Money ± number`: Money in the LEFT operand's currency. No currency check, no conversion: USD 1000 + EUR 500 = USD 1500.
- `Money * number`: Money. `Money * Money`: type error.
- `Money / number`: Money. `Money / Money`: bare decimal ratio. `number / Money`: type error.
- `number + Money`, `number * Money` equal the swapped forms. `number - Money` evaluates `Money - number` (1000 − Money(300) = Money(−700)).

## Comparison and equality
- Compare amounts; on a tie compare ISO codes as strings. Equality therefore needs same amount and currency, but currency mismatch never raises and ordering ignores currency unless amounts tie.
- The only non-Money operand allowed is a zero that satisfies `other.eql?(0)`: integer 0 or a `BigDecimal` zero (compared by amount). Anything else is a type error, including for `==`; float `0.0` and nil raise too.
- Reversed, `0 == Money` works (the fallback-rate-0 test relies on it) but `0 < Money` is a type error.

## Formatting
Options come from the currency, then locale overrides, then the caller's own options (`format(precision: 0)`):
- Unit: the symbol; a `$` symbol on a non-USD currency becomes the first two ISO letters plus `$` (`CA$`).
- EUR with `nl`/`pt`: delimiter `.`, separator `,`, format `%u %n`. EUR with `en`/`en_IE`: delimiter `,`, separator `.`. Otherwise the currency's own `delimiter`, `separator`, `default_format`.
- The override matches the symbol `en_IE` (underscore). The app's locale is `en-IE` (hyphen), which does not match: EUR there formats as `€1.000,12`.
- `%u` is the unit; `%n` the rounded number, delimiter every three integer digits, fraction padded to the precision.
- Negative: `-` before the whole format (`-$1,000.00`, `-€ 1.000,12`), unless the amount rounds to zero (`-0.004` USD is `$0.00`; untested).

## Exchange
`exchange_to(currency, date = today, fallback_rate = none)`:
- Same ISO code: return the value unchanged without consulting the store.
- Otherwise ask the store for the rate (from, to, date); use it, else the fallback. Only a missing rate falls through: 0 is used, whether stored or fallback. Result: `amount * rate` in the target currency, unrounded.
- Neither available: `ConversionError` carrying from, to, date.

## Monetizable
`<field>_money` is nil when the field or the record's currency is nil, else `Money(value, currency)`.

## Not exported
Nothing: all 22 tests in the two files are represented (47 cases). 17 more cases have `"origin": "implementation"`: no Ruby test, every expected value derived.

## Not pinned by the tests
- Cross-currency arithmetic and ordering; the `number - Money` sign.
- Negative formatting, half-up rounding, non-USD/EUR formatting, locales beyond `en`/`nl`, unknown locales, negatives that round to zero.
- Division by zero; division precision; non-numeric operands; invalid construction input.
- Comparison with `0.0` or decimal zero.
- `ConversionError` message; `as_json`; `to_f`.
- Store called with the given date; store rate preferred over fallback.
- Result scale (`1200` vs `1200.0`): compare numerically.
- `step` at precision 0; Currency ordering; `popular`/`as_options`.
