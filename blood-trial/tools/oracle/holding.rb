# Reference data for the Blood `holding` package, produced by the real Ruby code.
#
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/holding.rb            # rewrite fixtures/holding_oracle.json
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/holding.rb verify     # run fixtures/holding.json through Rails and compare
#
# Every case is built in its own transaction, which is rolled back: the database is left as it
# was found. The clock is stopped at TODAY and no exchange-rate or security provider is
# configured, so nothing leaves the machine. The random cases come from fixed seeds: running
# the script twice writes the same file.
require "json"
require "ostruct"
require "active_support/testing/time_helpers"

class HoldingOracle
  include ActiveSupport::Testing::TimeHelpers

  TODAY = Date.new(2026, 6, 15)
  FIXTURES = Rails.root.join("blood-trial/fixtures")
  ERRORS = {
    "Holding::PortfolioCache::SecurityNotFound" => "unknown_security",
    "Money::Currency::UnknownCurrencyError" => "unknown_currency"
  }.freeze

  def initialize
    ExchangeRate.define_singleton_method(:provider) { nil }
    Security.define_singleton_method(:provider) { nil }
    @cases = []
  end

  # --- running one case ------------------------------------------------------

  def run(c)
    result = nil
    travel_to(TODAY.in_time_zone.change(hour: 12)) do
      ActiveRecord::Base.transaction do
        result = begin
          answer(c, build(c))
        rescue *ERRORS.keys.map(&:constantize) => e
          { "error" => ERRORS.fetch(e.class.name) }
        end
        raise ActiveRecord::Rollback
      end
    end
    result
  end

  def day(offset) = TODAY + offset
  def off(date) = (date - TODAY).to_i
  def num(d) = d.nil? ? nil : d.to_d.to_s("F").sub(/\.0\z/, "")

  # Security ids sort the way the case's names do, so "ordered by security id" means the same
  # thing in Postgres and in the port, which uses the names as ids.
  def build(c)
    ExchangeRate.delete_all # the test suite's own rates must not answer (rolled back with the rest)
    account = Family.create!(name: "Oracle", currency: "USD").accounts.create!(
      name: "Oracle", balance: c.dig("account", "balance") || 0, cash_balance: 0,
      currency: c.dig("account", "currency"), accountable: Investment.new
    )
    names = %w[trades prices holdings].flat_map { |k| (c[k] || []).map { |r| r["security"] } }
    names += (c["portfolio"] || []).map { |r| r["security"] }
    names += (c["queries"] || []).map { |r| r["security"] }
    names -= c["unregistered"] || []
    @ids = names.uniq.sort.each_with_index.to_h { |n, i| [ n, format("00000000-0000-4000-8000-%012x", i + 1) ] }
    (c["unregistered"] || []).each { |n| @ids[n] = "ffffffff-0000-4000-8000-000000000000" }
    @names = @ids.invert
    (@ids.keys - (c["unregistered"] || [])).each { |n| Security.create!(id: @ids[n], ticker: "ORACLE-#{n}", name: n) }

    (c["prices"] || []).each do |p|
      Security::Price.create!(security_id: @ids[p["security"]], date: day(p["date_offset"]), price: p["price"].to_d, currency: p["currency"])
    end
    (c["exchange_rates"] || []).each do |r|
      ExchangeRate.create!(from_currency: r["from"], to_currency: r["to"], date: day(r["date_offset"]), rate: r["rate"].to_d)
    end
    (c["other_entries"] || []).each_with_index do |offset, i|
      entryable = i.even? ? Valuation.new(kind: "reconciliation") : Transaction.new
      account.entries.create!(name: "Other", date: day(offset), amount: 1, currency: account.currency, entryable: entryable)
    end
    # The clock is stopped, so the creation order that breaks same-day ties is written out.
    (c["trades"] || []).each_with_index do |t, i|
      trade = Trade.new(security_id: @ids[t["security"]], qty: t["qty"].to_d, price: t["price"].to_d, currency: t["currency"])
      account.entries.create!(
        name: "Trade", date: day(t["date_offset"]), amount: t["qty"].to_d * t["price"].to_d,
        currency: t["currency"], entryable: trade, created_at: Time.current + i.seconds
      )
    end
    (c["holdings"] || []).each do |h|
      # Rows the calculators wrote earlier skip validation (upsert_all), so this does too.
      Holding.new(
        account: account, security_id: @ids[h["security"]], date: day(h["date_offset"]), qty: h["qty"].to_d,
        price: h["price"].to_d, amount: h["amount"].to_d, currency: h["currency"]
      ).save!(validate: false)
    end
    Account.find(account.id)
  end

  def answer(c, account)
    case c["kind"]
    when "forward"
      { "rows" => rows(Holding::ForwardCalculator.new(account).calculate) }
    when "reverse"
      snapshot = Holding::PortfolioSnapshot.new(account).to_h
      # The order of a snapshot's keys is up to Postgres, and it orders the result, so the order
      # that was used is part of the case.
      c["portfolio"] ||= positions(snapshot)
      given = c["portfolio"].to_h { |p| [ @ids[p["security"]], p["qty"].to_d ] }
      calculated = Holding::ReverseCalculator.new(account, portfolio_snapshot: OpenStruct.new(to_h: given)).calculate
      { "rows" => rows(calculated), "snapshot" => positions(snapshot).sort_by { |p| p["security"] } }
    when "snapshot"
      { "snapshot" => positions(Holding::PortfolioSnapshot.new(account).to_h).sort_by { |p| p["security"] } }
    when "prices"
      cache = Holding::PortfolioCache.new(account, use_holdings: c["use_holdings"])
      answers = c["queries"].map do |q|
        begin
          price = cache.get_price(@ids[q["security"]], day(q["date_offset"]), source: q["source"])
          price && { "price" => num(price.price), "currency" => price.currency }
        rescue Holding::PortfolioCache::SecurityNotFound
          { "error" => "unknown_security" }
        end
      end
      { "securities" => cache.get_securities.map { |s| @names[s.id] }, "answers" => answers }
    when "metrics"
      account.holdings.order(:date, :security_id).to_a.then do |all|
        holding = all.find { |h| @names[h.security_id] == c["of"]["security"] && off(h.date) == c["of"]["date_offset"] }
        if (given = c["given_avg_cost"]) # a Ruby test stubs it
          money = Money.new(given["amount"].to_d, given["currency"])
          holding.define_singleton_method(:avg_cost) { money }
        end
        cost = holding.avg_cost
        trend = holding.trend
        percent = trend.percent
        {
          "weight" => num(holding.weight),
          "avg_cost" => { "amount" => num(cost.amount), "currency" => cost.currency.iso_code },
          "trend" => {
            "value" => num(trend.value.amount), "direction" => trend.direction.to_s,
            "percent" => percent.infinite? ? "infinite" : num(percent.to_s)
          }
        }
      end
    end
  end

  def positions(hash) = hash.map { |id, qty| { "security" => @names[id], "qty" => num(qty) } }

  def rows(holdings)
    holdings.map do |h|
      { "security" => @names[h.security_id], "date_offset" => off(h.date), "qty" => num(h.qty),
        "price" => num(h.price), "amount" => num(h.amount), "currency" => h.currency }
    end
  end

  # --- building cases --------------------------------------------------------

  def add(id, name, kind, note: nil, **input)
    c = { "id" => id, "name" => name, "source" => "tools/oracle/holding.rb", "kind" => kind }
    c["note"] = note if note
    c["account"] = { "currency" => input.delete(:currency) || "USD", "balance" => (input.delete(:balance) || "0") }
    c.merge!(input.deep_stringify_keys)
    raise "duplicate id #{id}" if @cases.any? { |x| x["id"] == id }
    c["expected"] = run(c)
    @cases << c
  end

  def t(security, date_offset, qty, price, currency = "USD") = { security:, date_offset:, qty:, price:, currency: }
  def p(security, date_offset, price, currency = "USD") = { security:, date_offset:, price:, currency: }
  def h(security, date_offset, qty, price, currency = "USD", amount: nil)
    { security:, date_offset:, qty:, price:, amount: amount || num((qty.to_d * price.to_d).round(4)), currency: }
  end
  def x(from, to, date_offset, rate) = { from:, to:, date_offset:, rate: }
  def q(security, date_offset, source = nil) = { security:, date_offset:, source: }

  def chosen
    # Boundary dates
    add "fwd-empty", "an account with nothing in it", "forward"
    add "fwd-only-other-entries", "entries but no trades", "forward", other_entries: [ -5, -2 ], prices: [ p("A", -1, "5") ]
    add "fwd-trade-today", "a trade today starts the range yesterday", "forward", trades: [ t("A", 0, "2", "10") ]
    add "fwd-trade-tomorrow", "a trade tomorrow starts the range today", "forward", trades: [ t("A", 1, "2", "10") ], prices: [ p("A", 0, "9") ]
    add "fwd-trade-future", "a trade two days ahead leaves no days", "forward", trades: [ t("A", 2, "2", "10") ], prices: [ p("A", 0, "9") ]
    add "fwd-future-trade-ignored", "a future trade adds its security but not its quantity", "forward",
      trades: [ t("A", -1, "1", "10"), t("B", 3, "5", "20") ], prices: [ p("B", -1, "19"), p("A", 0, "11") ]
    add "fwd-other-entry-earlier", "the first entry of any kind sets the first day", "forward",
      other_entries: [ -6 ], trades: [ t("A", -2, "3", "10") ], prices: [ p("A", -7, "8"), p("A", -8, "7") ]
    add "fwd-price-before-range", "prices before the first day are not carried in", "forward",
      trades: [ t("A", -2, "3", "10") ], prices: [ p("A", -4, "8"), p("A", -5, "7") ]
    add "fwd-price-after-today", "prices after today are ignored", "forward", trades: [ t("A", -1, "3", "10") ], prices: [ p("A", 1, "99") ]

    # Gaps
    add "fwd-gap", "missing days repeat the row before", "forward", trades: [ t("A", -5, "3", "10") ], prices: [ p("A", -3, "12") ]
    add "fwd-late-first-price", "a security has no rows before its first price", "forward",
      other_entries: [ -6 ], trades: [ t("A", -5, "1", "10"), t("B", -2, "1", "20") ]
    add "fwd-group-order", "securities come out by the first day they have a price", "forward",
      trades: [ t("A", -2, "1", "10"), t("B", -1, "1", "20"), t("C", -1, "1", "30") ], prices: [ p("C", -3, "29"), p("B", -3, "19") ]

    # Quantities
    add "fwd-oversold", "selling more than is held goes negative", "forward", trades: [ t("A", -3, "1", "10"), t("A", -2, "-4", "11") ]
    add "fwd-sold-out", "a sold-out security keeps zero rows", "forward", trades: [ t("A", -3, "4", "10"), t("A", -1, "-4", "11") ]
    add "fwd-zero-qty-trade", "a trade of nothing", "forward", trades: [ t("A", -1, "0", "10") ]
    add "fwd-zero-price", "a price of zero is a price", "forward", trades: [ t("A", -2, "4", "0") ], prices: [ p("A", 0, "0") ]
    add "fwd-same-day-trades", "same-day trades all count, the first one prices the day", "forward",
      trades: [ t("A", -1, "4", "10"), t("A", -1, "-1", "12"), t("A", -1, "2.5", "11") ]
    add "fwd-same-day-order", "same-day trades order securities by creation", "forward",
      trades: [ t("B", -1, "1", "10"), t("A", -1, "1", "12"), t("C", -2, "1", "11") ]

    # Rounding
    add "fwd-amount-tie-up", "an amount halfway between two stored values rounds away from zero", "forward", trades: [ t("A", 0, "0.5", "0.0001"), t("B", 0, "0.5", "0.0003") ]
    add "fwd-amount-tie-negative", "a negative tie also rounds away from zero", "forward", trades: [ t("A", 0, "-0.5", "0.0001"), t("B", 0, "-0.5", "0.0003") ]
    add "fwd-amount-below-tie", "just below a tie", "forward", trades: [ t("A", 0, "0.4999", "0.0001"), t("B", 0, "0.0333", "0.0333") ]
    add "fwd-price-tie", "a converted price rounds before it is multiplied", "forward",
      trades: [ t("A", 0, "1000", "0.0001", "EUR"), t("B", 0, "1000", "0.0003", "EUR") ], exchange_rates: [ x("EUR", "USD", 0, "0.5") ]
    add "fwd-large", "amounts near the top of the column", "forward", trades: [ t("A", -1, "98765432.1234", "1234567.8912"), t("B", -1, "999999999999999", "1") ]
    add "fwd-long-rate", "a rate with many decimals", "forward",
      trades: [ t("A", 0, "7.7777", "123.4567", "EUR") ], exchange_rates: [ x("EUR", "USD", 0, "1.234567890123456789") ]

    # Currencies
    add "fwd-rate-of-today", "every day is converted at today's rate, not its own", "forward",
      trades: [ t("A", -2, "10", "100", "EUR") ], prices: [ p("A", -1, "110", "EUR") ],
      exchange_rates: [ x("EUR", "USD", -2, "2"), x("EUR", "USD", -1, "3"), x("EUR", "USD", 0, "1.1") ]
    add "fwd-no-rate-today", "a rate for another day is not used", "forward",
      trades: [ t("A", -2, "10", "100", "EUR") ], exchange_rates: [ x("EUR", "USD", -2, "2"), x("EUR", "USD", -1, "3") ]
    add "fwd-inverse-rate", "the inverse rate is not used", "forward", trades: [ t("A", -1, "10", "100", "EUR") ], exchange_rates: [ x("USD", "EUR", 0, "0.5") ]
    add "fwd-zero-rate", "a stored rate of zero is used", "forward", trades: [ t("A", -1, "10", "100", "EUR") ], exchange_rates: [ x("EUR", "USD", 0, "0") ]
    add "fwd-mixed-currencies", "each price is converted from its own currency", "forward", currency: "EUR",
      trades: [ t("A", -3, "10", "100", "USD"), t("A", -1, "-2", "90", "EUR"), t("B", -2, "1", "15000", "JPY") ],
      prices: [ p("A", -2, "105.5", "GBP"), p("B", -1, "101.25", "USD") ],
      exchange_rates: [ x("USD", "EUR", 0, "0.9137"), x("JPY", "EUR", 0, "0.0061"), x("GBP", "EUR", 0, "1.1733") ]
    add "fwd-lowercase-currency", "codes are matched without regard to case", "forward", currency: "USD", trades: [ t("A", -1, "10", "100", "usd") ]
    add "fwd-unknown-currency", "a currency missing from the table", "forward", trades: [ t("A", -1, "10", "100", "ZZZ") ]

    # Sources
    add "fwd-market-over-trade", "a market price beats the trade price of the same day", "forward", trades: [ t("A", -1, "10", "100") ], prices: [ p("A", -1, "101") ]
    add "fwd-ignores-holdings", "stored holdings mean nothing going forward", "forward", trades: [ t("A", -1, "10", "100") ], holdings: [ h("A", 0, "99", "77"), h("B", 0, "1", "1") ]
    add "fwd-two-market-currencies", "two market prices on one day in two currencies", "forward",
      note: "Ruby takes whichever row Postgres returns first; this is the order observed.",
      trades: [ t("A", -1, "10", "100") ], prices: [ p("A", 0, "50", "EUR"), p("A", 0, "60", "USD") ], exchange_rates: [ x("EUR", "USD", 0, "1.5") ]

    # Reverse
    add "rev-empty", "an account with nothing in it", "reverse"
    add "rev-holding-only", "a holding today and no trades", "reverse", holdings: [ h("A", 0, "10", "100") ]
    add "rev-holding-only-prices", "history before today comes from market prices", "reverse",
      other_entries: [ -4 ], holdings: [ h("A", 0, "10", "100") ], prices: [ p("A", -3, "90"), p("A", 0, "999") ]
    add "rev-no-holding-today", "without a holding today the last known day is carried to today", "reverse",
      trades: [ t("A", -3, "10", "100"), t("A", 0, "5", "120") ], prices: [ p("A", -1, "110"), p("A", 0, "130") ]
    add "rev-stale-holding", "a holding from an earlier day still gives today's quantity", "reverse",
      trades: [ t("A", -3, "10", "100") ], holdings: [ h("A", -1, "12", "111") ], prices: [ p("A", 0, "130") ]
    add "rev-stale-holding-traded-since", "trades after a stale holding are undone from it", "reverse",
      trades: [ t("A", -4, "10", "100"), t("A", -1, "5", "110") ], holdings: [ h("A", -2, "10", "105") ]
    add "rev-missing-buys", "trades that do not add up to the holding leave a remainder", "reverse",
      trades: [ t("A", -2, "4", "100") ], holdings: [ h("A", 0, "10", "105") ], other_entries: [ -5 ], prices: [ p("A", -5, "80") ]
    add "rev-negative-history", "undoing too many buys goes negative", "reverse", trades: [ t("A", -2, "14", "100") ],
      holdings: [ h("A", 0, "10", "105") ], prices: [ p("A", -3, "95") ]
    add "rev-trade-today", "today's trade is undone for yesterday", "reverse", trades: [ t("A", 0, "4", "100") ], holdings: [ h("A", 0, "10", "105") ], prices: [ p("A", -1, "99") ]
    add "rev-future-trade", "a future trade is not undone", "reverse", trades: [ t("A", -1, "4", "100"), t("A", 2, "3", "100") ], holdings: [ h("A", 0, "10", "105") ]
    add "rev-future-holding", "a holding dated in the future is the snapshot but prices nothing", "reverse",
      trades: [ t("A", -1, "4", "100") ], holdings: [ h("A", 0, "10", "105"), h("A", 2, "20", "106") ]
    add "rev-source-order", "market beats trade beats holding before today", "reverse",
      trades: [ t("A", -3, "1", "10"), t("A", -2, "1", "20") ], prices: [ p("A", -3, "11") ],
      holdings: [ h("A", -3, "1", "12"), h("A", -2, "2", "22"), h("A", -1, "2", "32"), h("A", 0, "2", "42") ]
    add "rev-holding-currency", "a holding price is converted too", "reverse", currency: "EUR",
      trades: [ t("A", -1, "3", "10") ], holdings: [ h("A", 0, "3", "11.1111") ], exchange_rates: [ x("USD", "EUR", 0, "0.9") ]
    add "rev-two-holding-currencies", "two holdings of one security today in two currencies", "reverse",
      note: "Ruby takes whichever rows Postgres returns first; this is the order observed.",
      holdings: [ h("A", 0, "3", "11"), h("A", 0, "4", "12", "EUR") ]
    add "rev-order-holdings-only", "securities known only from holdings follow in id order", "reverse",
      trades: [ t("C", -1, "3", "10") ], holdings: [ h("D", 0, "1", "1"), h("B", 0, "2", "2"), h("A", 0, "3", "3"), h("C", 0, "4", "4") ]
    add "rev-given-portfolio", "the portfolio passed in wins over the holdings", "reverse",
      trades: [ t("A", -1, "3", "10") ], holdings: [ h("A", 0, "3", "11") ], portfolio: [ { security: "A", qty: "50.5" } ]
    add "rev-portfolio-misses-traded", "a traded security missing from the portfolio appears when its trade is undone", "reverse",
      trades: [ t("A", -1, "3", "10"), t("B", -2, "2", "20") ], holdings: [ h("A", 0, "3", "11"), h("B", 0, "2", "21") ],
      prices: [ p("B", -3, "19"), p("B", -1, "18") ], portfolio: [ { security: "A", qty: "3" } ]
    add "rev-portfolio-misses-two", "two missing securities join in the order of that day's trades", "reverse",
      trades: [ t("A", -3, "1", "10"), t("C", -1, "3", "10"), t("B", -1, "2", "20") ], holdings: [ h("A", 0, "1", "11") ],
      prices: [ p("B", -2, "19"), p("C", -2, "18") ], portfolio: [ { security: "A", qty: "1" } ]
    add "rev-unknown-security", "a portfolio naming a security with no trade or holding", "reverse", portfolio: [ { security: "A", qty: "1" } ]
    add "rev-unknown-security-no-days", "the same with no days to calculate", "reverse", other_entries: [ 3 ], portfolio: [ { security: "A", qty: "1" } ]
    add "rev-rounding", "amounts and prices round as they do forward", "reverse",
      trades: [ t("A", -1, "0.25", "0.0003", "EUR") ], holdings: [ h("A", 0, "0.5", "0.0003", "EUR") ], exchange_rates: [ x("EUR", "USD", 0, "1.5") ]

    # Snapshot
    add "snap-empty", "nothing", "snapshot"
    add "snap-trades-only", "traded securities start at zero", "snapshot", trades: [ t("B", -1, "3", "10"), t("A", -1, "3", "10"), t("B", 0, "1", "1") ]
    add "snap-latest", "the latest holding wins whatever the insertion order", "snapshot",
      holdings: [ h("A", -1, "2", "1"), h("A", 0, "3", "1"), h("A", -5, "9", "1"), h("B", -9, "0.0001", "1") ]
    add "snap-zero-latest", "a latest holding of zero counts", "snapshot", trades: [ t("A", -3, "3", "10") ], holdings: [ h("A", -2, "3", "1"), h("A", -1, "0", "1") ]
    add "snap-future", "a future holding is the latest", "snapshot", holdings: [ h("A", 0, "2", "1"), h("A", 4, "3", "1") ]

    # Price cache
    grid = ->(names) { names.product([ -3, -2, -1, 0, 1 ], [ nil, "db", "trade", "holding" ]).map { |n, d, s| q(n, d, s) } }
    book = {
      trades: [ t("A", -2, "1", "20"), t("A", -1, "1", "21"), t("A", -1, "1", "22"), t("A", 1, "1", "23") ],
      prices: [ p("A", -3, "10"), p("A", -2, "11"), p("A", 1, "12"), p("A", -4, "9") ],
      holdings: [ h("A", -3, "1", "30"), h("A", -1, "1", "31"), h("A", 0, "1", "32"), h("B", 0, "1", "40"), h("B", 1, "1", "41") ]
    }
    add "price-grid-with-holdings", "every source on every day", "prices", use_holdings: true, queries: grid.(%w[A B]), **book
    add "price-grid-without-holdings", "holdings left out", "prices", use_holdings: false, queries: grid.(%w[A B]), **book
    add "price-unknown-security", "a security the account never had", "prices", use_holdings: true, queries: [ q("Z", 0) ], unregistered: [ "Z" ]
    add "price-converted", "prices come back in the account currency", "prices", currency: "EUR", use_holdings: true, queries: grid.(%w[A B]),
      exchange_rates: [ x("USD", "EUR", 0, "0.87655"), x("USD", "EUR", -3, "7") ], **book
    add "price-securities-order", "securities by first trade, then by first holding", "prices", use_holdings: true, queries: [ q("A", 0) ],
      trades: [ t("C", -1, "1", "1"), t("B", -2, "1", "1") ], holdings: [ h("A", 0, "1", "1"), h("D", -1, "1", "1"), h("B", -3, "1", "1") ]

    # Weight, average cost, trend
    of = { security: "A", date_offset: 0 }
    add "met-no-trades", "without buys the cost is the holding's own price", "metrics", of:, balance: "1000", holdings: [ h("A", 0, "3", "33.3333") ]
    add "met-zero-amount", "a holding of nothing", "metrics", of:, balance: "1000", holdings: [ h("A", 0, "0", "33.3333") ]
    add "met-zero-balance", "a zero balance gives a weight of 1", "metrics", of:, balance: "0", holdings: [ h("A", 0, "3", "10") ]
    add "met-zero-both", "zero amount and zero balance", "metrics", of:, balance: "0", holdings: [ h("A", 0, "0", "0") ]
    add "met-negative-balance", "a negative balance", "metrics", of:, balance: "-300", holdings: [ h("A", 0, "3", "10") ]
    add "met-zero-cost", "shares that cost nothing", "metrics", of:, balance: "300", trades: [ t("A", -1, "3", "0") ], holdings: [ h("A", 0, "3", "10") ]
    add "met-unweighted", "the average ignores quantities", "metrics", of:, balance: "300",
      trades: [ t("A", -2, "1000", "10"), t("A", -1, "1", "40") ], holdings: [ h("A", 0, "1001", "20") ]
    add "met-sells-ignored", "sells and empty trades are not costs", "metrics", of:, balance: "300",
      trades: [ t("A", -2, "10", "10"), t("A", -1, "-1", "40"), t("A", -1, "0", "70"), t("B", -1, "1", "99") ], holdings: [ h("A", 0, "9", "20") ]
    add "met-later-trades", "trades after the holding's day are not costs", "metrics", of: { security: "A", date_offset: -1 }, balance: "300",
      trades: [ t("A", -2, "10", "10"), t("A", -1, "1", "20"), t("A", 0, "1", "90") ], holdings: [ h("A", -1, "11", "20") ]
    add "met-repeating", "an average that does not end", "metrics", of:, balance: "7",
      trades: [ t("A", -3, "1", "10"), t("A", -2, "1", "10"), t("A", -1, "1", "11") ], holdings: [ h("A", 0, "3", "10.3333") ]
    add "met-small-average", "small prices keep more places", "metrics", of:, balance: "7",
      trades: [ t("A", -3, "1", "0.0001"), t("A", -2, "1", "0.0001"), t("A", -1, "1", "0.0002") ], holdings: [ h("A", 0, "3", "0.0002") ]
    add "met-large-average", "large prices keep fewer", "metrics", of:, balance: "7",
      trades: [ t("A", -3, "1", "700000"), t("A", -2, "1", "700000.0001"), t("A", -1, "1", "600000") ], holdings: [ h("A", 0, "3", "650000") ]
    three = ->(*prices) { prices.each_with_index.map { |price, i| t("A", i - 3, "1", price) } }
    add "met-average-equal-lead", "a total and a count that start with the same digit", "metrics", of:, balance: "7",
      trades: three.("1", "1", "1.1"), holdings: [ h("A", 0, "3", "1") ]
    add "met-average-ten-thousand", "a total of exactly 10000", "metrics", of:, balance: "7",
      trades: three.("3333", "3333", "3334"), holdings: [ h("A", 0, "3", "3333") ]
    add "met-average-long-rate", "a rate with many decimals keeps them all", "metrics", of:, balance: "7",
      trades: [ t("A", -1, "1", "10.0001", "EUR") ], holdings: [ h("A", 0, "3", "10") ], exchange_rates: [ x("EUR", "USD", -1, "1.2345678901234567891") ]
    add "met-rate-of-trade-day", "costs are converted at each trade day's rate", "metrics", of:, balance: "300",
      trades: [ t("A", -2, "1", "10", "EUR"), t("A", -1, "1", "10", "EUR") ], holdings: [ h("A", 0, "2", "20") ],
      exchange_rates: [ x("EUR", "USD", -2, "1.5"), x("EUR", "USD", 0, "9") ]
    add "met-foreign-holding", "the cost keeps the holding's currency label after conversion to the account's", "metrics", of:, balance: "300",
      trades: [ t("A", -2, "1", "10", "EUR") ], holdings: [ h("A", 0, "2", "20", "EUR") ], exchange_rates: [ x("EUR", "USD", -2, "1.5") ]
    add "met-percent-tie", "a percentage halfway between two tenths", "metrics", of:, balance: "300", trades: [ t("A", -1, "1", "2000") ], holdings: [ h("A", 0, "1", "2005") ]
    add "met-percent-negative-tie", "a negative one", "metrics", of:, balance: "300", trades: [ t("A", -1, "1", "2000") ], holdings: [ h("A", 0, "1", "1995") ]
  end

  CURRENCIES = %w[USD USD USD EUR JPY GBP].freeze

  def random_input(r, with_holdings:)
    amount = ->(whole) { r.rand(4).zero? ? r.rand(1..whole).to_s : num(BigDecimal(r.rand(1..whole * 10_000)) / 10_000) }
    names = %w[A B C D].first(r.rand(1..4))
    currency = CURRENCIES.sample(random: r)
    trades = Array.new(r.rand(0..9)) do
      qty = amount.(50)
      t(names.sample(random: r), r.rand(-9..1), r.rand(3).zero? ? "-#{qty}" : qty, amount.(400), CURRENCIES.sample(random: r))
    end
    coverage = [ 0.2, 0.5, 0.9 ].sample(random: r)
    prices = names.product((-10..1).to_a).select { r.rand < coverage }.map { |n, d| p(n, d, amount.(400), CURRENCIES.sample(random: r)) }
    rates = CURRENCIES.uniq.permutation(2).to_a.product([ -3, -2, -1, 0 ]).select { r.rand < 0.6 }.map do |(from, to), d|
      x(from, to, d, num(BigDecimal(r.rand(1..30_000)) / 10_000))
    end
    input = { currency:, balance: amount.(90_000), trades:, prices:, exchange_rates: rates }
    input[:other_entries] = Array.new(r.rand(1..2)) { r.rand(-10..0) }.uniq if r.rand(3).zero?
    if with_holdings
      days = r.rand(2).zero? ? [ 0 ] : [ -4, -1, 0 ].sample(r.rand(1..3), random: r)
      input[:holdings] = names.product(days).select { r.rand < 0.85 }.map { |n, d| h(n, d, amount.(80), amount.(400), CURRENCIES.sample(random: r)) }
    end
    input
  end

  def random
    60.times { |i| add format("fwd-random-%02d", i), "generated ledger #{i}", "forward", **random_input(Random.new(1000 + i), with_holdings: false) }
    60.times { |i| add format("rev-random-%02d", i), "generated ledger #{i}", "reverse", **random_input(Random.new(2000 + i), with_holdings: true) }
    20.times do |i|
      r = Random.new(3000 + i)
      queries = %w[A B C D].first(3).product((-10..1).to_a, [ nil, "db", "trade", "holding" ]).select { r.rand < 0.3 }.map { |n, d, s| q(n, d, s) }
      add format("price-random-%02d", i), "generated ledger #{i}", "prices", use_holdings: i.even?, queries:, **random_input(r, with_holdings: true)
    end
    40.times do |i|
      r = Random.new(4000 + i)
      input = random_input(r, with_holdings: true)
      input[:holdings] << h("A", 0, "12.5", "101.01", CURRENCIES.sample(random: r)) if input[:holdings].empty?
      of = input[:holdings].sample(random: r)
      add format("met-random-%02d", i), "generated ledger #{i}", "metrics", of: of.slice(:security, :date_offset), **input
    end
  end

  def write
    chosen
    random
    header = {
      "schema_version" => 1,
      "layer" => "oracle",
      "generated_by" => "bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/holding.rb",
      "conventions" => "date_offset is days from today; decimals are strings; trades are in creation order; security names sort as their ids do"
    }
    lines = header.map { |k, v| "#{k.to_json}: #{v.to_json}" }
    body = @cases.map(&:to_json).join(",\n")
    FIXTURES.join("holding_oracle.json").write("{\n#{lines.join(",\n")},\n\"cases\": [\n#{body}\n]\n}\n")
    puts "#{@cases.size} cases: #{@cases.map { |c| c["kind"] }.tally}, #{@cases.sum { |c| (c.dig("expected", "rows") || []).size }} rows"
  end

  # Checks that the cases transcribed from the Ruby tests say what Rails does.
  def verify
    cases = JSON.parse(FIXTURES.join("holding.json").read)["cases"]
    bad = 0
    cases.each do |c|
      want = c["expected"]
      got = run(c.deep_dup)
      problems = []
      problems << "row count #{got["rows"].size}" if want["row_count"] && got["rows"].size != want["row_count"]
      (want["rows"] || []).each do |w|
        g = got["rows"].find { |r| r.values_at("security", "date_offset") == w.values_at("security", "date_offset") }
        problems << "#{w} but #{g}" unless g && w.all? { |k, v| k == "security" || k == "date_offset" ? true : g[k].to_d == v.to_d }
      end
      problems << "snapshot #{got["snapshot"]}" if c["kind"] == "snapshot" && got["snapshot"] != want["snapshot"]
      problems << "answers #{got["answers"]}" if want["answers"] && got["answers"] != want["answers"]
      if c["kind"] == "metrics"
        problems << "weight #{got["weight"]}" if want["weight"] && (got["weight"].to_d - want["weight"].to_d).abs > 0.001
        problems << "avg_cost #{got["avg_cost"]}" if want["avg_cost"] && got["avg_cost"] != want["avg_cost"]
        problems << "trend #{got["trend"]}" if want["trend"] && got["trend"] != want["trend"]
      end
      puts "#{problems.empty? ? "ok  " : "FAIL"} #{c["id"]} #{problems.join("; ")}"
      bad += 1 unless problems.empty?
    end
    abort "#{bad} of #{cases.size} cases disagree with Rails" if bad > 0
    puts "#{cases.size} cases agree with Rails"
  end
end

oracle = HoldingOracle.new
ARGV.include?("verify") ? oracle.verify : oracle.write
