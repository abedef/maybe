# Generates blood-trial/fixtures/series.json by running the real Period, Trend and Series.
#
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/series.rb
#
# Two layers. `origin: "test"` cases are transcribed from the Ruby tests: the expectation is
# written here as the test asserts it, and this script stops if Rails disagrees. `origin:
# "oracle"` cases state only an input; everything expected is whatever the Ruby code answered.
# Nothing here reads or writes a table; the whole run is still inside a rolled-back transaction.
require "json"
require "active_support/testing/time_helpers"

class SeriesOracle
  include ActiveSupport::Testing::TimeHelpers

  OUT = Rails.root.join("blood-trial/fixtures/series.json")
  TODAY = Date.new(2026, 12, 23) # what the transcribed tests call Date.current

  GROUPS = %w[period_from_key period_all period_new period_compare trend percent_sweep series_from_raw series_new].freeze

  def initialize
    @cases = GROUPS.index_with { [] }
    @random = Random.new(20_261_223)
  end

  def run
    period_cases
    trend_cases
    series_cases
    test_cases
    edge_cases # last, so that the ids above stay as they are
    write
  end

  private
    # --- recording -------------------------------------------------------------

    def oracle(group, name, input, source: nil)
      record(group, name, source || default_source(group), "oracle", input, answer(group, input))
    end

    # `expected` holds only what the Ruby test asserts. Fails unless Rails agrees with it.
    def transcribed(group, name, source, input, expected)
      actual = answer(group, input)
      expected.each do |key, want|
        ok = case key
        when "message_includes" then want.all? { |part| actual.fetch("message").include?(part) }
        when "json_keys" then json_has_keys?(JSON.parse(actual.fetch("json")), want)
        else actual.fetch(key) == want
        end
        raise "#{source}: #{key} is #{actual[key].inspect}, the test says #{want.inspect}" unless ok
      end
      record(group, name, source, "test", input, expected)
    end

    def json_has_keys?(json, want)
      want["root"].all? { |k| json.key?(k) } &&
        want["trend"].all? { |k| json["trend"].key?(k) } &&
        json["values"].any? && json["values"].all? { |v| want["value"].all? { |k| v.key?(k) } }
    end

    def record(group, name, source, origin, input, expected)
      list = @cases.fetch(group)
      id = format("series-%s-%03d", group.tr("_", "-"), list.size + 1)
      list << { id: id, name: name, source: source, origin: origin, input: input, expected: expected }
    end

    def default_source(group)
      file = group.start_with?("period") ? "period" : (group.start_with?("series") ? "series" : "trend")
      "app/models/#{file}.rb"
    end

    # --- running the Ruby code ---------------------------------------------------

    def answer(group, input)
      send("answer_#{group}", input)
    rescue ActiveModel::ValidationError, ArgumentError, Period::InvalidKeyError => e
      { "error" => e.class.name, "message" => e.message }
    end

    def answer_period_from_key(input)
      at(input["today"]) { describe_period(Period.from_key(input["key"])) }
    end

    def answer_period_all(input)
      at(input["today"]) do
        { "keys" => Period.all.map(&:key), "options" => Period.as_options, "days" => Period.all.map(&:days) }
      end
    end

    def answer_period_new(input)
      args = { start_date: date(input["start_date"]), end_date: date(input["end_date"]) }
      args[:key] = input["key"] if input.key?("key")
      describe_period(Period.new(**args))
    end

    def answer_period_compare(input)
      left, right = %w[left right].map { |s| Period.custom(start_date: date(input[s][0]), end_date: date(input[s][1])) }
      { "cmp" => left <=> right, "equal" => left == right, "within" => left.within?(right) }
    end

    def answer_trend(input)
      describe_trend(build_trend(input))
    end

    def answer_percent_sweep(input)
      previous, first, step = %w[previous first step].map { |k| BigDecimal(input[k]) }
      percents = (0...input["count"]).map { |i| Trend.new(current: first + step * i, previous: previous).percent.to_s }
      { "percents" => percents }
    end

    def answer_series_from_raw(input)
      raw = input["points"].map do |point|
        value = {}
        value[:date] = date(point["date"]) if point.key?("date")
        value[:value] = quantity(input["kind"], point["value"]) if point.key?("value")
        value
      end
      describe_series(Series.from_raw_values(raw, interval: input["interval"]))
    end

    def answer_series_new(input)
      values = input["points"].map do |point|
        Series::Value.new(
          date: date(point["date"]),
          date_formatted: I18n.l(date(point["date"]), format: :long),
          value: quantity(input["kind"], point["value"]),
          trend: build_trend("kind" => input["kind"], "current" => point["value"], "previous" => point["previous"],
                             "favorable_direction" => input["favorable_direction"])
        )
      end
      describe_series(
        Series.new(
          start_date: date(input["start_date"]), end_date: date(input["end_date"]), interval: input["interval"],
          values: values, favorable_direction: input["favorable_direction"]
        )
      )
    end

    def build_trend(input)
      Trend.new(
        current: quantity(input["kind"], input["current"]),
        previous: quantity(input["kind"], input["previous"]),
        favorable_direction: input["favorable_direction"]
      )
    end

    def describe_period(period)
      {
        "key" => period.key, "start_date" => period.start_date&.iso8601, "end_date" => period.end_date&.iso8601,
        "days" => (period.days if period.start_date), "interval" => (period.interval if period.start_date),
        "label" => period.label, "label_short" => period.label_short, "comparison_label" => period.comparison_label
      }
    end

    def describe_trend(trend)
      {
        "direction" => trend.direction.to_s, "favorable_direction" => trend.favorable_direction.to_s,
        "value" => plain(trend.value), "percent" => trend.percent.to_s, "percent_formatted" => trend.percent_formatted,
        "color" => trend.color, "icon" => trend.icon, "json" => trend.to_json
      }
    end

    def describe_series(series)
      {
        "start_date" => series.start_date.iso8601, "end_date" => series.end_date.iso8601,
        "interval" => series.interval, "size" => series.size, "json" => series.to_json
      }
    end

    # An operand of the fixture as the Ruby value: "12" is an Integer, a BigDecimal or a Money.
    def quantity(kind, value)
      return nil if value.nil?
      case kind
      when "integer" then Integer(value)
      when "decimal" then BigDecimal(value)
      when "money" then Money.new(BigDecimal(value[0]), value[1])
      else raise "unknown kind #{kind}"
      end
    end

    def plain(value)
      value.is_a?(Money) ? [ value.amount.to_s, value.currency.iso_code ] : value.to_s
    end

    def date(text) = text && Date.iso8601(text)

    def at(day, &block) = travel_to(Time.utc(*day.split("-").map(&:to_i), 12), &block)

    # --- inputs --------------------------------------------------------------------

    def period_cases
      days = {
        "an ordinary day" => "2026-12-23", "New Year's Day" => "2026-01-01", "New Year's Eve" => "2026-12-31",
        "a leap day" => "2024-02-29", "the day after a leap day" => "2024-03-01", "the day before a leap day" => "2024-02-28",
        "February 28 five years after a leap year" => "2025-02-28", "a year after a leap day" => "2025-03-01",
        "a Monday" => "2026-06-01", "a Tuesday" => "2026-06-02", "a Saturday" => "2026-06-06", "a Sunday" => "2026-06-07",
        "a Sunday that starts a month" => "2026-03-01", "a week that spans two years" => "2027-01-01",
        "the end of a leap year" => "2024-12-31", "the last day of a 30-day month" => "2025-04-30",
        "the last day of a 31-day month" => "2025-05-31", "the century leap day" => "2000-02-29",
        "the century that is not a leap year" => "1900-03-01", "the epoch" => "1970-01-01",
        "five years after a century leap day" => "2005-02-28", "the year 2100" => "2100-03-01"
      }
      days.each do |name, today|
        Period::PERIODS.each_key { |key| oracle("period_from_key", "#{key} on #{name}", { "today" => today, "key" => key }) }
        oracle("period_all", "every period on #{name}", { "today" => today })
      end
      [ "", "LAST_30_DAYS", " last_day", "last_30_days ", "year_to_date", "custom", "7D" ].each do |key|
        oracle("period_from_key", "unknown key #{key.inspect}", { "today" => TODAY.iso8601, "key" => key })
      end

      {
        "one day" => %w[2026-12-23 2026-12-23], "two days" => %w[2026-12-22 2026-12-23],
        "366 days is still daily" => %w[2025-01-01 2026-01-01], "367 days is weekly" => %w[2025-01-01 2026-01-02],
        "a whole leap year is daily" => %w[2024-01-01 2024-12-31], "a leap year and a day is weekly" => %w[2024-01-01 2025-01-01],
        "ten years" => %w[2016-03-05 2026-03-05], "single-digit days are zero padded" => %w[2026-01-02 2026-09-09],
        "every other month name" => %w[2026-02-10 2026-04-11], "more month names" => %w[2026-05-10 2026-06-11],
        "still more month names" => %w[2026-07-10 2026-08-11], "the last month names" => %w[2026-10-10 2026-11-11],
        "before the epoch" => %w[1969-12-31 1970-01-01], "a three-digit year" => %w[0999-01-02 1000-01-01],
        "the same range as last_30_days is still custom" => %w[2026-11-23 2026-12-23]
      }.each { |name, (from, to)| oracle("period_new", name, { "start_date" => from, "end_date" => to }) }
      oracle("period_new", "reversed by one day", { "start_date" => "2026-12-23", "end_date" => "2026-12-22" })
      oracle("period_new", "reversed across a year", { "start_date" => "2026-01-01", "end_date" => "2025-12-31" })
      oracle("period_new", "no dates", { "start_date" => nil, "end_date" => nil })
      oracle("period_new", "no start date", { "start_date" => nil, "end_date" => "2026-12-23" })
      oracle("period_new", "no end date", { "start_date" => "2026-12-23", "end_date" => nil })
      oracle("period_new", "a known key and no dates", { "start_date" => nil, "end_date" => nil, "key" => "last_day" })
      oracle("period_new", "a known key with other dates", { "start_date" => "2020-01-01", "end_date" => "2020-01-02", "key" => "last_day" })
      oracle("period_new", "an unknown key with dates", { "start_date" => "2020-01-01", "end_date" => "2020-01-02", "key" => "mine" })

      ranges = [ %w[2026-01-10 2026-01-20], %w[2026-01-10 2026-01-21], %w[2026-01-11 2026-01-20], %w[2026-01-11 2026-01-15], %w[2025-12-31 2026-02-01] ]
      ranges.product(ranges).each do |left, right|
        oracle("period_compare", "#{left.join('..')} with #{right.join('..')}", { "left" => left, "right" => right })
      end
    end

    def trend(name, kind, current, previous, favorable = nil)
      oracle("trend", name, { "kind" => kind, "current" => current, "previous" => previous, "favorable_direction" => favorable })
    end

    def trend_cases
      pairs = {
        "rises" => %w[150 100], "falls" => %w[100 150], "is unchanged" => %w[100 100], "falls to zero" => %w[0 100],
        "rises from zero" => %w[100 0], "falls from zero" => %w[-100 0], "is zero twice" => %w[0 0],
        "rises between negatives" => %w[-50 -100], "falls between negatives" => %w[-100 -50],
        "crosses zero upwards" => %w[50 -100], "crosses zero downwards" => %w[-50 100],
        "rises to zero" => %w[0 -100], "is negative and unchanged" => %w[-7 -7], "rises from one" => %w[1000001 1]
      }
      pairs.each do |name, (current, previous)|
        [ nil, "up", "down" ].each do |favorable|
          trend("integer #{name}, favorable #{favorable.inspect}", "integer", current, previous, favorable)
        end
        trend("decimal #{name}", "decimal", current, previous, "down")
        trend("money #{name}", "money", [ current, "USD" ], [ previous, "USD" ], "up")
      end
      [ "", "sideways", "UP", "Down", "flat" ].each { |f| trend("unknown favorable direction #{f.inspect}", "integer", "1", "2", f) }
      %w[100 0 -100].each do |current|
        trend("integer #{current} with no previous value", "integer", current, nil)
        trend("decimal #{current} with no previous value", "decimal", current, nil)
        trend("money #{current} with no previous value", "money", [ current, "EUR" ], nil)
      end
      trend("no current value", "integer", nil, "1")

      # Fractions, and the smallest steps of numeric(19,4).
      [ %w[0.0001 0.0002], %w[0.1 0.3], %w[0.3 0.1], %w[1234.5678 1234.5677], %w[999999999999999.9999 0.0001],
        %w[-999999999999999.9999 0.0001], %w[999999999999999.9999 999999999999999.9998], %w[1.005 1], %w[10.00 10], %w[33.3333 100] ].each do |current, previous|
        trend("decimal #{current} from #{previous}", "decimal", current, previous)
        trend("money #{current} from #{previous}", "money", [ current, "USD" ], [ previous, "USD" ])
      end

      # Percentages on both sides of every rounding edge: halves, results that round to zero
      # (Ruby answers -0.0 for some and 0.0 for others) and results past a double's integers.
      [ %w[2001 2000], %w[1999 2000], %w[2003 2000], %w[1997 2000], %w[2005 2000], %w[1995 2000], %w[100001 100000], %w[99999 100000],
        %w[99997 100000], %w[99996 100000], %w[99995 100000], %w[99950 100000], %w[99949 100000], %w[2561 2560], %w[25599 25600], %w[25601 25600], %w[1048575 1048576],
        %w[100000000 1], %w[1000001 1], %w[10000001 1], %w[100000000001 1], %w[100000000000001 1], %w[99999999999999 1], %w[1000000000000000001 7],
        %w[9000000000000000 7], %w[-9000000000000000 7], %w[922337203685477580 10], %w[4611686018427387904 5] ].each do |current, previous|
        trend("integer percent of #{current} from #{previous}", "integer", current, previous)
      end

      # Doubles so large that rounding to a tenth a second time (percent_formatted) moves them
      # again, and ones past 2^63, which Ruby does not round at all.
      [ %w[3612119955066646 533], %w[724413530910806 98], %w[7775176761204483 715] ].each do |current, previous|
        trend("percent of #{current} from #{previous} is rounded twice", "integer", current, previous)
      end
      [ %w[244874359933340 0.0015], %w[988278661123596 0.0028], %w[789577861967653 0.0006] ].each do |current, previous|
        trend("percent of #{current} from #{previous} is not rounded", "decimal", current, previous)
      end

      # Currencies: nothing is converted, and a tie on the amount is broken by the code.
      [ [ %w[100 USD], %w[100 EUR] ], [ %w[100 EUR], %w[100 USD] ], [ %w[0 USD], %w[0 EUR] ], [ %w[0 EUR], %w[0 USD] ],
        [ %w[150 USD], %w[100 EUR] ], [ %w[5 USD], %w[0 JPY] ] ].each do |current, previous|
        trend("money #{current.join(' ')} from #{previous.join(' ')}", "money", current, previous)
      end
      [ %w[EUR 1234567.891 1000000], %w[JPY 1234.5 1000], %w[CAD -1234.5 1000], %w[SEK 1234.5 999.995], %w[BTC 0.12345678 0.1], %w[BHD 1.2345 1.5] ].each do |code, current, previous|
        trend("money formatted in #{code}", "money", [ current, code ], [ previous, code ])
      end

      120.times do |i|
        current, previous = random_amount, random_amount
        kind = %w[integer decimal money][i % 3]
        current, previous = [ current, previous ].map { |v| v.to_i.to_s } if kind == "integer"
        code = %w[USD EUR JPY GBP CAD CHF][@random.rand(6)]
        current, previous = [ current, code ], [ previous, code ] if kind == "money"
        trend("random #{kind} #{i + 1}", kind, current, previous, [ nil, "up", "down" ][@random.rand(3)])
      end

      sweep("every twentieth of a percent", "2000", "1900", "1", 200)
      sweep("every twentieth of a percent of a negative", "-2000", "-2100", "1", 200)
      sweep("eighths of a percent", "800", "700", "1", 200)
      sweep("fortieths of a percent", "4000", "3900", "1", 200)
      sweep("thirds", "3", "-50", "1", 100)
      sweep("sevenths of a cent", "0.07", "0.00", "0.0001", 200)
      sweep("near no change", "100000", "99900", "1", 200)
      sweep("large ratios", "0.0001", "1000000000", "123456789.1234", 200)
      sweep("larger ratios", "0.0003", "900000000000", "7123456789.1234", 200)
      sweep("awkward divisors", "123456.7891", "123000.0001", "7.7777", 200)
    end

    def random_amount
      places = @random.rand(0..4)
      digits = @random.rand(1..12)
      number = BigDecimal(@random.rand(10**digits)) / 10**places
      # Never a negative zero: PostgreSQL has none, so the application never meets one.
      (@random.rand(4).zero? && number.nonzero? ? -number : number).to_s("F")
    end

    def sweep(name, previous, first, step, count)
      oracle("percent_sweep", name, { "previous" => previous, "first" => first, "step" => step, "count" => count })
    end

    def raw(name, kind, points, interval: "1 day")
      points = points.map { |day, value| { "date" => day, "value" => value } }
      oracle("series_from_raw", name, { "kind" => kind, "interval" => interval, "points" => points })
    end

    def series_cases
      raw("no values", "integer", [])
      raw("one value", "integer", [ %w[2026-01-01 1] ])
      raw("two values", "integer", [ %w[2026-01-01 100], %w[2026-01-02 150] ])
      raw("weekly interval", "integer", [ %w[2026-01-01 100], %w[2026-01-08 150] ], interval: "1 week")
      raw("dates out of order", "integer", [ %w[2026-01-03 3], %w[2026-01-01 1], %w[2026-01-04 4], %w[2026-01-02 2] ])
      raw("dates in reverse across a year", "decimal", [ %w[2027-01-01 3.5], %w[2026-12-31 2.25], %w[2026-12-30 1.125] ])
      raw("gaps are not filled", "integer", [ %w[2026-01-01 1], %w[2026-03-01 2], %w[2026-12-01 3] ])
      raw("starts at zero", "integer", [ %w[2026-01-01 0], %w[2026-01-02 10], %w[2026-01-03 0] ])
      raw("all zero", "decimal", [ %w[2026-01-01 0], %w[2026-01-02 0.00] ])
      raw("flat", "money", [ [ "2026-01-01", %w[5.5 USD] ], [ "2026-01-02", %w[5.50 USD] ] ])
      raw("falls overall", "money", [ [ "2026-02-28", %w[200.125 EUR] ], [ "2026-03-01", %w[300 EUR] ], [ "2026-03-02", %w[100.005 EUR] ] ])
      raw("negative values", "money", [ [ "2024-02-28", %w[-200 JPY] ], [ "2024-02-29", %w[-100.5 JPY] ], [ "2024-03-01", %w[50 JPY] ] ])
      raw("mixed currencies", "money", [ [ "2026-01-01", %w[100 USD] ], [ "2026-01-02", %w[100 EUR] ], [ "2026-01-03", %w[100 GBP] ] ])
      raw("two values on one date keep their order", "integer", [ %w[2026-01-01 1], %w[2026-01-01 2] ])
      raw("many values on one date keep their order", "integer", (1..12).map { |i| [ "2026-01-0#{1 + i % 3}", i.to_s ] })
      raw("every month name", "integer", (1..12).map { |m| [ format("2025-%02d-%02d", m, m * 2), (m * m).to_s ] })
      12.times do |i|
        kind = %w[integer decimal money][i % 3]
        code = %w[USD EUR JPY CAD][i % 4]
        days = (0...40).to_a.sample(3 + i, random: @random)
        points = days.map do |d|
          amount = random_amount
          [ (Date.new(2024, 2, 10) + d).iso8601, { "integer" => amount.to_i.to_s, "decimal" => amount, "money" => [ amount, code ] }[kind] ]
        end
        raw("random #{kind} #{i + 1}", kind, points)
      end
      oracle("series_from_raw", "a value with no date member", { "kind" => "integer", "interval" => "1 day", "points" => [ { "value" => "1" }, { "date" => "2026-01-01", "value" => "2" } ] })
      oracle("series_from_raw", "a value with no value member", { "kind" => "integer", "interval" => "1 day", "points" => [ { "date" => "2026-01-01" }, { "date" => "2026-01-02", "value" => "2" } ] })
      oracle("series_from_raw", "a null value", { "kind" => "integer", "interval" => "1 day", "points" => [ { "date" => "2026-01-01", "value" => nil }, { "date" => "2026-01-02", "value" => "2" } ] })

      points = [ [ "2026-01-02", %w[1000 USD], %w[900 USD] ], [ "2026-01-03", %w[1100.55 USD], %w[1000 USD] ], [ "2026-01-04", %w[700 USD], nil ] ]
      %w[up down].each do |favorable|
        [ 0, 1, 2, 3 ].each do |size|
          built("#{size} values, favorable #{favorable}", "money", favorable, points.first(size))
        end
      end
      built("no favorable direction", "money", nil, points)
      built("unknown favorable direction", "money", "sideways", points)
      built("points stay in the order given", "money", "up", points.reverse)
      built("integers", "integer", "down", [ %w[2026-01-02 5 4], %w[2026-01-03 6 5] ], interval: "1 week")
      built("starts at zero", "decimal", "down", [ %w[2026-01-02 0 0], %w[2026-01-03 6.5 0] ])
    end

    def built(name, kind, favorable, points, interval: "1 day")
      points = points.map { |day, value, previous| { "date" => day, "value" => value, "previous" => previous } }
      oracle("series_new", name, {
        "kind" => kind, "start_date" => "2026-01-01", "end_date" => "2026-01-31", "interval" => interval,
        "favorable_direction" => favorable, "points" => points
      })
    end

    # --- the Ruby tests --------------------------------------------------------------

    def test_cases
      today = TODAY.iso8601
      earlier = (TODAY - 15).iso8601
      file = "test/models/period_test.rb"
      transcribed("period_new", "raises validation error when start_date or end_date is missing", "#{file}:4", { "start_date" => nil, "end_date" => nil },
        { "error" => "ActiveModel::ValidationError", "message_includes" => [ "Start date can't be blank", "End date can't be blank" ] })
      transcribed("period_new", "raises validation error when start_date is not before end_date", "#{file}:13", { "start_date" => today, "end_date" => (TODAY - 1).iso8601 },
        { "error" => "ActiveModel::ValidationError", "message_includes" => [ "Start date must be before end date" ] })
      transcribed("period_new", "can create custom period", "#{file}:21", { "start_date" => earlier, "end_date" => today }, { "label" => "Custom Period" })
      known = { "today" => today, "key" => "last_30_days" }
      transcribed("period_from_key", "from_key returns period for valid key", "#{file}:26", known, { "start_date" => "2026-11-23", "end_date" => today })
      transcribed("period_from_key", "from_key with invalid key and no fallback raises error", "#{file}:32", { "today" => today, "key" => "invalid_key" }, { "error" => "Period::InvalidKeyError" })
      transcribed("period_from_key", "label returns correct label for known period", "#{file}:38", known, { "label" => "Last 30 Days" })
      transcribed("period_new", "label returns Custom Period for unknown period", "#{file}:43", { "start_date" => earlier, "end_date" => today }, { "label" => "Custom Period" })
      transcribed("period_from_key", "comparison_label returns correct label for known period", "#{file}:48", known, { "comparison_label" => "vs. last month" })
      transcribed("period_new", "comparison_label returns date range for unknown period", "#{file}:53", { "start_date" => earlier, "end_date" => today }, { "comparison_label" => "Dec 08, 2026 to Dec 23, 2026" })

      file = "test/models/trend_test.rb"
      check = lambda do |name, line, kind, current, previous, expected|
        transcribed("trend", name, "#{file}:#{line}", { "kind" => kind, "current" => current, "previous" => previous, "favorable_direction" => nil }, expected)
      end
      check.("handles money trend", 4, "money", %w[100 USD], %w[50 USD], { "direction" => "up", "value" => %w[50.0 USD], "percent" => "100.0" })
      check.("up", 11, "integer", "100", "50", { "direction" => "up", "color" => "var(--color-success)" })
      check.("down", 17, "integer", "50", "100", { "direction" => "down", "color" => "var(--color-destructive)" })
      check.("flat (trend1)", 23, "integer", "100", "100", { "direction" => "flat", "color" => "var(--color-gray)" })
      check.("flat (trend2)", 23, "integer", "100", nil, { "direction" => "up" })
      check.("infinitely up", 31, "integer", "100", "0", { "direction" => "up" })
      check.("infinitely down", 36, "integer", "0", "100", { "direction" => "down" })

      # The series the onboarding page builds (app/views/onboardings/preferences.html.erb:29).
      file = "test/controllers/onboardings_controller_test.rb"
      values = [ 200, 200, 220, 220, 220, 220, 220, 220, 230, 230, 250, 250, 265, 265, 265 ]
      points = values.each_with_index.map { |v, i| { "date" => (TODAY - 14 + i).iso8601, "value" => v.to_s } }
      preview = { "kind" => "integer", "interval" => "1 day", "points" => points }
      transcribed("series_from_raw", "preferences page renders Series chart data without errors", "#{file}:26", preview, { "size" => 15 })
      transcribed("series_from_raw", "preferences page includes chart with valid JSON data", "#{file}:41", preview, {
        "json_keys" => { "root" => %w[start_date end_date interval trend values], "trend" => %w[value percent current previous], "value" => %w[date value trend] }
      })
    end

    # --- a second set of edges, chosen by a reviewer of the port ------------------------

    def edge_cases
      { "a leap day on a Tuesday" => "2028-02-29", "the end of March" => "2026-03-31", "the end of May" => "2026-05-31",
        "the day after a February without a leap day" => "2023-03-01", "a Monday that is a leap year's last but one day" => "2024-12-30",
        "a Sunday that ends a year" => "2023-12-31", "a Monday that starts a year" => "2024-01-01", "February 28 of a leap year" => "2028-02-28",
        "the first leap day after 1900" => "1904-02-29", "the last day of year 9999" => "9999-12-31" }.each do |name, today|
        Period::PERIODS.each_key { |key| oracle("period_from_key", "#{key} on #{name}", { "today" => today, "key" => key }) }
        oracle("period_all", "every period on #{name}", { "today" => today })
      end
      [ "Last_Day", "last_day\n", "last-30-days", "last_30_day", "last_30_days_", "\u00e9", "last_day\u0000" ].each do |key|
        oracle("period_from_key", "unknown key #{key.inspect}", { "today" => TODAY.iso8601, "key" => key })
      end

      { "366 days over a leap day" => %w[2023-03-01 2024-02-29], "367 days over a leap day" => %w[2023-03-01 2024-03-01],
        "366 days without one" => %w[2025-03-01 2026-03-01], "367 days without one" => %w[2025-03-01 2026-03-02],
        "a leap day alone" => %w[2024-02-29 2024-02-29], "the turn of a year" => %w[2025-12-31 2026-01-01],
        "up to the last day of year 9999" => %w[9999-12-30 9999-12-31], "the first Gregorian year" => %w[1583-01-01 1583-12-31],
        "a century of days" => %w[1900-01-01 1999-12-31] }.each { |name, (from, to)| oracle("period_new", name, { "start_date" => from, "end_date" => to }) }
      oracle("period_new", "a range from before the Gregorian calendar", { "start_date" => "1582-10-04", "end_date" => "1582-10-15" })
      oracle("period_new", "reversed over a leap day", { "start_date" => "2024-03-01", "end_date" => "2024-02-29" })
      [ [ %w[2024-02-29 2024-02-29], %w[2024-02-28 2024-03-01] ], [ %w[2024-02-28 2024-03-01], %w[2024-02-29 2024-02-29] ],
        [ %w[2025-12-31 2025-12-31], %w[2026-01-01 2026-01-01] ], [ %w[2026-01-01 2026-12-31], %w[2026-01-02 2026-01-02] ],
        [ %w[2026-01-02 2026-01-02], %w[2026-01-01 2026-12-31] ] ].each do |left, right|
        oracle("period_compare", "#{left.join('..')} with #{right.join('..')}", { "left" => left, "right" => right })
      end

      # The largest and smallest amounts numeric(19,4) and an exact 28-digit decimal can hold, and
      # digits past the 17 a double keeps, where turning the amount into a double has to round.
      [ %w[999999999999999.9999 -999999999999999.9999], %w[0.0001 999999999999999.9999], %w[-0.0001 999999999999999.9999],
        %w[0.0001 -0.0001], %w[-0.0001 0.0001], %w[9007199254740993 1], %w[9007199254740993 9007199254740992], %w[9007199254740992.5 3],
        %w[123456789012345678.9012 123456789012345678.9011], %w[1234567890123456789012345678 9], %w[0.0000000000000000000000000001 3],
        %w[3 0.0000000000000000000000000001], %w[0.0000000001 0.0000000003], %w[0.00000001 100000000], %w[0.5 0.4998], %w[79228162514264337593543950335 1] ].each do |current, previous|
        trend("decimal #{current} from #{previous}", "decimal", current, previous)
        trend("money #{current} from #{previous}", "money", [ current, "USD" ], [ previous, "USD" ], "down")
      end
      [ %w[9223372036854775807 1], %w[-9223372036854775808 -1], %w[9223372036854775807 9223372036854775806], %w[9007199254740993 9007199254740992],
        %w[-4611686018427387904 4611686018427387903], %w[1 9223372036854775807], %w[-1 -9223372036854775808] ].each do |current, previous|
        trend("integer #{current} from #{previous}", "integer", current, previous)
      end
      # Ties at a twentieth of a percent, from both sides and with both signs of the previous value.
      [ %w[2001 2000], %w[1999 2000], %w[401 400], %w[399 400], %w[403 400], %w[200.1 200], %w[199.9 200], %w[1000.5 1000], %w[2.001 2], %w[8005 8000], %w[7995 8000] ].each do |current, previous|
        [ [ current, previous ], [ "-#{current}", "-#{previous}" ], [ "-#{current}", previous ] ].each do |c, p|
          trend("tie: decimal #{c} from #{p}", "decimal", c, p, "down")
        end
      end

      # Ties and signs in the display text, and each way a currency writes its symbol.
      [ %w[-0.004 USD], %w[-0.005 USD], %w[0.005 USD], %w[0.015 USD], %w[-0.5 JPY], %w[-0.4 JPY], %w[1.5 JPY], %w[2.5 JPY], %w[1.0005 KWD], %w[-1234567.8905 BHD],
        %w[1234.5 AUD], %w[-1234.5 MXN], %w[1234.5 CHF], %w[1234.5 GBP], %w[1234.5 INR], %w[1234.5 BRL], %w[1234.5 PLN], %w[-1234.5 EUR], %w[0.00000001 BTC], %w[999.995 USD], %w[999999.995 EUR] ].each do |amount, code|
        trend("display of #{amount} #{code}", "money", [ amount, code ], nil)
      end
      [ [ %w[100 GBP], %w[100 USD] ], [ %w[100 USD], %w[100 GBP] ], [ %w[-5 EUR], %w[-5 JPY] ], [ %w[0 JPY], %w[5 USD] ], [ %w[99.99 USD], %w[100 AUD] ], [ %w[-1 USD], %w[0 EUR] ] ].each do |current, previous|
        trend("two currencies: #{current.join(' ')} from #{previous.join(' ')}", "money", current, previous, "down")
      end
      [ " down", "down ", "down\n", "DOWN", "updown" ].each { |f| trend("near miss favorable direction #{f.inspect}", "integer", "1", "2", f) }

      sweep("ties below zero change", "200000", "199500", "10", 100)
      sweep("steps of 2^-8 percent around no change", "25600", "25590", "1", 21)
      sweep("steps of 2^-8 percent of a negative", "-25600", "-25610", "1", 21)
      sweep("around the size Ruby stops rounding", "0.0007", "64000000000000", "4000000000.0001", 200)
      # Ten times these is an odd integer just under 2^53, where adding a half before flooring goes wrong.
      sweep("around 5 * 10^14 percent", "0.7", "3200000000000", "10000000007.3", 200)
      sweep("nineteen-digit amounts", "123456789012345.6789", "-987654321098765.4321", "9876543210987.6543", 200)
      sweep("twenty-seven digit amounts", "33333333333333333333333.3333", "-98765432109876543210987.6543", "987654321098765432109.8765", 200)
      sweep("a tiny base", "0.0000000007", "0.0000000001", "0.0000000000013", 200)

      raw("three values on one date", "integer", [ %w[2026-01-01 3], %w[2026-01-01 1], %w[2026-01-01 2] ])
      raw("a shared first date and a shared last date", "integer", [ %w[2026-01-02 4], %w[2026-01-01 1], %w[2026-01-02 3], %w[2026-01-01 2] ])
      raw("over a leap day, out of order", "decimal", [ %w[2024-03-01 3.05], %w[2024-02-28 1.01], %w[2024-02-29 2.02] ])
      raw("year 9999", "integer", [ %w[9999-12-31 1], %w[9999-12-30 2] ])
      raw("equal amounts in changing currencies", "money", [ [ "2026-01-01", %w[5 USD] ], [ "2026-01-02", %w[5 EUR] ], [ "2026-01-03", %w[5 USD] ], [ "2026-01-04", %w[0 JPY] ], [ "2026-01-05", %w[0 USD] ] ])
      raw("from zero down and back", "money", [ [ "2026-01-01", %w[0 USD] ], [ "2026-01-02", %w[-0.0001 USD] ], [ "2026-01-03", %w[0 USD] ] ])
      raw("the largest amounts", "money", [ [ "2026-01-01", %w[999999999999999.9999 JPY] ], [ "2026-01-02", %w[-999999999999999.9999 JPY] ] ])
      raw("an unchanged negative", "decimal", [ %w[2026-01-01 -4.20], %w[2026-01-02 -4.2] ])
      built("no point has a previous value", "integer", "down", [ [ "2026-01-02", "5", nil ], [ "2026-01-03", "5", nil ] ])
      built("points outside the series' dates", "decimal", "down", [ %w[2025-01-01 1.5 2.5], %w[2027-01-01 -1.5 1.5] ])
      built("one zero", "money", "down", [ [ "2026-01-02", %w[0 EUR], nil ] ])
    end

    def write
      all = @cases.values.flatten
      document = {
        fixture: "series", version: 1,
        generated_by: "bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/series.rb",
        conventions: {
          amounts: "Decimal numbers as JSON strings. kind says what the Ruby value was: integer (Integer), decimal (BigDecimal) or money ([amount, currency] pairs).",
          percent: "Float#to_s of Trend#percent: \"Infinity\" and \"-0.0\" are real answers.",
          json: "The exact text of to_json. Numbers in it may be spelled differently by a port; everything else is byte for byte.",
          expected: "test cases list only what the Ruby test asserts; oracle cases list everything observed.",
          today: "Date.current while the case ran (UTC)."
        },
        case_count: all.size, test_count: all.count { |c| c[:origin] == "test" }, oracle_count: all.count { |c| c[:origin] == "oracle" },
        groups: @cases.map { |operation, cases| { operation: operation, cases: cases } }
      }
      File.write(OUT, compact(document))
      puts "#{OUT}: #{all.size} cases (#{document[:test_count]} test, #{document[:oracle_count]} oracle)"
      @cases.each { |operation, cases| puts "  #{operation}: #{cases.size}" }
    end

    # One case per line, so that a regenerated file diffs by case.
    def compact(document)
      head = JSON.pretty_generate(document.except(:groups)).delete_suffix("\n}")
      groups = document[:groups].map do |group|
        lines = group[:cases].map { |c| "      #{JSON.generate(c)}" }.join(",\n")
        "    {\"operation\": #{JSON.generate(group[:operation])}, \"cases\": [\n#{lines}\n    ]}"
      end
      "#{head},\n  \"groups\": [\n#{groups.join(",\n")}\n  ]\n}\n"
    end
end

ActiveRecord::Base.transaction do
  SeriesOracle.new.run
  raise ActiveRecord::Rollback
end
