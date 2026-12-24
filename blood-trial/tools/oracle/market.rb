# Reference data for the Blood `market` package, produced by the real Ruby code.
#
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/market.rb            # rewrite fixtures/market_oracle.json
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/market.rb verify     # run fixtures/market.json through Rails and compare
#
# Every case is built from emptied tables in its own transaction, which is rolled back. The clock is
# stopped and the market data provider is a stub that answers from the case, so nothing leaves the
# machine. The random cases come from fixed seeds: running the script twice writes the same file.
require "json"
require "active_support/testing/time_helpers"

# What the importers hand to `upsert_all`, each value as its column stores it. A savepoint per call
# keeps the case's transaction usable after a refused batch, as separate statements would.
module MarketOracleUpserts
  def upsert_all(rows, **options)
    result = transaction(requires_new: true) { super }
    ($market_oracle_upserts[name] ||= []).concat(rows.map { |r| r.to_h { |k, v| [ k, type_for_attribute(k).cast(v) ] } })
    result
  end
end
ExchangeRate.singleton_class.prepend(MarketOracleUpserts)
Security::Price.singleton_class.prepend(MarketOracleUpserts)

# Answers from a case's "provider" part with the app's own response types.
class MarketOracleProvider < Provider
  Error = Class.new(Provider::Error)
  attr_reader :calls

  def initialize(data, today)
    @data = data
    @today = today
    @calls = []
  end

  def fetch_exchange_rates(from:, to:, start_date:, end_date:)
    @calls << "rates #{from} #{to} #{off(start_date)} #{off(end_date)}"
    answer("rates", "#{from}/#{to}") do |rows|
      within(rows, start_date, end_date).map { |r| Provider::ExchangeRateConcept::Rate.new(date: day(r), from:, to:, rate: number(r["rate"])) }
    end
  end

  def fetch_exchange_rate(from:, to:, date:)
    @calls << "rate #{from} #{to} #{off(date)}"
    answer("rate_on", "#{from}/#{to}") do |r|
      raise "nothing for #{from}/#{to}" if r.is_a?(Array)
      Provider::ExchangeRateConcept::Rate.new(date: day(r), from: r["from"] || from, to: r["to"] || to, rate: number(r["rate"]))
    end
  end

  def fetch_security_prices(symbol:, exchange_operating_mic:, start_date:, end_date:)
    @calls << "prices #{symbol} #{exchange_operating_mic || "-"} #{off(start_date)} #{off(end_date)}"
    answer("prices", symbol) do |rows|
      within(rows, start_date, end_date).map { |r| price(symbol, exchange_operating_mic, r) }
    end
  end

  def fetch_security_price(symbol:, exchange_operating_mic:, date:)
    @calls << "price #{symbol} #{exchange_operating_mic || "-"} #{off(date)}"
    answer("price_on", symbol) do |r|
      raise "nothing for #{symbol}" if r.is_a?(Array)
      price(symbol, exchange_operating_mic, r)
    end
  end

  def fetch_security_info(symbol:, exchange_operating_mic:)
    @calls << "details #{symbol} #{exchange_operating_mic || "-"}"
    answer("details", symbol) do |r|
      raise "nothing for #{symbol}" if r.is_a?(Array)
      Provider::SecurityConcept::SecurityInfo.new(symbol:, name: r["name"], links: nil, logo_url: r["logo_url"], description: nil, kind: nil, exchange_operating_mic:)
    end
  end

  private
    # A listed {"error": message} is a failed response; what is not listed is an empty list.
    def answer(part, key)
      listed = @data.dig(part, key) || []
      with_provider_response do
        raise listed["error"] if listed.is_a?(Hash) && listed.key?("error")
        yield listed
      end
    end

    # "unfiltered" is a provider that does not keep to the days it was asked for.
    def within(rows, from, to) = @data["unfiltered"] ? rows : rows.select { |r| day(r).between?(from, to) }
    def price(symbol, mic, r)
      Provider::SecurityConcept::Price.new(symbol:, date: day(r), price: number(r["price"]), currency: r["currency"], exchange_operating_mic: mic)
    end
    def day(r) = @today + r["date_offset"]
    def off(date) = (date - @today).to_i
    # Numbers arrive the way the app's JSON client reads them (whole or Float), unless the case says
    # the provider's numbers are exact.
    def number(text) = text && (@data["exact"] ? text.to_d : JSON.parse("[#{text}]").first)
end

