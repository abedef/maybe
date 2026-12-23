# Period, Trend and Series

Behaviour of `app/models/period.rb`, `trend.rb` and `series.rb`, confirmed by running them (Ruby 3.4.13, Rails 7.2.2.1) through `tools/oracle/series.rb`. Cases are in `fixtures/series.json`.

## Period

A range of calendar days, both ends included. Ruby's `Date` is Julian before October 15, 1582 and Gregorian after; a port may be Gregorian throughout.

| Key | Starts | Short | Label | Comparison label |
|---|---|---|---|---|
| `last_day` | yesterday | 1D | Last Day | vs. yesterday |
| `current_week` | the Monday on or before today | WTD | Current Week | vs. start of week |
| `last_7_days` | today - 7 days | 7D | Last 7 Days | vs. last week |
| `current_month` | the 1st of this month | MTD | Current Month | vs. start of month |
| `last_30_days` | today - 30 days | 30D | Last 30 Days | vs. last month |
| `last_90_days` | today - 90 days | 90D | Last 90 Days | vs. last quarter |
| `current_year` | January 1 | YTD | Current Year | vs. start of year |
| `last_365_days` | today - 365 days | 365D | Last 365 Days | vs. 1 year ago |
| `last_5_years` | the same date five years back; February 29 becomes 28 | 5Y | Last 5 Years | vs. 5 years ago |

- Every named period ends today. There is no `year_to_date` key; that range is `current_year`.
- The table order is the order of `all` and `as_options` (pairs of short label and key).
- An unknown key raises `InvalidKeyError`, "Invalid period key: KEY". Keys match exactly.
- A custom period has no key. Its labels are "Custom Period" and "Custom"; its comparison label is `Dec 08, 2026 to Dec 23, 2026`.
- A custom period needs both dates, and the start may not be after the end (the same day is allowed). The message is "Validation failed: " and the problems joined by ", ", in this order: "Start date can't be blank", "End date can't be blank", "Key can't be blank" (whenever a date is missing), "Start date must be before end date".
- `days` = end - start + 1. So `last_7_days` has 8 days and `last_365_days` has 366.
- `interval` is "1 week" for more than 366 days, else "1 day".
- `within?`: both ends lie inside the other period.
- Periods order by start, then end. Equality looks only at the dates, so a custom and a named period can be equal.

## Trend

A current value, a previous value (nil counts as the number 0) and a favorable direction ("up" unless it is exactly the text "down"). Values are Money, BigDecimal or Integer.

- Direction: up, down or flat, by comparing current with previous. Money compares by amount, then by currency code; nothing is converted.
- Icon: `arrow-up`, `arrow-down`, `minus`.
- Color: `var(--color-success)` when the direction is the favorable one, `var(--color-destructive)` when it is the other, `var(--color-gray)` when flat.
- Value: current - previous, exact, in the current value's currency.
- Percent: 0.0 if both are zero; +Infinity if only previous is zero; otherwise `(change.to_f / previous.to_f * 100).round(1)` in double arithmetic. `Float#round(1)` on x:
  - zero (either sign) and anything of size 2^63 or more is returned as it is;
  - a size under 2^-8 gives 0.0;
  - otherwise t = round-half-away(x * 10), plus one if (t + 0.5) / 10 <= x, divided by 10. The sign is kept, so -0.04 gives -0.0.
- Percent text: the percent rounded once more, as `Float#to_s`, and `%`; `＋∞` (U+FF0B, U+221E) when infinite. `Float#to_s` is the shortest round-trip decimal, in the form `1.0e+16` when the value has no fraction and is at least 10^15.
- JSON members, in order: `value`, `percent` (null when infinite), `percent_formatted`, `current`, `previous` (the number `0` when nil, even beside Money), `color`, `icon`.
- Money in JSON is `{"amount":"100.0","currency":"USD","formatted":"$100.00"}`; a BigDecimal is the string `"100.0"`; an Integer is a number.

## Series

Start date, end date, interval text, favorable direction, and values: date, long date (`December 23, 2026`), value, trend.

- `from_raw_values` takes at least two date/value pairs, else `ArgumentError` "Must be an array of at least 2 values". It sorts by date, sets start and end from the first and last, and gives each value a trend against the one before it (the first against nil). It fills no gaps. Those trends and the series itself are always favorable "up".
- `new` checks nothing and keeps the order given.
- The overall trend compares the last value with the first, using the series' favorable direction. On an empty series it raises "Validation failed: Current can't be blank", and so does `to_json`.
- JSON members, in order: `start_date`, `end_date`, `interval`, `trend`, `values`; each value has `date`, `date_formatted`, `value`, `trend`. Dates are `YYYY-MM-DD`.

## Database, clock, network and ambient state

- Clock: `Date.current`, `N.days.ago` and `5.years.ago`, read separately for the start and the end and again for each key in `all`. All use `Time.zone`, which controllers set to the family's time zone. Becomes the `balance.Calendar` service.
- Locale: `I18n.locale`, which controllers set to the family's, decides `date_formatted` and `formatted`. The comparison label uses `strftime` and is always English.
- Currency table: `config/currencies.yml`, for `formatted`. Becomes `money.Currencies`.
- Database and network: none. Which values a chart plots is the job of `Balance::ChartSeriesBuilder`, a separate piece.

## Left undefined by Ruby

- Order of values that share a date: `sort_by` promises none. On the reference container the input order was kept in every case tried.
- A named period built with `new` and no dates is valid, but `days`, `interval` and comparison then raise `NoMethodError`.
- `new` accepts a known key with any dates, and an unknown key with dates (it behaves as custom and keeps the text). No Rails code does either.
- A period whose dates are read on either side of midnight can be a day longer than its name says.
- The digits of `percent` in JSON come from the json gem and differ from `Float#to_s` (`1e+8` for 100000000.0). The number is the same.
- Trends across currencies: 100 USD from 100 EUR is "up" with a change of 0 and 0.0%.
