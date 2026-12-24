# series

A Blood port of the reporting value types behind every chart and summary: `Period` (`app/models/period.rb`), `Trend` (`trend.rb`) and `Series` (`series.rb`). The behaviour is described in [`../spec/series.md`](../spec/series.md).

37 tests pass: all 864 fixture cases are accounted for (18 from Ruby tests, 836 of 846 oracle cases executed, 10 skipped with reasons), 9 property laws and 19 hand-written tests.

## Public API

```
Day                       Copy, Eq, Ord, Hash, Show; days from 1970-01-01, as balance.Calendar counts
  Day.parse(text) fails { std.Malformed } / Day.from_days(n) / Day.from_date(date)
  d.days() / d.date() / d.to_str() / d.format(template)
  d.plus(n) / d.years_before(n) / d.week_start() / d.month_start() / d.year_start()

Key                       LastDay, CurrentWeek, Last7Days, CurrentMonth, Last30Days, Last90Days,
                          CurrentYear, Last365Days, Last5Years
  Key.ALL / Key.parse(text) fails { InvalidKey } / k.names() / k.start(today)

Period                    Copy, Eq, Ord (by dates only)
  Period.of(key)                      needs { balance.Calendar }
  Period.from_key(text)               needs { balance.Calendar } fails { InvalidKey }
  Period.all()                        needs { balance.Calendar }
  Period.ending(key, today)           pure
  Period.custom(start, end)           fails { InvalidPeriod }
  Period.from_optional(start, end)    fails { InvalidPeriod }
  p.key() / p.start() / p.end() / p.days() / p.interval() / p.contains(day) / p.within(other)
  p.label() / p.label_short() / p.comparison_label()
InvalidKey.message() / InvalidPeriod { problems }.message()      Rails' own text
Interval                  Daily, Weekly, Monthly; to_str() is "1 day", "1 week", "1 month"

trait Quantity            implemented for money.Money, decimal.Decimal and i64
Trend<T> { current, previous: Option<T> = .None, favorable: Favorable = .Up }
  t.direction() / t.tone() / t.color() / t.icon()
  t.value() -> T / t.percent() -> Percent           fails { std.Overflow }
  t.to_json() / t.write_json(mut w)   needs { money.Currencies } fails { money.UnknownCurrency, std.Overflow }
Percent                   Finite(f64), Infinite; format() is "12.5%", to_str() is "12.5"
Favorable.from_text(Option<str>)      down for "down", up for anything else

Series<T> { start_date, end_date, interval, favorable = .Up, points: Vec<Point<T>> }
  Series.from_raw(move values: Vec<Observation<T>>, interval)    fails { TooFewValues }
  s.trend()                           fails { EmptySeries }
  s.to_json()                         needs { money.Currencies } fails { EmptySeries, ... }
```

```blood
provide { balance.Calendar.Utc } {
    let period = series.Period.from_key("last_30_days")?
    period.comparison_label()                       // "vs. last month"
}
let t = series.Trend { current: balance_now, previous: .Some(balance_then), favorable: .Down }
t.percent()?.format()                               // "-9.1%"
t.color()                                           // "var(--color-success)": a debt fell
```

## Running

From `blood-trial/`: `blood test series`, `blood lint series`, `blood bench series`. The gate is `bin/dx test` at the repository root. More laws: `blood test series -k law --seeds 64`.

Regenerate the fixture (writes no table; runs in a rolled-back transaction):

```
bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/series.rb
```

The script writes each Ruby test's expectation as the test asserts it and stops if Rails disagrees. Oracle expectations are whatever Rails answered. The random inputs have a fixed seed.

Ruby tests used: `period_test.rb` (9 cases), `trend_test.rb` (7) and the two `onboardings_controller_test.rb` tests that call `Series.from_raw_values`. To run the last file, first build the stylesheet with `bin/dx rails bin/rails tailwindcss:build`. `chart_series_builder_test.rb` also produces a Series, but it tests a SQL query that belongs to another piece, so nothing was transcribed from it.

### Skipped cases

`skip_list()` in `fixture_tests.blood`: seven inputs Ruby accepts at run time and these types cannot express, and three the port answers differently. What it does with those three is pinned by hand-written tests.

| Case | Input |
|---|---|
| `series-period-new-021`, `-022`, `-023` | a named period with no dates, a named period with other dates, a custom period with an unknown key |
| `series-period-new-038` | a range from October 4, 1582 (difference 12) |
| `series-trend-298`, `-310` | money of 28 and 29 whole digits (difference 2) |
| `series-trend-085` | no current value |
| `series-series-from-raw-029`, `-030`, `-031` | an observation with no date, no value, a null value |

## Differences from Ruby