class MarketOracle
  include ActiveSupport::Testing::TimeHelpers

  TODAY = Date.new(2026, 6, 15) # a Monday
  FIXTURES = Rails.root.join("blood-trial/fixtures")
  ERRORS = {
    "ActiveRecord::RangeError" => "out_of_range",
    "ActiveRecord::RecordInvalid" => "invalid_record",
    "MarketDataImporter::InvalidModeError" => "invalid_mode"
  }.freeze
  CURRENCIES = %w[USD EUR GBP CAD].freeze

  def initialize
    @cases = []
    oracle = self
    ExchangeRate.define_singleton_method(:provider) { oracle.provider }
    Security.define_singleton_method(:provider) { oracle.provider }
    Sentry.define_singleton_method(:capture_exception) { |e, **_o, &_b| oracle.reported << e.class.name.demodulize }
  end

  attr_reader :provider, :reported

  # --- running one case ------------------------------------------------------

  def run(c)
    result = nil
    now = c["now"] ? Time.iso8601(c["now"]) : TODAY.in_time_zone.change(hour: 12)
    travel_to(now) do
      @today = Date.current
      ActiveRecord::Base.transaction do
        build(c)
        @reported = []
        $market_oracle_upserts = {}
        @provider = c["provider"] && MarketOracleProvider.new(c["provider"], @today)
        result = begin
          answer(c)
        rescue *ERRORS.keys.map(&:constantize) => e
          { "error" => ERRORS.fetch(e.class.name) }
        end
        result = result.merge(aftermath(c))
        raise ActiveRecord::Rollback
      end
    end
    result
  end

  def day(offset) = @today + offset
  def off(date) = (date - @today).to_i
  def num(d) = d.nil? ? nil : d.to_d.to_s("F").sub(/\.0\z/, "")

  def build(c)
    ActiveRecord::Base.connection.execute("TRUNCATE exchange_rates, security_prices, holdings, trades, entries, securities, accounts, families CASCADE")
    @families = (c["families"] || []).to_h { |f| [ f["id"], Family.create!(name: f["id"], currency: f["currency"]) ] }
    # Ids sort as the case lists the records, which makes find_each's order the case's.
    @accounts = (c["accounts"] || []).each_with_index.to_h do |a, i|
      [ a["id"], @families[a["family"]].accounts.create!(id: uuid(1, i), name: a["id"], currency: a["currency"], balance: 0, cash_balance: 0, accountable: Investment.new) ]
    end
    @securities = (c["securities"] || []).each_with_index.to_h do |s, i|
      [ s["id"], Security.create!(id: uuid(2, i), ticker: s["ticker"], exchange_operating_mic: s["exchange"], name: s["name"], logo_url: s["logo_url"], offline: s["offline"] || false) ]
    end
    @security_names = @securities.to_h { |name, s| [ s.id, name ] }
    (c["entries"] || []).each do |e|
      entryable = e["security"] ? Trade.new(security: @securities.fetch(e["security"]), qty: 1, price: 1, currency: e["currency"]) : Transaction.new
      @accounts.fetch(e["account"]).entries.create!(name: "Entry", date: day(e["date_offset"]), amount: 1, currency: e["currency"], entryable:)
    end
    (c["stored_rates"] || []).each { |r| ExchangeRate.create!(from_currency: r["from"], to_currency: r["to"], date: day(r["date_offset"]), rate: r["rate"].to_d) }
    (c["stored_prices"] || []).each do |p|
      saved = Security::Price.create!(security: @securities.fetch(p["security"]), date: day(p["date_offset"]), price: p["price"].to_d, currency: p["currency"])
      raise "#{c["id"]}: a stored price has more places than its column" unless saved.price == p["price"].to_d
    end
    settle_order(c) if c["kind"] == "prices"
  end

  # Two prices on one day come out of the importer's query in no defined order, and the last wins.
  # The case lists them in the order Postgres gave.
  def settle_order(c)
    return unless c["stored_prices"]
    last = [ day(c["end"]), @today ].min
    seen = Security::Price.where(security_id: @securities.fetch(c["security"]).id, date: day(c["start"])..last).order(:date).to_a
    listed = seen.map { |p| price_row(p) }
    c["stored_prices"] = listed + c["stored_prices"].reject { |p| listed.any? { |l| l.values_at("security", "date_offset", "currency") == p.values_at("security", "date_offset", "currency") } }
  end

  def uuid(group, i) = format("00000000-0000-4000-%04x-%012x", 0x8000 + group, i + 1)

  def answer(c)
    case c["kind"]
    when "rates"
      { "result" => ExchangeRate.import_provider_rates(from: c["from"], to: c["to"], start_date: day(c["start"]), end_date: day(c["end"]), clear_cache: c["clear_cache"]) }
    when "prices"
      { "result" => @securities.fetch(c["security"]).import_provider_prices(start_date: day(c["start"]), end_date: day(c["end"]), clear_cache: c["clear_cache"]) }
    when "details"
      @securities.fetch(c["security"]).import_provider_details(clear_cache: c["clear_cache"])
      {}
    when "account"
      Account::MarketDataImporter.new(Account.find(@accounts.fetch(c["account"]).id)).import_all
      {}
    when "all"
      MarketDataImporter.new(mode: c["mode"], clear_cache: c["clear_cache"]).import_all
      {}
    when "mode"
      MarketDataImporter.new(mode: c["mode"])
      {}
    when "rate_lookup"
      r = ExchangeRate.find_or_fetch_rate(from: c["from"], to: c["to"], date: day(c["date_offset"]), cache: c["cache"])
      { "found" => r && { "date_offset" => off(r.date), "rate" => num(r.rate) } }
    when "price_lookup"
      p = @securities.fetch(c["security"]).find_or_fetch_price(date: day(c["date_offset"]), cache: c["cache"])
      { "found" => p && { "date_offset" => off(p.date), "price" => num(p.price), "currency" => p.currency } }
    end
  end

  # Everything the call left behind.
  def aftermath(c)
    left = { "calls" => @provider ? @provider.calls : [], "reported" => @reported }
    left["calls"] = left["calls"].sort if %w[account all].include?(c["kind"]) # SQL leaves their order open
    wrote = $market_oracle_upserts
    left["upserted_rates"] = (wrote["ExchangeRate"] || []).map { |r| rate_row(ExchangeRate.new(r)) }.sort_by { |r| r.values_at("from", "to", "date_offset") }
    left["upserted_prices"] = (wrote["Security::Price"] || []).map { |r| price_row(Security::Price.new(r)) }.sort_by { |r| r.values_at("security", "date_offset") }
    left["table_rates"] = ExchangeRate.order(:from_currency, :to_currency, :date).map { |r| rate_row(r) }
    left["table_prices"] = Security::Price.order(:security_id, :date, :currency).map { |p| price_row(p) }
    left["securities"] = Security.order(:id).map { |s| { "id" => @security_names[s.id], "name" => s.name, "logo_url" => s.logo_url } }
    left.reject { |k, v| v == [] && k != "calls" }
  end

  def rate_row(r) = { "from" => r.from_currency, "to" => r.to_currency, "date_offset" => off(r.date), "rate" => num(r.rate) }
  def price_row(p) = { "security" => @security_names[p.security_id], "date_offset" => off(p.date), "price" => num(p.price), "currency" => p.currency }

  # --- building cases --------------------------------------------------------

  def add(id, name, kind, note: nil, **input)
    c = { "id" => id, "name" => name, "source" => "tools/oracle/market.rb", "kind" => kind }
    c["note"] = note if note
    c.merge!(JSON.parse(input.to_json))
    raise "duplicate id #{id}" if @cases.any? { |x| x["id"] == id }
    c["expected"] = run(c)
    shorten(c) if id.include?("random")
    @cases << c
  end

  # Leaves out what the provider was never asked for, but for a few days before each window, and
  # runs the case again to be sure that nothing changed.
  def shorten(c)
    asked = c["expected"]["calls"].map(&:split).to_h { |part, *rest| part == "rates" ? [ rest.first(2).join("/"), rest[2].to_i ] : [ [ part, rest[0] ], rest[2].to_i ] }
    given = c["provider"] or return
    given["rates"]&.select! { |pair, _| asked.key?(pair) }
    given["prices"]&.select! { |ticker, _| asked.key?([ "prices", ticker ]) }
    given["details"]&.select! { |ticker, _| asked.key?([ "details", ticker ]) }
    unless given["unfiltered"]
      given["rates"]&.each { |pair, rows| rows.reject! { |r| r["date_offset"] < asked[pair] - 3 } if rows.is_a?(Array) }
      given["prices"]&.each { |ticker, rows| rows.reject! { |r| r["date_offset"] < asked[[ "prices", ticker ]] - 3 } if rows.is_a?(Array) }
    end
    raise "#{c["id"]} changed when shortened" unless run(c) == c["expected"]
  end

  def r(date_offset, rate) = { date_offset:, rate: }
  def p(date_offset, price, currency = "USD") = { date_offset:, price:, currency: }
  def e(account, date_offset, currency, security = nil) = { account:, date_offset:, currency:, security: }.compact
  def x(from, to, date_offset, rate) = { from:, to:, date_offset:, rate: }
  def error(message = "Rate limited") = { error: message }

  def rates(id, name, start: -4, last: 0, stored: [], provider: [], clear: false, **more)
    given = provider && { rates: { "EUR/USD" => provider } }.merge(more.slice(:unfiltered, :exact))
    add "rates-#{id}", name, "rates", from: "EUR", to: "USD", start:, end: last, clear_cache: clear,
      stored_rates: stored.map { |s| { from: "EUR", to: "USD" }.merge(s) }, provider: given, **more.except(:unfiltered, :exact)
  end

  def prices(id, name, start: -4, last: 0, stored: [], provider: [], clear: false, exchange: "XNAS", **more)
    given = provider && { prices: { "TICK" => provider } }.merge(more.slice(:unfiltered, :exact))
    add "prices-#{id}", name, "prices", security: "S", start:, end: last, clear_cache: clear,
      securities: [ { id: "S", ticker: "TICK", exchange: } ],
      stored_prices: stored.map { |s| { security: "S" }.merge(s) }, provider: given, **more.except(:unfiltered, :exact)
  end

  # The same situations for both importers. `v` makes a dated value, `kind` runs a case.
  def shared(kind, v)
    [ false, true ].each do |clear|
      tag = clear ? "clear-" : ""
      say = ->(id, name, **input) { public_send(kind, "#{tag}#{id}", "#{name}#{" (clear_cache)" if clear}", clear:, **input) }
      full = (-9..0).map { |d| v.(d, "1.#{20 + d}") }
      say.("full", "the provider has every day", provider: full)
      say.("no-provider", "no provider is configured", provider: nil)
      say.("error", "the provider fails", provider: error, stored: [ v.(-4, "2") ])
      say.("error-empty-table", "the provider fails and nothing is stored", provider: error)
      say.("empty", "the provider has nothing", stored: [ v.(-4, "2") ])
      say.("all-stored", "every day is stored", stored: (-4..0).map { |d| v.(d, "2.#{d + 10}") }, provider: full)
      say.("start-stored", "only the first day is stored", stored: [ v.(-4, "2") ], provider: full)
      say.("last-stored", "only the last day is stored", stored: [ v.(0, "2") ], provider: full)
      say.("hole", "a hole in what is stored", stored: [ v.(-4, "2"), v.(-3, "2.1"), v.(-1, "2.3") ], provider: full)
      say.("hole-no-answer", "a hole the provider cannot fill", stored: [ v.(-4, "2"), v.(-3, "2.1"), v.(-1, "2.3") ], provider: [ v.(0, "1.5") ])
      say.("stored-before-window", "a value stored before the first day is not used", stored: [ v.(-5, "2") ], provider: [ v.(-2, "1.5") ])
      say.("stored-after-window", "values stored after the last day do not count", last: -2, stored: [ v.(-1, "2"), v.(0, "2") ], provider: full)
      say.("starts-late", "the provider starts after the first day and nothing is stored", provider: [ v.(-2, "1.5"), v.(0, "1.6") ])
      say.("starts-late-stored", "the provider starts after the first day, which is stored", stored: [ v.(-4, "2.25") ], provider: [ v.(-2, "1.5") ])
      say.("weekend-start", "the first days are a weekend", start: -2, provider: [ v.(-4, "1.4"), v.(-3, "1.5"), v.(0, "1.6") ])
      say.("weekend-start-only-before", "only days before the first are known", start: -2, provider: [ v.(-4, "1.4"), v.(-3, "1.5") ])
      say.("weekend-middle", "a weekend in the middle repeats Friday", start: -4, provider: [ v.(-4, "1.4"), v.(-3, "1.5"), v.(0, "1.6") ])
      say.("weekend-end", "the days after the last known one repeat it", start: -10, last: -8, provider: [ v.(-10, "1.4") ])
      say.("weekend-start-stored", "the first day is a weekend but is stored", start: -2, stored: [ v.(-2, "2") ], provider: [ v.(-3, "1.5"), v.(0, "1.6") ])
      say.("buffer-edge", "the only value is five days before", start: -3, provider: [ v.(-8, "1.4") ])
      say.("buffer-out", "the only value is six days before", start: -3, provider: [ v.(-9, "1.4") ])
      say.("buffer-out-unfiltered", "a value from before the days asked for still counts", start: -3, provider: [ v.(-9, "1.4") ], unfiltered: true)
      say.("stale-start", "a gap after stored days starts from the first day's value", start: -12, note: "the day before the gap is stored as 2.9 but the gap takes 2",
        stored: (-12..-3).map { |d| v.(d, d == -3 ? "2.9" : "2") }, provider: [ v.(0, "1.6") ])
      say.("stale-start-asked", "the same when the provider knows days just before the gap", start: -12,
        stored: (-12..-3).map { |d| v.(d, d == -12 ? "2" : "2.9") }, provider: [ v.(-4, "1.4"), v.(-3, "1.5"), v.(0, "1.6") ])
      say.("start-short-of-gap", "the buffer still reaches the first day", start: -6, stored: (-6..-3).map { |d| v.(d, "2.#{d + 9}") }, provider: [ v.(-7, "1.4"), v.(0, "1.6") ])
      say.("one-day", "a window of one day", start: 0, provider: full)
      say.("one-day-before", "a window of one day with yesterday's value", start: 0, provider: [ v.(-1, "1.4") ])
      say.("future-end", "the last day is after today", last: 6, provider: full + [ v.(1, "9") ])
      say.("future-end-unfiltered", "values after today are left out", last: 6, provider: full + [ v.(1, "9"), v.(2, "9.5") ], unfiltered: true)
      say.("future-end-stored", "stored days after today do not count", last: 6, stored: (-4..1).map { |d| v.(d, "2") }, provider: full)
      say.("past-end", "the last day is before today", start: -9, last: -5, provider: full)
      say.("start-after-end", "the first day is after the last", start: -1, last: -3, provider: full)
      say.("start-after-today", "the first day is after today", start: 3, last: 5, provider: full)
      say.("start-far-after-today", "the days asked for end before they start", start: 9, last: 9, provider: full, unfiltered: true)
      say.("unordered", "the provider's days in no order", provider: [ v.(0, "1.6"), v.(-3, "1.5"), v.(-6, "1.3"), v.(-5, "1.4") ])
      say.("twice", "the provider lists a day twice", provider: [ v.(-4, "1.4"), v.(-4, "1.45"), v.(-1, "1.5"), v.(-1, "1.55") ])
      say.("twice-before", "the provider lists the day it starts from twice", start: -2, provider: [ v.(-4, "1.3"), v.(-3, "1.4"), v.(-3, "1.45"), v.(0, "1.5") ])
      say.("zero", "a value of zero is a value", provider: [ v.(-4, "0"), v.(-1, "1.5") ])
      say.("zero-stored", "a stored zero is a value", stored: [ v.(-4, "0") ], provider: [ v.(-1, "1.5") ])
      say.("ties", "values halfway between two stored ones", provider: [ v.(-4, "1.00005"), v.(-3, "2.00015"), v.(-2, "2.00025"), v.(-1, "0.00005"), v.(0, "0.00004999") ])
      say.("ties-exact", "the same as exact decimals", exact: true, provider: [ v.(-4, "1.00005"), v.(-3, "2.00015"), v.(-2, "2.00025"), v.(-1, "0.00005"), v.(0, "0.00004999") ])
      say.("long", "a value of 28 digits", exact: true, provider: [ v.(-4, "12345678901.12345678901234567"), v.(-2, "0.0000000000000000000000000012") ])
      say.("month-end", "over the end of February", now: "2027-03-02T12:00:00Z", provider: [ v.(-4, "1.4"), v.(-1, "1.5") ])
      say.("leap-day", "over a leap day", now: "2028-03-02T12:00:00Z", provider: [ v.(-4, "1.4"), v.(-2, "1.45"), v.(-1, "1.5") ])
      say.("new-year", "over the end of a year", now: "2027-01-02T12:00:00Z", provider: [ v.(-6, "1.4"), v.(-1, "1.5") ])
      say.("early-hours", "01:30 UTC, when it is still yesterday in New York", now: "2026-06-15T01:30:00Z", last: 3, provider: full,
        note: "the last day is today in the app's zone: the conversion to New York changes nothing")
      say.("batches", "more rows than one batch", start: -204, provider: [ v.(-204, "1.4"), v.(-3, "1.5") ])
    end
  end

  def chosen
    shared(:rates, ->(d, value) { r(d, value) })
    shared(:prices, ->(d, value) { p(d, value) })

    # What only rates can do
    rates "zero-until-known", "after a missing first day, days are 0 until the provider has one", start: -7, provider: [ r(-9, "1.2"), r(-4, "1.4") ]
    rates "other-pair-stored", "rates of the opposite pair do not count", provider: [ r(-4, "1.1") ],
      note: "the table keeps the other pair as it was"
    rates "whole", "whole numbers", provider: [ r(-4, "150"), r(-2, "1") ]
    rates "tiny", "a very small rate", provider: [ r(-4, "0.000000123"), r(-2, "0.00001") ]
    rates "sixteen-digits", "a rate of 17 digits keeps them all", provider: [ r(-4, "0.12345678901234568") ]
    rates "negative", "a negative rate is stored", provider: [ r(-4, "-1.5") ]
    add "rates-same-currency", "a currency to itself", "rates", from: "USD", to: "USD", start: -1, end: 0, clear_cache: false, provider: { rates: { "USD/USD" => [ r(-1, "1"), r(0, "1") ] } }
    add "rates-neighbours", "other pairs are not touched", "rates", from: "EUR", to: "USD", start: -2, end: 0, clear_cache: true,
      stored_rates: [ x("USD", "EUR", -2, "0.9"), x("EUR", "GBP", -2, "0.8"), x("EUR", "USD", -2, "1") ], provider: { rates: { "EUR/USD" => [ r(-2, "1.1") ] } }

    # What only prices can do: currencies
    [ false, true ].each do |clear|
      tag = clear ? "clear-" : ""
      prices "#{tag}no-exchange", "a security with no exchange", exchange: nil, clear:, provider: [ p(-4, "10") ]
      prices "#{tag}currency-carried", "a gap has the currency of the provider's first price", clear:, provider: [ p(-4, "10", "GBP"), p(-2, "11", "EUR") ]
      prices "#{tag}currency-first-listed", "first means first listed, not earliest", clear:, provider: [ p(-2, "11", "EUR"), p(-4, "10", "GBP") ]
      prices "#{tag}currency-listed-twice", "a day listed twice keeps its place and takes its last value", clear:, provider: [ p(-4, "10", "GBP"), p(-3, "11", "EUR"), p(-4, "12", "CAD") ]
      prices "#{tag}currency-stored-other", "a stored day in another currency gets a second row", clear:,
        stored: [ p(-3, "20", "EUR") ], provider: [ p(-4, "10"), p(-3, "11"), p(-1, "12") ]
      prices "#{tag}currency-stored-only", "the provider names no currency: the stored one", clear:, stored: [ p(-3, "20", "EUR"), p(-2, "21", "GBP") ], provider: [ p(-4, "10", nil), p(-1, "12", nil) ]
      prices "#{tag}currency-none", "nobody names a currency: USD", clear:, provider: [ p(-4, "10", nil) ]
      prices "#{tag}currency-late", "the provider's first price names no currency", clear:, stored: [ p(-4, "20", "EUR") ], provider: [ p(-4, "10", nil), p(-2, "12", "GBP") ]
      prices "#{tag}currency-relabel", "a stored price after the gap is copied under the provider's currency", clear:,
        stored: [ p(-4, "20", "EUR"), p(-2, "22", "EUR") ], provider: [ p(-3, "10"), p(0, "12") ]
      prices "#{tag}two-stored", "a day stored in two currencies", clear:, stored: [ p(-4, "20", "EUR"), p(-4, "25", "USD"), p(-2, "22", "USD"), p(-2, "23", "EUR") ], provider: [ p(-3, "10"), p(0, "12") ]
      prices "#{tag}two-stored-counts-once", "two currencies on a day are one day", clear:, start: -1, stored: [ p(-1, "20", "EUR"), p(-1, "25", "USD") ], provider: [ p(0, "12") ]
      prices "#{tag}all-stored-mixed", "every day is stored, in several currencies", clear:, start: -2, stored: [ p(-2, "20", "EUR"), p(-1, "21", "USD"), p(0, "22", "GBP") ], provider: [ p(-2, "10"), p(0, "12") ]
      prices "#{tag}widest", "the largest price that fits", clear:, exact: true, provider: [ p(-4, "999999999999999.9999") ]
      prices "#{tag}too-large", "a price that does not fit", clear:, exact: true, provider: [ p(-4, "10"), p(-1, "1000000000000000") ]
      prices "#{tag}too-large-rounded", "a price that does not fit once rounded", clear:, exact: true, provider: [ p(-4, "999999999999999.99995") ]
      prices "#{tag}negative", "a negative price", clear:, provider: [ p(-4, "-37.63") ]
    end
    prices "too-large-negative", "a negative price that does not fit", exact: true, provider: [ p(-4, "-1000000000000000") ]
    prices "too-large-unused", "a price that does not fit, hidden by a stored one", exact: true, stored: [ p(-3, "9") ], provider: [ p(-4, "10"), p(-3, "1000000000000000") ]
    prices "too-large-before", "a price that does not fit before the first day", exact: true, provider: [ p(-5, "1000000000000000"), p(-4, "10") ]
    prices "too-large-second-batch", "the first 200 rows stay when a later batch is refused", exact: true, start: -204, provider: [ p(-204, "10"), p(-1, "1000000000000000") ]
    prices "float-digits", "a Float is cut to 16 digits before it is rounded", start: 0, provider: [ p(0, "123.45674999999999") ]
    prices "float-digits-exact", "the same price as an exact decimal", exact: true, start: 0, provider: [ p(0, "123.45674999999999") ]
  end

  def security(i, **more) = { id: "S#{i}", ticker: "T#{i}", exchange: "XNAS" }.merge(more)

  def details
    one = ->(id, name, given, clear: false, **s) do
      add "details-#{id}", name, "details", security: "S1", clear_cache: clear, securities: [ security(1, **s) ], provider: given && { details: { "T1" => given } }
    end
    fresh = { name: "New Name", logo_url: "https://logo/new" }
    one.("missing", "neither name nor logo is known", fresh)
    one.("known", "both are known", fresh, name: "Old", logo_url: "https://logo/old")
    one.("known-clear", "both are known (clear_cache)", fresh, clear: true, name: "Old", logo_url: "https://logo/old")
    one.("no-name", "only the logo is known", fresh, logo_url: "https://logo/old")
    one.("no-logo", "only the name is known: it is replaced too", fresh, name: "Old")
    one.("blank-name", "a name of spaces is no name", fresh, name: "  ", logo_url: "https://logo/old")
    one.("blank-logo", "a logo of a no-break space is no logo", fresh, name: "Old", logo_url: "\u00a0")
    one.("empty-name", "an empty name is no name", fresh, name: "", logo_url: "https://logo/old")
    one.("forgets", "the provider knows less than the table", { name: nil, logo_url: "https://logo/new" }, name: "Old")
    one.("forgets-both", "the provider knows nothing (clear_cache)", { name: nil, logo_url: nil }, clear: true, name: "Old", logo_url: "https://logo/old")
    one.("error", "the provider fails", error, name: "Old")
    one.("error-clear", "the provider fails (clear_cache)", error, clear: true, name: "Old", logo_url: "https://logo/old")
    one.("no-provider", "no provider is configured", nil, name: "Old")
    one.("no-exchange", "a security with no exchange", fresh, exchange: nil)
  end

  def lookups
    rate = ->(id, name, cache: true, stored: [], date: -1, **given) do
      add "rate-lookup-#{id}", name, "rate_lookup", from: "EUR", to: "USD", date_offset: date, cache:, stored_rates: stored, provider: given.key?(:none) ? nil : { rate_on: { "EUR/USD" => given[:on] || [] } }.merge(given.slice(:exact))
    end
    price = ->(id, name, cache: true, stored: [], date: -1, **given) do
      add "price-lookup-#{id}", name, "price_lookup", security: "S1", date_offset: date, cache:, securities: [ security(1) ],
        stored_prices: stored.map { |s| { security: "S1" }.merge(s) }, provider: given.key?(:none) ? nil : { price_on: { "T1" => given[:on] || [] } }.merge(given.slice(:exact))
    end
    [ true, false ].each do |cache|
      tag = cache ? "" : "uncached-"
      rate.("#{tag}stored", "a stored rate is used", cache:, stored: [ x("EUR", "USD", -1, "1.1") ], on: r(-1, "1.2"))
      rate.("#{tag}stored-zero", "a stored rate of zero is used", cache:, stored: [ x("EUR", "USD", -1, "0") ], on: r(-1, "1.2"))
      rate.("#{tag}fetched", "a missing rate is fetched", cache:, on: r(-1, "1.2345678901"))
      rate.("#{tag}other-days", "rates of other days and pairs are not used", cache:, stored: [ x("EUR", "USD", -2, "1.1"), x("USD", "EUR", -1, "0.9") ], on: r(-1, "1.2"))
      rate.("#{tag}error", "the provider fails", cache:, on: error)
      rate.("#{tag}error-other-days", "the provider fails and other days are stored", cache:, stored: [ x("EUR", "USD", -2, "1.1") ], on: error)
      rate.("#{tag}none", "no provider is configured", cache:, none: true)
      rate.("#{tag}none-stored", "a stored rate needs no provider", cache:, stored: [ x("EUR", "USD", -1, "1.1") ], none: true)
      rate.("#{tag}answers-other-day", "the provider answers with another day", cache:, on: r(-3, "1.2"))
      rate.("#{tag}answers-stored-day", "the provider answers with a day that is stored at the same rate", cache:, stored: [ x("EUR", "USD", -3, "1.2") ], on: r(-3, "1.2"))
      rate.("#{tag}answers-stored-day-differs", "the provider answers with a day that is stored at another rate", cache:, stored: [ x("EUR", "USD", -3, "1.3") ], on: r(-3, "1.2"))
      rate.("#{tag}answers-other-pair", "the provider answers for another pair", cache:, on: r(-1, "1.2").merge(from: "GBP", to: "CAD"))
      rate.("#{tag}no-rate", "the provider answers without a rate", cache:, on: r(-1, nil))
      rate.("#{tag}future", "tomorrow is asked for like any day", cache:, date: 1, on: r(1, "1.2"))

      price.("#{tag}stored", "a stored price is used", cache:, stored: [ p(-1, "10", "EUR") ], on: p(-1, "12"))
      price.("#{tag}fetched", "a missing price is fetched", cache:, on: p(-1, "12.5", "GBP"))
      price.("#{tag}rounded", "the price is stored rounded and returned as it came", cache:, on: p(-1, "12.00005"))
      price.("#{tag}other-days", "prices of other days are not used", cache:, stored: [ p(-2, "10") ], on: p(-1, "12"))
      price.("#{tag}error", "the provider fails", cache:, on: error)
      price.("#{tag}none", "no provider is configured", cache:, none: true)
      price.("#{tag}answers-other-day", "the provider answers with another day", cache:, on: p(-3, "12"))
      price.("#{tag}answers-stored-day", "the answer is stored at the same price", cache:, stored: [ p(-3, "12.0001") ], on: p(-3, "12.00005"))
      price.("#{tag}answers-stored-day-differs", "the answer's day is stored at another price", cache:, stored: [ p(-3, "13") ], on: p(-3, "12"))
      price.("#{tag}answers-stored-day-currency", "the answer's day is stored in another currency", cache:, stored: [ p(-3, "12", "EUR") ], on: p(-3, "12"))
      price.("#{tag}no-currency", "the provider names no currency", cache:, on: p(-1, "12", nil))
      price.("#{tag}too-large", "a price that does not fit", cache:, exact: true, on: p(-1, "1000000000000000"))
    end
  end

  # The days from `from` to `to` that are weekdays, each with a value.
  def weekdays(from, to) = (from..to).select { |d| (TODAY + d).on_weekday? }

  def worlds
    usd = [ { id: "F", currency: "USD" } ]
    both = [ { id: "F", currency: "USD" }, { id: "G", currency: "EUR" } ]
    a = { id: "A", family: "F", currency: "USD" }
    eur = { id: "A", family: "F", currency: "EUR" }
    every = ->(from, to) { { "#{from}/#{to}" => weekdays(-60, 0).map { |d| r(d, "1.#{100 + d}") } } }
    known = { name: "N", logo_url: "L" }
    %w[account full snapshot].each do |scope|
      go = ->(id, name, account: "A", clear: false, **input) do
        input[:provider] = { rates: {}, prices: {}, details: {} } unless input.key?(:provider)
        if scope == "account"
          next if clear
          add "account-#{id}", name, "account", account:, **input
        else
          add "all-#{scope}-#{id}", "#{name} (#{scope})", "all", mode: scope, clear_cache: clear, **input
        end
      end
      go.("nothing", "an account with no entries", families: usd, accounts: [ a ])
      go.("nothing-foreign", "a foreign account with no entries", families: usd, accounts: [ eur ], provider: { rates: every.("EUR", "USD") })
      go.("same-currency", "everything in one currency", families: usd, accounts: [ a ], entries: [ e("A", -5, "USD") ])
      go.("foreign-entry", "one foreign entry", families: usd, accounts: [ a ], entries: [ e("A", -5, "EUR"), e("A", -9, "USD") ], provider: { rates: every.("EUR", "USD") })
      go.("foreign-entries", "the oldest entry of each currency", families: usd, accounts: [ a ],
        entries: [ e("A", -5, "EUR"), e("A", -7, "EUR"), e("A", -3, "GBP"), e("A", -9, "USD") ], provider: { rates: every.("EUR", "USD").merge(every.("GBP", "USD")) })
      go.("foreign-account", "a foreign account starts the day before its oldest entry", families: usd, accounts: [ eur ], entries: [ e("A", -40, "EUR"), e("A", -2, "EUR") ], provider: { rates: every.("EUR", "USD") })
      go.("foreign-account-recent", "a foreign account with recent entries only", families: usd, accounts: [ eur ], entries: [ e("A", -3, "EUR") ], provider: { rates: every.("EUR", "USD") })
      go.("foreign-both", "a foreign account with entries in a third currency and in the family's", families: usd, accounts: [ eur ],
        entries: [ e("A", -6, "GBP"), e("A", -4, "USD"), e("A", -8, "EUR") ], provider: { rates: every.("EUR", "USD").merge(every.("GBP", "EUR")).merge(every.("USD", "EUR")) })
      go.("future-entry", "an entry after today", families: usd, accounts: [ a ], entries: [ e("A", 2, "EUR") ], provider: { rates: every.("EUR", "USD") })
      go.("future-entry-foreign", "a foreign account whose only entry is after today", families: usd, accounts: [ eur ], entries: [ e("A", 2, "EUR") ], provider: { rates: every.("EUR", "USD") })
      go.("two-families", "two families and three accounts", families: both, accounts: [ a, { id: "B", family: "G", currency: "USD" }, { id: "C", family: "G", currency: "EUR" } ],
        entries: [ e("A", -5, "EUR"), e("B", -8, "EUR"), e("B", -6, "USD"), e("C", -35, "USD") ], provider: { rates: every.("EUR", "USD").merge(every.("USD", "EUR")) })
      go.("shared-pair", "one pair needed for an entry and for an account", families: usd, accounts: [ a, { id: "B", family: "F", currency: "EUR" } ],
        entries: [ e("A", -45, "EUR"), e("B", -5, "EUR") ], provider: { rates: every.("EUR", "USD") })
      go.("shared-pair-account-first", "the same where the account's date is the older", families: usd, accounts: [ a, { id: "B", family: "F", currency: "EUR" } ],
        entries: [ e("A", -5, "EUR"), e("B", -45, "EUR") ], provider: { rates: every.("EUR", "USD") })
      go.("trade", "a trade needs prices and details", families: usd, accounts: [ a ], securities: [ security(1) ], entries: [ e("A", -6, "USD", "S1") ],
        provider: { prices: { "T1" => weekdays(-60, 0).map { |d| p(d, "#{100 + d}.5") } }, details: { "T1" => { name: "One", logo_url: "https://one" } } })
      go.("trades", "the oldest trade of each security", families: usd, accounts: [ a ], securities: [ security(1), security(2, **known), security(3) ],
        entries: [ e("A", -6, "USD", "S1"), e("A", -8, "USD", "S1"), e("A", -3, "USD", "S2") ],
        provider: { prices: { "T1" => weekdays(-60, 0).map { |d| p(d, "10.5") }, "T2" => [ p(-3, "7", "EUR") ] }, details: { "T1" => { name: "One", logo_url: "https://one" } } })
      go.("foreign-trade", "a trade in a foreign currency needs a rate too", families: usd, accounts: [ a ], securities: [ security(1, **known) ], entries: [ e("A", -6, "EUR", "S1") ],
        provider: { rates: every.("EUR", "USD"), prices: { "T1" => [ p(-7, "9", "EUR") ] } })
      go.("offline", "a security marked offline", families: usd, accounts: [ a ], securities: [ security(1, offline: true) ], entries: [ e("A", -6, "USD", "S1") ],
        provider: { prices: { "T1" => [ p(-6, "9") ] }, details: { "T1" => { name: "One", logo_url: "https://one" } } })
      go.("other-accounts-trade", "another account traded the security earlier", families: usd, accounts: [ a, { id: "B", family: "F", currency: "USD" } ], securities: [ security(1, **known) ],
        entries: [ e("A", -4, "USD", "S1"), e("B", -9, "USD", "S1") ], provider: { prices: { "T1" => [ p(-10, "8"), p(-5, "9") ] } })
      go.("trade-future", "a trade after today", families: usd, accounts: [ a ], securities: [ security(1) ], entries: [ e("A", 1, "USD", "S1") ],
        provider: { prices: { "T1" => [ p(0, "9") ] }, details: { "T1" => { name: "One", logo_url: nil } } })
      go.("errors", "the provider fails at everything and the import carries on", families: usd, accounts: [ eur ], securities: [ security(1), security(2) ],
        entries: [ e("A", -6, "GBP", "S1"), e("A", -7, "USD", "S2") ],
        provider: { rates: { "EUR/USD" => error, "GBP/EUR" => error, "USD/EUR" => error }, prices: { "T1" => error, "T2" => error }, details: { "T1" => error, "T2" => error } })
      go.("one-error", "one failure does not stop the others", families: usd, accounts: [ eur ], securities: [ security(1), security(2) ],
        entries: [ e("A", -6, "GBP", "S1"), e("A", -7, "USD", "S2") ],
        provider: { rates: every.("EUR", "USD").merge("GBP/EUR" => error), prices: { "T1" => error, "T2" => [ p(-7, "5") ] }, details: { "T1" => { name: "One", logo_url: "https://one" }, "T2" => error } })
      go.("no-provider", "no provider is configured", families: usd, accounts: [ eur ], securities: [ security(1) ], entries: [ e("A", -6, "GBP", "S1") ], provider: nil)
      go.("stored", "days already stored", families: usd, accounts: [ eur ], securities: [ security(1, **known) ], entries: [ e("A", -6, "EUR", "S1") ],
        stored_rates: (-40..-2).map { |d| x("EUR", "USD", d, "2.#{d + 50}") }, stored_prices: (-6..0).map { |d| { security: "S1" }.merge(p(d, "3")) },
        provider: { rates: every.("EUR", "USD"), prices: { "T1" => [ p(-7, "9") ] } })
      go.("stored-clear", "days already stored (clear_cache)", clear: true, families: usd, accounts: [ eur ], securities: [ security(1, **known) ], entries: [ e("A", -6, "EUR", "S1") ],
        stored_rates: (-40..-2).map { |d| x("EUR", "USD", d, "2.#{d + 50}") }, stored_prices: (-6..0).map { |d| { security: "S1" }.merge(p(d, "3")) },
        provider: { rates: every.("EUR", "USD"), prices: { "T1" => [ p(-7, "9") ] }, details: { "T1" => { name: "New", logo_url: "https://new" } } })
      go.("snapshot-edge", "entries 30, 31 and 32 days old", families: usd, accounts: [ a, { id: "B", family: "F", currency: "EUR" }, { id: "C", family: "F", currency: "CAD" }, { id: "D", family: "F", currency: "GBP" } ],
        entries: [ e("B", -30, "EUR"), e("C", -31, "CAD"), e("D", -32, "GBP") ])
      go.("too-large", "a price that does not fit stops the import", families: usd, accounts: [ eur ], securities: [ security(1, **known), security(2, **known) ],
        entries: [ e("A", -1, "EUR", "S1"), e("A", -1, "EUR", "S2") ],
        provider: { exact: true, rates: every.("EUR", "USD"), prices: { "T1" => [ p(-40, "5") ] , "T2" => [ p(-40, "5"), p(-1, "1000000000000000") ] } })
      go.("early-hours", "01:30 UTC, when it is still yesterday in New York", now: "2026-06-15T01:30:00Z", families: usd, accounts: [ eur ], securities: [ security(1, **known) ], entries: [ e("A", -6, "EUR", "S1") ],
        provider: { rates: every.("EUR", "USD"), prices: { "T1" => [ p(-6, "9"), p(0, "10") ] } })
      go.("month-end", "31 days before the end of March", now: "2027-03-31T12:00:00Z", families: usd, accounts: [ eur ], securities: [ security(1, **known) ], entries: [ e("A", -3, "EUR", "S1") ])
    end
  end

  def modes
    %w[full snapshot FULL Snapshot weekly].push("").each_with_index { |mode, i| add format("mode-%02d", i), "mode #{mode.inspect}", "mode", mode:, provider: nil }
  end

  def random_singles
    160.times do |i|
      g = Random.new(9000 + i)
      kind = i.even? ? :rates : :prices
      currency = [ %w[USD], %w[EUR], %w[USD EUR], [ "USD", nil ] ].sample(random: g)
      home = %w[USD USD EUR].sample(random: g)
      places = kind == :rates ? [ 1, 4, 8 ].sample(random: g) : [ 2, 4, 5 ].sample(random: g)
      value = -> { num(BigDecimal(g.rand(1..3 * 10**places)) / 10**places) }
      make = kind == :rates ? ->(d, _c) { r(d, value.()) } : ->(d, c) { p(d, value.(), c) }
      start = -g.rand(0..13)
      last = [ 0, 0, 0, 2, start + g.rand(0..5) ].sample(random: g)
      thin = [ 0.0, 0.3, 0.8, 1.0 ].sample(random: g)
      stored = ((start - 2)..1).select { g.rand < thin }.map { |d| make.(d, home) }
      stored.each { |s| s[:price] = num(s[:price].to_d.round(4)) } if kind == :prices
      stored = stored.take_while { |s| s[:date_offset] < -g.rand(0..4) } if g.rand < 0.5
      density = [ :weekdays, 0.4, 0.8 ].sample(random: g)
      days = density == :weekdays ? weekdays(-22, 1) : (-22..1).select { g.rand < density }
      provider = days.map { |d| make.(d, currency.sample(random: g)) }
      provider = provider.shuffle(random: g) if g.rand < 0.3
      public_send(kind, format("random-%03d", i), "generated window #{i}", start:, last:, stored:, provider:, clear: g.rand < 0.35, unfiltered: g.rand < 0.2)
    end
  end

  def random_worlds
    60.times do |i|
      g = Random.new(12_000 + i)
      families = [ { id: "F", currency: CURRENCIES.sample(random: g) }, { id: "G", currency: CURRENCIES.sample(random: g) } ].first(g.rand(1..2))
      accounts = %w[A B C].first(g.rand(1..3)).map { |id| { id:, family: families.sample(random: g)[:id], currency: CURRENCIES.sample(random: g) } }
      securities = (1..g.rand(0..3)).map { |n| security(n, offline: g.rand < 0.2, **(g.rand < 0.5 ? { name: "N#{n}", logo_url: "L#{n}" } : {})) }
      entries = Array.new(g.rand(0..7)) do
        traded = securities.sample(random: g) if g.rand < 0.5
        e(accounts.sample(random: g)[:id], -g.rand(-1..(i % 3 == 0 ? 36 : 9)), CURRENCIES.sample(random: g), traded && traded[:id])
      end
      value = -> { num(BigDecimal(g.rand(1..30_000)) / 10_000) }
      days = weekdays(-45, 0)
      rates = CURRENCIES.permutation(2).to_h { |from, to| [ "#{from}/#{to}", g.rand < 0.15 ? error : days.select { g.rand < 0.8 }.map { |d| r(d, value.()) } ] }
      prices = securities.to_h { |s| [ s[:ticker], g.rand < 0.15 ? error : days.select { g.rand < 0.8 }.map { |d| p(d, value.(), CURRENCIES.sample(random: g)) } ] }
      infos = securities.to_h { |s| [ s[:ticker], g.rand < 0.2 ? error : { name: "New #{s[:id]}", logo_url: g.rand < 0.3 ? nil : "https://#{s[:id]}" } ] }
      stored_rates = CURRENCIES.permutation(2).select { g.rand < 0.3 }.flat_map { |from, to| (-g.rand(1..12)..-g.rand(0..3)).map { |d| x(from, to, d, value.()) } }
      stored_prices = securities.select { g.rand < 0.4 }.flat_map { |s| (-g.rand(1..12)..-g.rand(0..3)).map { |d| { security: s[:id] }.merge(p(d, value.())) } }
      input = { families:, accounts:, securities:, entries:, stored_rates:, stored_prices:, provider: { rates:, prices:, details: infos } }
      if i % 3 == 0
        add format("all-random-%02d", i), "generated world #{i}", "all", mode: i % 2 == 0 ? "full" : "snapshot", clear_cache: g.rand < 0.4, **input
      else
        add format("account-random-%02d", i), "generated world #{i}", "account", account: accounts.sample(random: g)[:id], **input
      end
    end
  end

  # --- edges, added when the port was audited -------------------------------

  # Inputs at the limits: dates, digits, ties, odd currencies, blank text, batch sizes.
  def edges
    value = { rates: ->(d, v) { r(d, v) }, prices: ->(d, v) { p(d, v) } }
    value.each do |kind, v|
      say = ->(id, name, **input) { public_send(kind, "edge-#{id}", name, **input) }
      week = (-9..0).map { |d| v.(d, "1.#{20 + d}") }
      say.("midnight", "the first second of a day", now: "2026-06-15T00:00:00Z", provider: week, last: 1)
      say.("last-second", "the last second of a day", now: "2026-06-15T23:59:59Z", provider: week + [ v.(1, "9") ], last: 1)
      say.("winter-hours", "04:59 UTC in winter, when New York is five hours behind", now: "2026-12-15T04:59:59Z", provider: week, last: 1)
      say.("clocks-forward", "the day the clocks go forward in New York", now: "2026-03-08T07:30:00Z", start: -1, last: 1, provider: week)
      say.("clocks-back", "the day the clocks go back in New York", now: "2026-11-01T05:30:00Z", start: -1, last: 1, provider: week)
      say.("century", "the end of February in a century that is no leap year", now: "2100-03-02T12:00:00Z", provider: [ v.(-6, "1.4"), v.(-1, "1.5") ])
      say.("century-leap", "the end of February 2000", now: "2000-03-01T12:00:00Z", start: -2, provider: [ v.(-7, "1.4"), v.(-1, "1.5") ])
      say.("epoch", "over the start of 1970", now: "1970-01-03T12:00:00Z", stored: [ v.(-4, "2"), v.(-3, "2.1") ], provider: [ v.(-7, "1.4"), v.(-2, "1.45"), v.(-1, "1.5") ])
      say.("before-epoch", "a window before 1970", now: "1969-03-02T12:00:00Z", clear: true, stored: [ v.(-4, "2") ], provider: [ v.(-9, "1.4"), v.(-2, "1.5") ])
      [ 199, 200, 201, 400, 401 ].each { |n| say.("rows-#{n}", "#{n} rows, in batches of 200", start: 1 - n, provider: [ v.(1 - n, "1.4"), v.(-200, "1.5"), v.(-1, "1.6") ]) }
      say.("only-first", "the provider knows only the first day", provider: [ v.(-4, "1.4") ])
      say.("only-last", "the provider knows only the last day and the first is stored", stored: [ v.(-4, "2") ], provider: [ v.(0, "1.4") ])
      say.("only-last-clear", "the same (clear_cache)", clear: true, stored: [ v.(-4, "2") ], provider: [ v.(0, "1.4") ])
      say.("only-second-stored", "only the second day is stored, and it is no value to start from", stored: [ v.(-3, "2") ], provider: [ v.(-1, "1.4") ])
      say.("only-second-stored-clear", "the same (clear_cache)", clear: true, stored: [ v.(-3, "2") ], provider: [ v.(-1, "1.4") ])
      say.("only-after-today", "the provider answers with tomorrow only", provider: [ v.(1, "1.4") ], unfiltered: true)
      say.("only-after-today-stored", "the same when the first day is stored", stored: [ v.(-4, "2") ], provider: [ v.(1, "1.4") ], unfiltered: true)
      say.("tomorrow-clear", "a window that starts tomorrow (clear_cache)", clear: true, start: 1, last: 1, provider: week)
      say.("five-after-today", "the buffer reaches today and no further", clear: true, start: 5, last: 9, provider: week)
      say.("six-after-today", "the buffer does not reach today", clear: true, start: 6, last: 9, provider: week)
      say.("two-gaps", "two gaps: the second repeats the stored day before it", stored: [ v.(-9, "2"), v.(-6, "2.2"), v.(-5, "2.3"), v.(-2, "2.4") ], start: -9, provider: [ v.(-7, "1.4") ])
      say.("two-gaps-clear", "the same (clear_cache)", clear: true, stored: [ v.(-9, "2"), v.(-6, "2.2"), v.(-5, "2.3"), v.(-2, "2.4") ], start: -9, provider: [ v.(-7, "1.4") ])
      say.("all-stored-but-last", "today alone is missing and the provider has it", start: -9, stored: (-9..-1).map { |d| v.(d, "2.#{d + 10}") }, provider: week)
      say.("all-stored-but-last-unknown", "today alone is missing and the provider does not have it", start: -9, stored: (-9..-1).map { |d| v.(d, "2.#{d + 10}") }, provider: week.first(9))
      say.("twice-order", "a day listed twice with others between", provider: [ v.(-4, "1.4"), v.(-2, "1.5"), v.(-4, "1.6"), v.(0, "1.7"), v.(-2, "1.8") ])
      say.("zero-then-gap", "a zero is carried forward", provider: [ v.(-4, "1.4"), v.(-3, "0") ])
      say.("zero-clears", "a zero replaces a stored value (clear_cache)", clear: true, stored: (-4..0).map { |d| v.(d, "2") }, provider: [ v.(-4, "1.4"), v.(-2, "0") ])
      say.("trailing-zeros", "zeros at the end of a number", exact: true, provider: [ v.(-4, "1.5000"), v.(-3, "100.00"), v.(-2, "0.0000"), v.(-1, "10") ])
      say.("large", "large values", provider: [ v.(-4, "15731.25"), v.(-3, "999999999999"), v.(-2, "123456789.0625"), v.(-1, "4503599627370.5") ])
      say.("small", "small values", provider: [ v.(-4, "0.0001"), v.(-3, "0.0000634"), v.(-2, "0.00000000000001"), v.(-1, "0.000049") ])
      say.("error-late-gap", "the provider fails when only a late day is missing", start: -9, stored: (-9..-1).map { |d| v.(d, "2") }, provider: error)
      say.("empty-message", "the provider fails without a message", provider: error(""))
    end

    rates "edge-late-zeros", "the days after a late gap stay 0 until a value is known", start: -5, stored: [ r(-5, "2"), r(-4, "2.1"), r(-1, "2.4") ], provider: [ r(-6, "1.2"), r(0, "1.6") ]
    rates "edge-first-day-known-not-asked", "a value for the first day that comes unasked for still zeroes a late gap", start: -12, unfiltered: true,
      stored: (-12..-3).map { |d| r(d, "2") }, provider: [ r(-12, "1.4"), r(0, "1.6") ]
    prices "edge-first-day-known-not-asked", "a value for the first day that comes unasked for fills a late gap", start: -12, unfiltered: true,
      stored: (-12..-3).map { |d| p(d, "2") }, provider: [ p(-12, "1.4"), p(0, "1.6") ]
    add "rates-edge-codes", "codes of other lengths and with digits are pairs like any other", "rates", from: "USDT", to: "XXBT1", start: -1, end: 0, clear_cache: false,
      stored_rates: [ x("USDT", "XXBT", 0, "7") ], provider: { rates: { "USDT/XXBT1" => [ r(-1, "0.5") ], "USDT/XXBT" => [ r(-1, "0.6") ] } }

    add "account-edge-letter-case", "codes in small letters are other currencies", "account", account: "A", families: [ { id: "F", currency: "USD" } ], accounts: [ { id: "A", family: "F", currency: "USD" } ],
      entries: [ e("A", -2, "usd") ], provider: { rates: { "usd/USD" => [ r(-2, "1") ] } }
    add "rate-lookup-edge-letter-case", "a rate stored under capital letters is not found by small ones", "rate_lookup", from: "eur", to: "USD", date_offset: -1, cache: true,
      stored_rates: [ x("EUR", "USD", -1, "1.1") ], provider: { rate_on: {} }

    [ false, true ].each do |clear|
      tag = clear ? "clear-" : ""
      prices "edge-#{tag}negative-ties", "negative values halfway between two stored ones", clear:, exact: true,
        provider: [ p(-4, "-1.00005"), p(-3, "-2.00015"), p(-2, "-2.00025"), p(-1, "-0.00005"), p(0, "-0.00004999") ]
      prices "edge-#{tag}ties-up", "a tie that carries into every place", clear:, exact: true, provider: [ p(-4, "9.99995"), p(-3, "999.99995"), p(-2, "0.99995"), p(-1, "0.99994999999999999999") ]
      prices "edge-#{tag}ties-stored-kept", "a rounded tie carried on after a stored price", clear:, exact: true, stored: [ p(-3, "7.0001") ], provider: [ p(-4, "3.00005"), p(-3, "7.00015"), p(-1, "8.00005") ]
      prices "edge-#{tag}currency-buffer", "the first listed price is from before the window", clear:, provider: [ p(-8, "10", "GBP"), p(-4, "11", "EUR"), p(-2, "12", nil) ]
      prices "edge-#{tag}currency-buffer-none", "the first listed price is from before the window and has no currency", clear:, stored: [ p(-3, "20", "CAD") ], provider: [ p(-8, "10", nil), p(-4, "11", "EUR") ]
      prices "edge-#{tag}currency-twice-lost", "the first day listed again without a currency", clear:, provider: [ p(-4, "10", "GBP"), p(-2, "11", "EUR"), p(-4, "12", nil) ]
      prices "edge-#{tag}currency-stored-outside", "a stored currency outside the window is not used", clear:, last: -1, stored: [ p(-5, "20", "CAD"), p(0, "21", "EUR") ], provider: [ p(-4, "10", nil) ]
      prices "edge-#{tag}currency-stored-earliest", "the earliest stored day gives the currency, in whatever order they were saved", clear:, stored: [ p(-1, "20", "CAD"), p(-3, "21", "EUR"), p(-2, "22", "GBP") ], provider: [ p(-4, "10", nil) ]
      prices "edge-#{tag}same-currency-kept", "a day in two currencies: only the row in the provider's changes", clear:, stored: [ p(-4, "20", "USD"), p(-3, "21", "EUR") ], provider: [ p(-4, "10", "USD"), p(-3, "11", "EUR"), p(-2, "12", "GBP") ]
      prices "edge-#{tag}limit-below", "the largest price that does not round up to the limit", clear:, exact: true, provider: [ p(-4, "999999999999999.99994999") ]
      prices "edge-#{tag}limit-negative", "a negative price that rounds to the limit", clear:, exact: true, provider: [ p(-4, "-999999999999999.99995") ]
      prices "edge-#{tag}limit-gap", "a price too large that would only fill a gap", clear:, exact: true, start: -2, provider: [ p(-3, "1000000000000000"), p(0, "5") ]
    end
    prices "edge-limit-opening-unused", "a price too large to start from does no harm when no day takes it", exact: true, stored: [ p(-4, "9") ], provider: [ p(-6, "1000000000000000"), p(-3, "5") ]
    prices "edge-limit-opening-used", "the same when the first missing day takes it", exact: true, stored: [ p(-4, "9") ], provider: [ p(-6, "1000000000000000"), p(-2, "5") ]
    prices "edge-seventeen-digits", "a Float of 17 digits", provider: [ p(-4, "123456789012.34565") ]
    [ "BRK.B", "%", "_", "A'B", "0700", "\u00dcBER" ].each_with_index do |ticker, i|
      add "prices-edge-ticker-#{i + 1}", "the ticker #{ticker}", "prices", security: "S", start: -1, end: 0, clear_cache: false,
        securities: [ { id: "S", ticker:, exchange: "XNAS" }, { id: "S2", ticker: "TICK", exchange: "XNAS" } ], stored_prices: [ { security: "S2" }.merge(p(-1, "3")) ], provider: { prices: { ticker => [ p(-1, "5") ], "TICK" => [ p(-1, "6") ] } }
    end
    edge_details
    edge_lookups
    edge_worlds
    [ " full", "full\n", "full snapshot", "SNAPSHOT", ":full", "0" ].each_with_index { |mode, i| add format("mode-edge-%02d", i), "mode #{mode.inspect}", "mode", mode:, provider: nil }
  end

  def edge_details
    fresh = { name: "New", logo_url: "L" }
    blanks = { "tab" => "\t\n\r\v\f", "nel" => "\u0085", "em-space" => "\u2003", "narrow" => "\u202f", "line" => "\u2028\u2029", "ideographic" => "\u3000", "ogham" => "\u1680",
      "zero-width" => "\u200b", "joiner" => "\u2060", "bom" => "\ufeff", "mongolian" => "\u180e", "unit" => "\u001f", "dot" => "." }
    blanks.each do |id, text|
      add "details-edge-#{id}", "a name of #{id} (#{text.inspect.delete('"')})", "details", security: "S1", clear_cache: false, securities: [ security(1, name: text, logo_url: "L0") ], provider: { details: { "T1" => fresh } }
    end
    add "details-edge-empty-answer", "the provider answers with empty text", "details", security: "S1", clear_cache: true, securities: [ security(1, name: "Old", logo_url: "Old") ], provider: { details: { "T1" => { name: "", logo_url: " " } } }
    add "details-edge-neighbour", "another security is not touched", "details", security: "S2", clear_cache: false, securities: [ security(1), security(2) ], provider: { details: { "T1" => fresh, "T2" => fresh.merge(name: "Two") } }
  end

  def edge_lookups
    price = ->(id, name, stored: [], **on) do
      add "price-lookup-edge-#{id}", name, "price_lookup", security: "S1", date_offset: -1, cache: true, securities: [ security(1), security(2) ], stored_prices: stored.map { |s| { security: "S1" }.merge(s) }, provider: { price_on: { "T1" => on[:on] }, exact: true }
    end
    price.("too-large-taken", "a price that does not fit, for a day that is stored: the uniqueness rule comes first", stored: [ p(-3, "5") ], on: p(-3, "1000000000000000"))
    price.("too-large-other-currency", "a price that does not fit, for a day stored in another currency", stored: [ p(-3, "5", "EUR") ], on: p(-3, "1000000000000000"))
    price.("too-large-rounded", "a price that does not fit once rounded", on: p(-1, "999999999999999.99995"))
    price.("widest", "the largest price that fits", on: p(-1, "999999999999999.99994"))
    price.("negative-tie", "a negative tie is stored away from zero", on: p(-1, "-12.00005"))
    price.("negative-tie-stored", "a negative tie equals the stored price", stored: [ p(-3, "-12.0001") ], on: p(-3, "-12.00005"))
    price.("tie-stored-below", "a tie does not equal the price below it", stored: [ p(-3, "12") ], on: p(-3, "12.00005"))
    price.("two-currencies", "the answer's day is stored in two currencies and one is the answer's", stored: [ p(-3, "13", "EUR"), p(-3, "12") ], on: p(-3, "12"))
    price.("two-currencies-differs", "the same with another price in its own currency", stored: [ p(-3, "12", "EUR"), p(-3, "13") ], on: p(-3, "12"))
    price.("stored-zero", "a stored price of zero is used", stored: [ p(-1, "0") ], on: p(-1, "12"))
    price.("zero", "a price of zero is saved", on: p(-1, "0"))
    price.("other-security", "the price of another security is not used", on: p(-1, "12"), stored: [ p(-1, "9").merge(security: "S2") ])
    rate = ->(id, name, stored: [], date: -1, **given) do
      add "rate-lookup-edge-#{id}", name, "rate_lookup", from: "EUR", to: "USD", date_offset: date, cache: true, stored_rates: stored, provider: { rate_on: { "EUR/USD" => given[:on] }, exact: true }
    end
    rate.("zero", "a rate of zero is saved", on: r(-1, "0"))
    rate.("trailing-zeros", "the stored rate is the same number written otherwise", stored: [ x("EUR", "USD", -3, "1.20") ], on: r(-3, "1.2000"))
    rate.("last-digit", "a stored rate that differs in the last digit", stored: [ x("EUR", "USD", -3, "1.2000000000000001") ], on: r(-3, "1.2"))
    rate.("opposite-stored", "the answer's day is stored for the opposite pair", stored: [ x("USD", "EUR", -3, "1.3") ], on: r(-3, "1.2"))
    rate.("other-pair-stored", "the answer is for another pair, which is stored at another rate", stored: [ x("GBP", "CAD", -1, "1.3") ], on: r(-1, "1.2").merge(from: "GBP", to: "CAD"))
    rate.("other-pair-half", "the answer names only another first currency", on: r(-1, "1.2").merge(from: "GBP"))
    rate.("long-ago", "a day before 1970", date: -30_000, on: r(-30_000, "4.03"))
  end

  def edge_worlds
    usd = [ { id: "F", currency: "USD" } ]
    a = { id: "A", family: "F", currency: "USD" }
    eur = { id: "A", family: "F", currency: "EUR" }
    rate = ->(*pairs) { pairs.to_h { |pair| [ pair, weekdays(-50, 0).map { |d| r(d, "1.#{100 + d}") } ] } }
    known = { name: "N", logo_url: "L" }
    { "account" => nil, "full" => false, "snapshot" => false, "full-clear" => true }.each do |scope, clear|
      go = ->(id, name, **input) do
        if clear.nil? then add "account-edge-#{id}", name, "account", account: "A", **input
        else add "all-#{scope}-edge-#{id}", "#{name} (#{scope})", "all", mode: scope.delete_suffix("-clear"), clear_cache: clear, **input
        end
      end
      go.("today", "a foreign account whose only entry is today", families: usd, accounts: [ eur ], entries: [ e("A", 0, "EUR") ], provider: { rates: rate.("EUR/USD") })
      go.("day-ties", "several entries on the oldest day", families: usd, accounts: [ eur ], entries: [ e("A", -4, "GBP"), e("A", -4, "EUR"), e("A", -4, "GBP"), e("A", -4, "USD") ],
        provider: { rates: rate.("EUR/USD", "GBP/EUR", "USD/EUR") })
      go.("oldest-is-foreign", "the oldest entry of a foreign account is in a third currency", families: usd, accounts: [ eur ], entries: [ e("A", -34, "GBP"), e("A", -3, "EUR") ], provider: { rates: rate.("EUR/USD", "GBP/EUR") })
      go.("future-and-past", "entries on both sides of today", families: usd, accounts: [ eur ], entries: [ e("A", 3, "GBP"), e("A", -2, "EUR") ], provider: { rates: rate.("EUR/USD", "GBP/EUR") })
      go.("other-account-only", "the other account of the family needs rates and this one does not", families: usd, accounts: [ a, { id: "B", family: "F", currency: "GBP" } ],
        entries: [ e("A", -3, "USD"), e("B", -9, "CAD") ], provider: { rates: rate.("GBP/USD", "CAD/GBP") })
      go.("both-ways", "a pair and its opposite", families: [ { id: "F", currency: "USD" }, { id: "G", currency: "EUR" } ], accounts: [ eur, { id: "B", family: "G", currency: "USD" } ],
        entries: [ e("A", -3, "USD"), e("B", -6, "EUR") ], provider: { rates: rate.("EUR/USD", "USD/EUR") })
      go.("same-ticker", "one ticker on two exchanges", families: usd, accounts: [ a ], securities: [ security(1), { id: "S2", ticker: "T1", exchange: "XLON" }, { id: "S3", ticker: "T1" } ],
        entries: [ e("A", -3, "USD", "S1"), e("A", -5, "USD", "S2"), e("A", -4, "USD", "S3") ], provider: { prices: { "T1" => [ p(-7, "4.00005"), p(-2, "5") ] }, details: { "T1" => { name: "One", logo_url: "L" } } })
      go.("offline-foreign", "an offline security traded in a foreign currency", families: usd, accounts: [ a ], securities: [ security(1, offline: true, **known), security(2, **known) ],
        entries: [ e("A", -5, "EUR", "S1"), e("A", -3, "USD", "S2") ], provider: { rates: rate.("EUR/USD"), prices: { "T1" => [ p(-5, "4") ], "T2" => [ p(-3, "6", "EUR") ] } })
      go.("too-large-first", "the first security's price does not fit", families: usd, accounts: [ eur ], securities: [ security(1), security(2) ], entries: [ e("A", -2, "EUR", "S1"), e("A", 0, "EUR", "S1") ],
        provider: { exact: true, rates: rate.("EUR/USD"), prices: { "T1" => [ p(-33, "3"), p(-2, "1000000000000000") ], "T2" => [ p(-33, "3") ] }, details: { "T1" => { name: "One", logo_url: "L" } } })
      go.("empty-answers", "the provider has nothing about anything", families: usd, accounts: [ eur ], securities: [ security(1, **known) ], entries: [ e("A", -2, "GBP", "S1") ], provider: {})
      go.("month-end", "31 days before 1 March of a leap year", now: "2028-03-01T00:30:00Z", families: usd, accounts: [ eur ], securities: [ security(1, **known) ], entries: [ e("A", -1, "EUR", "S1") ],
        provider: { rates: { "EUR/USD" => [ r(-33, "1.1"), r(-1, "1.2") ] }, prices: { "T1" => [ p(-33, "8"), p(-1, "9") ] } })
    end
  end

  EDGE_VALUES = {
    rates: %w[0 1 1.5 0.00005 0.0001 1.00005 15731.25 0.0000634 1.0986 7.123456789],
    prices: %w[0 1 -1.00005 1.00005 2.00015 -0.00005 0.00004 100000.00005 -37.5 12.3449 0.0001 999999.99995]
  }.freeze
  EDGE_TIMES = %w[2026-06-15T01:30:00Z 2026-01-01T00:00:00Z 2028-02-29T23:59:59Z 2027-03-01T04:59:00Z 2026-03-08T06:59:00Z 1970-01-02T12:00:00Z 2025-12-31T18:00:00Z].freeze

  def random_edges
    100.times do |i|
      g = Random.new(31_000 + i)
      kind = i.even? ? :rates : :prices
      pick = -> { EDGE_VALUES[kind].sample(random: g) }
      codes = [ [ "USD" ], [ "USD", "EUR", nil ], [ nil ], CURRENCIES ].sample(random: g)
      make = kind == :rates ? ->(d, _codes) { r(d, pick.()) } : ->(d, from) { p(d, pick.(), from.sample(random: g)) }
      start = -g.rand(-2..10)
      last = start + g.rand(-1..12)
      stored = ((start - 1)..2).select { g.rand < 0.45 }.map { |d| make.(d, codes.compact.presence || [ "USD" ]) }
      stored.each { |s| s[:price] = num(s[:price].to_d.round(4)) } if kind == :prices
      provider = Array.new(g.rand(0..9)) { make.(g.rand((start - 8)..2), codes) }
      public_send(kind, format("edge-random-%03d", i), "generated edge #{i}", now: EDGE_TIMES.sample(random: g), start:, last:, stored:, provider:, clear: g.rand < 0.4, unfiltered: g.rand < 0.4, exact: true)
    end
    45.times do |i|
      g = Random.new(32_000 + i)
      families = %w[F G].map { |id| { id:, currency: CURRENCIES.sample(random: g) } }
      accounts = %w[A B C D].first(g.rand(1..4)).map { |id| { id:, family: families.sample(random: g)[:id], currency: CURRENCIES.sample(random: g) } }
      securities = (1..g.rand(0..3)).map { |n| security(n, offline: g.rand < 0.25, **[ {}, { name: "N" }, { logo_url: "L" }, { name: "N", logo_url: "L" }, { name: " ", logo_url: "L" } ].sample(random: g)) }
      entries = Array.new(g.rand(0..9)) { e(accounts.sample(random: g)[:id], [ 1, 0, -1, -2, -4, -7, -29, -30, -31, -32 ].sample(random: g), CURRENCIES.sample(random: g), g.rand < 0.5 ? securities.sample(random: g)&.fetch(:id) : nil) }
      list = ->(kind) { g.rand < 0.15 ? error : (-40..1).select { g.rand < 0.15 }.map { |d| kind == :rates ? r(d, EDGE_VALUES[:rates].sample(random: g)) : p(d, EDGE_VALUES[:prices].sample(random: g), [ "USD", "EUR", nil ].sample(random: g)) } }
      rates = CURRENCIES.permutation(2).to_h { |pair| [ pair.join("/"), list.(:rates) ] }
      prices = securities.to_h { |s| [ s[:ticker], list.(:prices) ] }
      infos = securities.to_h { |s| [ s[:ticker], [ error, { name: nil, logo_url: "https://l" }, { name: "New", logo_url: "https://l" } ].sample(random: g) ] }
      stored_rates = CURRENCIES.permutation(2).select { g.rand < 0.3 }.flat_map { |from, to| (-32..0).select { g.rand < 0.4 }.map { |d| x(from, to, d, EDGE_VALUES[:rates].sample(random: g)) } }
      stored_prices = securities.flat_map { |s| (-32..0).select { g.rand < 0.3 }.map { |d| { security: s[:id] }.merge(p(d, num(EDGE_VALUES[:prices].sample(random: g).to_d.round(4)), CURRENCIES.sample(random: g))) } }
      provider = g.rand < 0.05 ? nil : { rates:, prices:, details: infos, exact: true }
      input = { now: EDGE_TIMES.sample(random: g), families:, accounts:, securities:, entries:, stored_rates:, stored_prices:, provider: }
      if i.even?
        add format("all-edge-random-%02d", i), "generated edge world #{i}", "all", mode: %w[full snapshot].sample(random: g), clear_cache: g.rand < 0.5, **input
      else
        add format("account-edge-random-%02d", i), "generated edge world #{i}", "account", account: accounts.sample(random: g)[:id], **input
      end
    end
  end

  def write
    chosen
    details
    lookups
    worlds
    modes
    random_singles
    random_worlds
    edges
    random_edges
    header = {
      "schema_version" => 1,
      "layer" => "oracle",
      "generated_by" => "bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/market.rb",
      "conventions" => "see spec/market.md, Fixture format"
    }
    lines = header.map { |k, v| "#{k.to_json}: #{v.to_json}" }
    body = @cases.map(&:to_json).join(",\n")
    FIXTURES.join("market_oracle.json").write("{\n#{lines.join(",\n")},\n\"cases\": [\n#{body}\n]\n}\n")
    puts "#{@cases.size} cases: #{@cases.map { |c| c["kind"] }.tally}"
  end

  # Checks that the cases transcribed from the Ruby tests say what Rails does.
  def verify
    cases = JSON.parse(FIXTURES.join("market.json").read)["cases"]
    bad = 0
    cases.each do |c|
      before = { "table_rates" => (c["stored_rates"] || []).size, "table_prices" => (c["stored_prices"] || []).size }
      got = run(c)
      problems = c["expected"].filter_map do |key, want|
        have = case key
        when "grown" then want.to_h { |table, _| [ table, (got[table] || []).size > before.fetch(table) ] }
        when "prices_on" then want.map { |w| w.merge("count" => (got["table_prices"] || []).count { |r| r.values_at("security", "date_offset") == w.values_at("security", "date_offset") }) }
        else got[key] || []
        end
        have = nil if key == "found" && got["found"].nil?
        "#{key}: want #{want}, got #{have}" unless have == want
      end
      puts "#{problems.empty? ? "ok  " : "FAIL"} #{c["id"]} #{problems.join("; ")}"
      bad += 1 unless problems.empty?
    end
    abort "#{bad} of #{cases.size} cases disagree with Rails" if bad > 0
    puts "#{cases.size} cases agree with Rails"
  end
end

oracle = MarketOracle.new
ARGV.include?("verify") ? oracle.verify : oracle.write