1. **Percent is an enum**, not a float that may be infinite. It is the only floating-point value here. The reference computes it in doubles, and rounding ties depend on that, so it is reproduced bit for bit; amounts never pass through it.
2. **Bounded amounts.** Ruby's numbers are unbounded. Here a difference beyond `i64`, or one whose whole part exceeds a 96-bit decimal, fails `std.Overflow`. So does the JSON of an amount that cannot also hold its currency's display decimals (from about 26 whole digits for USD). A decimal difference that needs more than 28 or 29 digits in all is **rounded without a signal** by the decimal package: 10^28 less 0.0001 is 10^28. Differences of `numeric(19,4)` amounts are exact.
3. **English only.** `date_formatted` and `formatted` ignore the family's locale, which Rails applies.
4. **Time zone.** `balance.Calendar.Utc` gives the UTC date. Rails uses the family's zone. An application needs a `Calendar` layer that knows the zone; nothing here would change.
5. **One clock reading** per period, and one for all of `Period.all`. Ruby reads it several times.
6. **JSON number spelling.** A percentage such as 100000000.0 is written in full where Ruby's json gem writes `1e+8`. The value is the same double. The fixtures have 25 such texts; every other JSON text is identical byte for byte.
7. **Same-date observations keep their order.** Ruby leaves it undefined.
8. **`Interval` is an enum**; Ruby takes any text. `Point` has no `date_formatted` field: it is derived when JSON is written. Ruby's `date_format:` option on Period, which nobody passes, is not ported.
9. **Array methods** on a Ruby Series are `s.points` here.
10. **Not representable:** negative zero amounts, Float amounts, and a trend whose two values have different kinds.
11. **HTML escaping.** Rails writes `<`, `>` and `&` in JSON as `\u003c` and so on. No currency symbol contains them, so no output differs today.
12. **Gregorian throughout.** Ruby's `Date` switches to the Julian calendar before October 15, 1582, so day counts and weekdays differ for earlier dates.
13. **Not ported as functions:** `Period.as_options` (three views use it; it is `label_short()` and the key's `text` for each of `Period.all()`), `date_range` (`start()` and `end()`), and one method per key such as `Period.last_30_days` (`Period.of(.Last30Days)`).

## Ruby behaviour kept on purpose

These look like bugs and are reproduced:

- A fall from zero shows `＋∞` beside a down arrow; the `-∞` branch in `percent_formatted` can never run.
- With a negative previous value the percentage has the wrong sign: -100 to -50 is "up" and `-50.0%`.
- Small falls show `-0.0%`, and so does no change at all from a negative value.
- Two currencies are compared unconverted; equal amounts differ by code, so the trend is "up" by 0.
- `percent_formatted` rounds a second time, which changes values above about 10^14.

## Blood features used

| Feature | Where |
|---|---|
| Services | `balance.Calendar` for today, `money.Currencies` for display text. `Period.ending` is the pure half |
| Generic types over a trait | `Trend<T>`, `Point<T>`, `Series<T>` with `Quantity`; mixing kinds does not compile |
| `priv` fields | a `Period` cannot end before it starts |
| `ensures` / `requires` | period starts never pass today, `week_start` is within 7 days, `days` is at least 1 |
| Typed failures | `InvalidPeriod { problems }` lists enum values; `message()` gives Rails' text |
| Exhaustive tuple `match` | direction and favorable direction to tone |
| `verify.property` in seeded native tests | nine laws, with shrinking. Unlike tape tests they also run under `--guard`, `--asan` and `--release` |
| `@budget(max_heap_allocs: 0)` | comparing two amounts allocates nothing |
| `std.json.Writer` | JSON in one pass |

Not used: the first-party `time` package (it adds IANA zones, needs the `Fs` capability, and `std.time` covers the calendar); `store.Date` (it wraps `pg.Date`, and depending on `store` would pull the PostgreSQL client into a value package); a `verify` model (there are no state transitions).

## Blood problems

1. **Traits cannot use services.** `fn write_json(..) needs { money.Currencies }` in a trait: `old_syntax: trait method `write_json` cannot declare `needs`; traits are strictly pure`. The trait returns a `Figure` enum and a free function writes it.
2. **`std.time.Date` has no `Eq` or `Ord`**, hence `Day`. *Fixed in Blood 0.0.22.*
3. **A `std.Copy` bound does not let a generic value be copied out of a borrow.** `for v in values { points.push(Point { value: v.value, .. }) }` with `T: Quantity + std.Copy`: `view_escapes: ... `points` keeps `v`, a `for` element the loop borrows`. `for v in move values`, or `.clone()`, works.
4. **A string built from a slice counts as a view of it.** `let mantissa = unsigned[..e]` then `mantissa.replace(".", "")`: `view_escapes: ... `mantissa` holds a view of local `unsigned` past its scope`, though `replace` returns an owned `str`. `.to_owned()` is refused too: `no method `.to_owned` on `str``. Rewritten as a byte loop.
5. **Array literals do not become a `Vec` for a generic parameter.** `Series.from_raw([a, b], .Daily)`: `expected `series.Series<std.test.Asserts<T0>>`, found `[series.Observation<i64>; 2]``. The message names unrelated types. Annotate a `let` first.
6. **Struct update on a generic type needs its arguments**: `Trend { favorable: .Down, ..a }` is refused with `type_argument`; `Trend<decimal.Decimal> { .. }` works.
7. **Refinement proofs follow locals only.** `if bytes[i] <= '9' { push_ascii(mut s, bytes[i]) }` is refused; `let c = bytes[i]` first is accepted.
8. **A failed `std.test.fail_msg` or `assert_eq`** prints `"message" != ""`, without the two numbers for `assert_eq` on counts.

## Toolchain

| Command | Result |
|---|---|
| `blood lint series` | `ok: 0 lint findings` |
| `blood lint --dead series` | `2 dead`, the two benchmarks; 83 definitions only tests use, as no application calls this package yet |
| `blood map --smells series` | `max_cc=13` (`float_text`); `zero_prod_callers` lists the public API |
| `blood test series --guard`, `--asan`, `--release` | 37 passed each |
| `blood test series -k law --seeds 64` | 9 passed |
| `blood test series --slowest 5` | slowest listed 97 ms, a law (cached tests are not timed) |
| `blood bench series` | one trend 5.1 ns; a 365-point series 0.8 µs |

**Mutation check.** The author tried 47 one-line breaks and a reviewer 100 others. The reviewer's first run let three real ones through: `starts_with("down")` for the favorable direction, a lower limit for Ruby's rounding, and `(10x + 0.5).floor()` for `round()`. Oracle cases now catch all three. Two breaks still pass because they change nothing: `last > 1` for `last > 2` in `float_text`, and `>` for `>=` at `LARGEST_ROUNDED` (2^63 rounds to itself).
