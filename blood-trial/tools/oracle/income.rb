# Reference data for the Blood `income` package, produced by the real Ruby code.
#
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/income.rb            # rewrite fixtures/income_oracle.json
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/income.rb verify     # run fixtures/income.json through Rails and compare
#
# Every case is built from emptied tables in its own transaction, which is rolled back: the
# database is left as it was found. The clock is stopped at TODAY and no exchange-rate provider
# is configured. The random cases come from fixed seeds and every list is reported in a defined
# order, so running the script twice writes the same file.
require "json"
require "active_support/testing/time_helpers"

class IncomeOracle
  include ActiveSupport::Testing::TimeHelpers

  TODAY = Date.new(2026, 6, 15)
  FIXTURES = Rails.root.join("blood-trial/fixtures")
  SCRIPT = "tools/oracle/income.rb"
  # The id a parent has that is not (or no longer) in the table.
  GONE = "ffffffff-0000-4000-8000-000000000000"

  def initialize
    ExchangeRate.define_singleton_method(:provider) { nil }
    @cases = []
  end

  # --- running one case ------------------------------------------------------

  def run(c)
    result = nil
    travel_to(TODAY.in_time_zone.change(hour: 12)) do
      ActiveRecord::Base.transaction do
        sql("TRUNCATE exchange_rates, entries, transactions, categories, accounts, budget_categories CASCADE")
        build(c)
        result = c["kind"] == "statement" ? c["asks"].map { |a| ask(a) } : send("answer_#{c["kind"]}", c)
        raise ActiveRecord::Rollback
      end
    end
    result
  end

  def sql(text) = ActiveRecord::Base.connection.execute(text)
  def quote(value) = ActiveRecord::Base.connection.quote(value)

  # A number as decimal text. A Float is written the way `Money.new` reads it: its shortest text.
  def num(n) = (n.is_a?(Float) ? BigDecimal(n.to_s) : n.to_d).to_s("F").sub(/\.0\z/, "")

  def build(c)
    @family = Family.create!(name: "Oracle")
    @family.update_columns(currency: c["currency"]) if c["currency"]
    others = nil
    @ids = {}
    @names = {}
    (c["categories"] || []).each_with_index { |k, i| @ids[k["id"]] = format("00000000-0000-4000-8000-%012x", i + 1) }
    # Rows no check has seen, as they may be in the database: some cases want ones that the model refuses.
    (c["categories"] || []).each_with_index do |k, i|
      family = k["foreign"] ? (others ||= Family.create!(name: "Others")) : @family
      parent = k["parent"] && parent_id(k["parent"])
      sql(<<~SQL)
        INSERT INTO categories (id, name, color, family_id, parent_id, classification, lucide_icon, created_at, updated_at)
        VALUES (#{[ @ids[k["id"]], k["name"] || k["id"], k["color"] || "#6172F3", family.id, parent, k["classification"] || "expense", k["icon"] || "shapes" ].map { |v| quote(v) }.join(", ")},
                now() + interval '#{i} seconds', now())
      SQL
    end
    @names.merge!(@ids.invert)
    # The rate's own text, so that PostgreSQL keeps as many places as the case writes.
    (c["exchange_rates"] || []).each do |r|
      sql("INSERT INTO exchange_rates (from_currency, to_currency, date, rate, created_at, updated_at) VALUES (#{[ r["from"], r["to"], r["date"] ].map { |v| quote(v) }.join(", ")}, #{r["rate"]}, now(), now())")
    end
    accounts = Hash.new do |h, status|
      h[status] = @family.accounts.create!(name: status, balance: 0, currency: @family.currency, accountable: Depository.new).tap { |a| a.update_columns(status: status) }
    end
    @transactions = (c["transactions"] || []).map do |t|
      transaction = Transaction.new(category_id: @ids[t["category"]], kind: t["kind"] || "standard")
      entry = accounts[t["status"] || "active"].entries.new(
        name: "T", date: t["date"], amount: t["amount"].to_d, currency: t["currency"], entryable: transaction,
        excluded: t.key?("excluded") ? t["excluded"] : false
      )
      entry.save!(validate: false) # a missing currency is refused by the model, not by the table
      transaction
    end
  end

  def parent_id(name)
    @ids[name] || GONE.tap { |id| @names[id] = name }
  end

  # --- what is asked of a statement --------------------------------------------

  def ask(a)
    statement = IncomeStatement.new(Family.find(@family.id))
    case a["ask"]
    when "totals"
      t = statement.totals
      { "count" => t.transactions_count, "income" => num(t.income_money.amount), "expense" => num(t.expense_money.amount) }
    when "period"
      period = Period.custom(start_date: Date.parse(a["start"]), end_date: Date.parse(a["end"]))
      t = statement.public_send("#{a["classification"]}_totals", period: period)
      raise "classification" unless t.classification == a["classification"] && t.currency == @family.currency
      rows = t.category_totals.map { |ct| { "category" => @names[ct.category.id], "total" => num(ct.total), "weight" => num(ct.weight) } }
      { "total" => num(t.total), "categories" => rows }
    when "statistics"
      row = ->(s) { { "classification" => s.classification, "median" => num(s.median), "average" => num(s.avg) } }
      family = statement.send(:family_stats, interval: a["interval"]).map(&row)
      categories = statement.send(:category_stats, interval: a["interval"]).map { |s| { "category" => @names[s.category_id] }.merge(row.(s)) }
      { "family" => family.sort_by { |r| r["classification"] }, "categories" => categories.sort_by { |r| [ r["category"].to_s, r["classification"] ] } }
    when "median", "average"
      num(figure(statement, a["ask"], a, a["interval"]))
    when "medians_differ" # the only claim of one Ruby test
      figure(statement, "median", a, "month") != figure(statement, "median", a, "week")
    end
  rescue Money::Currency::UnknownCurrencyError
    { "error" => "unknown_currency" }
  rescue ActiveRecord::StatementInvalid => e
    raise unless e.cause.is_a?(PG::InvalidParameterValue)
    { "error" => "unknown_interval" }
  end

  def figure(statement, which, a, interval)
    method = "#{which == "median" ? "median" : "avg"}_#{a["classification"]}"
    return statement.public_send(method, interval: interval) unless a.key?("category")
    category = a["category"] ? Category.find(@ids.fetch(a["category"])) : @family.categories.uncategorized
    statement.public_send(method, interval: interval, category: category)
  end

  # --- categories --------------------------------------------------------------

  def attributes(k)
    { "name" => k.name, "color" => k.color, "icon" => k.lucide_icon, "classification" => k.classification, "parent" => @names[k.parent_id] }
  end

  # Creates a category, or changes the one that has the same id.
  def answer_save(c)
    s = c["save"]
    category = @ids[s["id"]] ? @family.categories.find(@ids[s["id"]]) : @family.categories.new
    category.assign_attributes(name: s["name"], color: s["color"], lucide_icon: s["icon"], classification: s["classification"], parent_id: s["parent"] && parent_id(s["parent"]))
    category.save!
    { "saved" => attributes(category.reload) }
  rescue ActiveRecord::RecordInvalid => e
    { "message" => e.message }
  end

  def answer_bootstrap(_)
    @family.categories.bootstrap!
    old = @names.keys
    { "added" => @family.categories.order(:created_at, :id).reject { |k| old.include?(k.id) }.sort_by { |k| default_names.index(k.name) }.map { |k| attributes(k).except("parent") } }
  end

  def default_names = Category.send(:default_categories).map(&:first)

  def answer_replace(c)
    @family.categories.find(@ids.fetch(c["remove"])).replace_and_destroy!(c["replacement"] && @family.categories.find(@ids.fetch(c["replacement"])))
    {
      "categories" => @family.categories.order(:id).map { |k| { "id" => @names[k.id], "parent" => @names[k.parent_id] } },
      "transactions" => @transactions.map { |t| @names[t.reload.category_id] }
    }
  end

  def answer_constants(_)
    u = Category.uncategorized
    {
      "colors" => Category::COLORS, "icons" => Category.icon_codes,
      "uncategorized" => attributes(u).except("parent"),
      "transfer_color" => Category::TRANSFER_COLOR, "payment_color" => Category::PAYMENT_COLOR, "trade_color" => Category::TRADE_COLOR,
      "blank" => attributes(Category.new).slice("color", "icon", "classification")
    }
  end

  # --- building cases ------------------------------------------------------------

  def add(id, name, kind, **input)
    c = { "id" => id, "name" => name, "source" => SCRIPT, "kind" => kind }.merge(input.deep_stringify_keys)
    raise "duplicate id #{id}" if @cases.any? { |x| x["id"] == id }
    answers = run(c)
    if kind == "statement"
      c["asks"] = c["asks"].zip(answers).map { |a, e| a.merge("expected" => e) }
    else
      c["expected"] = answers
    end
    @cases << c
  end

  ALL = { start: "1900-01-01", end: "2100-12-31" }.freeze

  # Everything there is to ask, by month unless told otherwise.
  def everything(intervals: %w[month], periods: [ ALL ])
    [ { ask: "totals" } ] +
      periods.product(%w[expense income]).map { |p, k| { ask: "period", classification: k, **p } } +
      intervals.map { |i| { ask: "statistics", interval: i } }
  end

  def st(id, name, transactions, asks: everything, **rest) = add(id, name, "statement", **rest, transactions: transactions, asks: asks)

  def t(date, amount, category = nil, currency = "USD", **rest) = { date:, amount:, currency:, category:, **rest }
  def k(id, parent = nil, classification = "expense", **rest) = { id:, parent:, classification:, **rest }
  def x(from, to, date, rate) = { from:, to:, date:, rate: }

  TREE = [ { id: "food" }, { id: "groceries", parent: "food" }, { id: "dining", parent: "food" }, { id: "rent" }, { id: "salary", classification: "income" }, { id: "bonus", parent: "salary", classification: "income" } ].freeze

  def chosen
    st "empty", "no transactions, no categories", []
    st "empty-tree", "categories without transactions", [], categories: TREE
    st "one", "one uncategorised expense", [ t("2026-06-01", "10") ], categories: TREE
    st "zero", "an amount of zero is an expense", [ t("2026-06-01", "0", "food") ], categories: TREE
    st "smallest", "the smallest amounts", [ t("2026-06-01", "0.0001", "food"), t("2026-06-01", "-0.0001", "food") ], categories: TREE
    st "both-signs", "a refund in an expense category is income of that category", [ t("2026-06-01", "100", "food"), t("2026-06-02", "-30", "food"), t("2026-06-02", "-5", "groceries") ], categories: TREE
    st "parent-and-children", "a parent's total has its own and its children's", [ t("2026-06-01", "10", "food"), t("2026-06-01", "20", "groceries"), t("2026-06-01", "30.5", "dining"), t("2026-06-01", "40", "rent"), t("2026-06-01", "1") ], categories: TREE
    st "children-only", "a parent with nothing of its own", [ t("2026-06-01", "20", "groceries"), t("2026-06-01", "30", "dining") ], categories: TREE
    st "weights-thirds", "weights that never end", [ t("2026-06-01", "1", "food"), t("2026-06-01", "1", "rent"), t("2026-06-01", "1") ], categories: TREE
    st "weights-uneven", "weights of odd amounts", [ t("2026-06-01", "12.34", "groceries"), t("2026-06-01", "56.78", "dining"), t("2026-06-01", "0.01", "rent"), t("2026-06-01", "999.9999") ], categories: TREE
    st "weights-double", "weights follow the text of a double, not the exact total", [ t("2026-06-01", "123456789.1234", "food", "EUR"), t("2026-06-01", "1.1", "rent", "EUR") ], categories: TREE, exchange_rates: [ x("EUR", "USD", "2026-06-01", "1.123456789") ]

    Transaction.kinds.each_key do |kind|
      st "kind-#{kind.dasherize}", "transactions of kind #{kind}", [ t("2026-06-01", "10", "food", kind: kind), t("2026-06-01", "-20", "salary", kind: kind), t("2026-06-01", "5", kind: kind), t("2026-06-01", "1", "rent") ], categories: TREE
    end
    %w[active draft disabled pending_deletion].each do |status|
      st "status-#{status.dasherize}", "transactions of an account that is #{status}: totals and statistics do not agree on it", [ t("2026-06-01", "10", "food", status: status), t("2026-05-01", "3", "food"), t("2026-06-01", "-20", "salary", status: status) ], categories: TREE
    end
    [ true, false, nil ].each do |excluded|
      st "excluded-#{excluded.inspect}", "excluded is #{excluded.inspect}", [ t("2026-06-01", "10", "food", excluded: excluded), t("2026-06-01", "3", "food") ], categories: TREE
    end

    # Exchange rates.
    eur = ->(rate, date = "2026-06-01") { [ x("EUR", "USD", date, rate) ] }
    [ [ "plain", "1.0823" ], [ "zero", "0" ], [ "negative", "-1.5" ], [ "long", "1.082345678912" ], [ "tiny", "0.000001234" ], [ "whole", "2" ] ].each do |id, rate|
      st "rate-#{id}", "a rate of #{rate}", [ t("2026-06-01", "33.3333", "food", "EUR"), t("2026-06-01", "10", "food"), t("2026-06-01", "-7.77", "salary", "EUR"), t("2026-05-01", "1", "food") ], categories: TREE, exchange_rates: eur.(rate)
    end
    st "rate-missing", "no rate counts as 1", [ t("2026-06-01", "100", "food", "EUR"), t("2026-06-01", "50", "food") ], categories: TREE
    st "rate-other-day", "the rate must be of the same day", [ t("2026-06-01", "100", "food", "EUR"), t("2026-06-02", "100", "food", "EUR") ], categories: TREE, exchange_rates: eur.("2", "2026-06-02")
    st "rate-inverse", "the inverse rate is not used", [ t("2026-06-01", "100", "food", "EUR") ], categories: TREE, exchange_rates: [ x("USD", "EUR", "2026-06-01", "0.5") ]
    st "rate-other-target", "a rate into another currency is not used", [ t("2026-06-01", "100", "food", "EUR") ], categories: TREE, exchange_rates: [ x("EUR", "GBP", "2026-06-01", "0.5") ]
    st "rate-to-itself", "a stored rate from the family currency to itself is used", [ t("2026-06-01", "100", "food") ], categories: TREE, exchange_rates: [ x("USD", "USD", "2026-06-01", "3") ]
    st "rate-lowercase", "codes are compared with regard to case", [ t("2026-06-01", "100", "food", "eur"), t("2026-06-01", "100", "food", "EUR") ], categories: TREE, exchange_rates: eur.("2")
    st "rate-unknown-currency", "a currency nobody knows can have a rate", [ t("2026-06-01", "100", "food", "ZZZ") ], categories: TREE, exchange_rates: [ x("ZZZ", "USD", "2026-06-01", "4") ]
    st "currency-null", "a transaction with no currency counts at 1", [ t("2026-06-01", "100", "food", nil) ], categories: TREE, exchange_rates: eur.("2")
    st "negative-cancels", "a negative rate takes away from the total and the sign is dropped", [ t("2026-06-01", "10", "food"), t("2026-06-01", "30", "food", "EUR"), t("2026-06-01", "5", "groceries"), t("2026-06-01", "-1", "salary", "EUR") ], categories: TREE, exchange_rates: eur.("-1")
    st "negative-to-zero", "a negative rate that leaves exactly nothing", [ t("2026-06-01", "10", "food"), t("2026-06-01", "10", "food", "EUR"), t("2026-06-01", "5", "rent") ], categories: TREE, exchange_rates: eur.("-1")
    st "family-jpy", "a family that counts in yen", [ t("2026-06-01", "1000.55", "food", "JPY"), t("2026-06-01", "10", "food") ], currency: "JPY", categories: TREE, exchange_rates: [ x("USD", "JPY", "2026-06-01", "157.345") ]

    # Periods.
    edge = [ t("2026-04-30", "1", "food"), t("2026-05-01", "2", "food"), t("2026-05-31", "4", "groceries"), t("2026-06-01", "8", "food"), t("2026-06-15", "16"), t("2026-06-16", "32", "rent") ]
    ranges = [ %w[2026-05-01 2026-05-31], %w[2026-05-31 2026-06-01], %w[2026-06-15 2026-06-15], %w[2026-06-17 2026-07-01], %w[2026-06-01 2026-06-30] ].map { |s, e| { start: s, end: e } }
    st "period-edges", "both ends of a period belong to it", edge, categories: TREE, asks: everything(periods: ranges)

    # Statistics.
    monthly = ->(*amounts, category: "food") { amounts.each_with_index.map { |a, i| t((Date.new(2025, 1, 31) >> i).to_s, a, category) } }
    { "odd" => %w[10 30 20], "even" => %w[10 40 20 30], "ties" => %w[5 5 5 7], "half-noise" => %w[1.0001 2.5], "thirds" => %w[10 10 11], "sevenths" => %w[1 1 1 1 1 1 2],
      "tenths" => %w[0.1 0.2], "cents" => %w[1.1 2.2 3.3 4.4], "big-average" => %w[123456789012 123456789013 123456789015], "big-median" => %w[123456789012345.6789 123456789012345.6788],
      "small-average" => %w[0.0001 0.0001 0.0002], "small-seventh" => %w[0.0001 0.0001 0.0001 0.0001 0.0001 0.0001 0.0003], "group-edge" => %w[9999 10000 10000], "group-below" => %w[0.9999 1.0001 1.0001] }.each do |id, amounts|
      st "stats-#{id}", "months of #{amounts.join(", ")}", monthly.(*amounts), categories: TREE, asks: [ { ask: "statistics", interval: "month" } ]
      st "stats-#{id}-income", "months of #{amounts.join(", ")} received", monthly.(*amounts.map { |a| "-#{a}" }, category: "salary"), categories: TREE, asks: [ { ask: "statistics", interval: "month" } ]
    end
    st "stats-rate-places", "an average has at least the places of the longest rate, zeros at its end included",
      [ t("2025-01-01", "900000000000", "food", "EUR"), t("2025-02-01", "900000000001", "food"), t("2025-03-01", "900000000001", "food") ], categories: TREE, exchange_rates: [ x("EUR", "USD", "2025-01-01", "1.10000000") ], asks: [ { ask: "statistics", interval: "month" } ]
    st "stats-gap", "months without transactions do not count as zero", [ t("2025-01-10", "100", "food"), t("2025-12-10", "200", "food") ], categories: TREE
    st "stats-category-months", "the family's median is of whole months, not of its categories' medians", [ t("2025-01-10", "100", "food"), t("2025-01-10", "50", "rent"), t("2025-02-10", "200", "food"), t("2025-03-10", "7", "groceries"), t("2025-03-10", "9") ], categories: TREE
    st "stats-parent-alone", "a parent's statistics leave out its children", [ t("2025-01-10", "100", "groceries"), t("2025-01-10", "50", "food") ], categories: TREE,
      asks: everything + %w[food groceries rent].push(nil).flat_map { |c| [ { ask: "median", classification: "expense", interval: "month", category: c }, { ask: "average", classification: "expense", interval: "month", category: c } ] }

    boundaries = %w[2024-02-29 2024-03-01 2024-12-29 2024-12-30 2024-12-31 2025-01-01 2025-01-05 2025-01-06 2025-03-31 2025-04-01 2025-06-30 2025-07-01 2025-09-30 2025-10-01 2026-06-14 2026-06-15]
    st "intervals", "days on either side of every kind of boundary", boundaries.each_with_index.map { |d, i| t(d, (2**i).to_s, i.odd? ? "food" : "rent") }, categories: TREE, asks: everything(intervals: %w[day week month quarter year])
    st "intervals-old", "days before 1970", %w[1969-12-28 1969-12-29 1969-12-31 1970-01-01 1970-01-04 1970-01-05].each_with_index.map { |d, i| t(d, (3**i).to_s) }, asks: everything(intervals: %w[day week month quarter year])
    st "interval-unknown", "an interval PostgreSQL does not know", [ t("2026-06-01", "1") ], asks: [ { ask: "statistics", interval: "fortnight" } ]
    st "interval-decade", "intervals above a year", [ t("2019-12-31", "1"), t("2020-01-01", "2") ], asks: [ { ask: "statistics", interval: "decade" } ]
    st "interval-plural", "PostgreSQL also takes plurals", [ t("2026-06-01", "1") ], asks: [ { ask: "statistics", interval: "months" } ]

    # Trees the model refuses, or that other families have a part in.
    deep = [ k("a"), k("b", "a"), k("c", "b"), k("d") ]
    st "tree-three-levels", "what is on a third level is missing from the period's total", [ t("2026-06-01", "1", "a"), t("2026-06-01", "2", "b"), t("2026-06-01", "4", "c"), t("2026-06-01", "8", "d") ], categories: deep
    st "tree-own-parent", "a category that is its own parent counts twice, and not in the period's total", [ t("2026-06-01", "1", "a"), t("2026-06-01", "2", "b") ], categories: [ k("a", "a"), k("b") ]
    st "tree-dangling", "a category whose parent is gone counts as a parent", [ t("2026-06-01", "1", "a"), t("2026-06-01", "2", "b") ], categories: [ k("a"), k("b", "gone") ]
    st "tree-mixed", "an income category under an expense category", [ t("2026-06-01", "1", "a"), t("2026-06-01", "2", "b"), t("2026-06-01", "-4", "b") ], categories: [ k("a"), k("b", "a", "income") ]
    st "tree-foreign-category", "another family's category counts in the weights and in no category", [ t("2026-06-01", "1", "a"), t("2026-06-01", "3", "b") ], categories: [ k("a"), k("b", foreign: true) ]
    st "tree-foreign-parent", "a parent in another family", [ t("2026-06-01", "1", "a"), t("2026-06-01", "3", "b") ], categories: [ k("a"), k("p", foreign: true), k("b", "p") ]

    # More digits than the port's decimal has.
    st "digits-many", "a total of more than 28 digits", [ t("2026-06-01", "999999999999999.9999", "food", "EUR") ], categories: TREE, exchange_rates: eur.("1.234567890123456789"), asks: [ { ask: "totals" } ]
    st "family-unknown-currency", "a family in a currency nobody knows", [ t("2026-06-01", "1") ], currency: "ZZZ", asks: [ { ask: "totals" } ]
    st "family-unknown-currency-period", "a period of a family in a currency nobody knows", [ t("2026-06-01", "1") ], currency: "ZZZ", asks: [ { ask: "period", classification: "expense", **ALL } ]
    st "family-lowercase-currency", "a family currency in small letters finds no rate", [ t("2026-06-01", "1", nil, "EUR") ], currency: "usd", exchange_rates: eur.("2"), asks: [ { ask: "totals" } ]
  end

  CURRENCIES = %w[USD USD EUR GBP].freeze

  def random_statements
    260.times do |i|
      r = Random.new(9000 + i)
      ids = %w[a b c d e f].first(r.rand(0..6))
      categories = ids.map { |id| k(id, nil, r.rand(3).zero? ? "income" : "expense") }
      categories.each_with_index do |c, n|
        parent = categories.first(n).select { |p| p[:parent].nil? }.sample(random: r)
        c.merge!(parent: parent[:id], classification: parent[:classification]) if parent && r.rand < 0.5
      end
      categories.shuffle!(random: r)
      span = [ 5, 40, 120, 800 ].sample(random: r)
      first = Date.new(2026, 6, 15) - span
      amount = lambda do
        n = case r.rand(5)
        when 0 then BigDecimal(r.rand(1..40)) / 4
        when 1 then BigDecimal(r.rand(1..9)) / 10_000
        when 2 then BigDecimal(r.rand(1..99_999_999)) / 10_000
        when 3 then BigDecimal(r.rand(1..99_999)) / 100
        else BigDecimal(r.rand(0..5000))
        end
        num(r.rand(3).zero? ? -n : n)
      end
      transactions = Array.new(r.rand(1..14)) do
        row = t((first + r.rand(0..span)).to_s, amount.(), r.rand(5).zero? ? nil : ids.sample(random: r), CURRENCIES.sample(random: r))
        row[:kind] = Transaction.kinds.keys.sample(random: r) if r.rand(4).zero?
        row[:excluded] = true if r.rand(10).zero?
        row[:status] = %w[draft disabled pending_deletion].sample(random: r) if r.rand(6).zero?
        row
      end
      currency = CURRENCIES.sample(random: r)
      rates = transactions.map { |x| [ x[:currency], x[:date] ] }.uniq.reject { |from, _| from == currency }.select { r.rand < 0.75 }
        .map { |from, date| x(from, currency, date, num(BigDecimal(r.rand(1..10**r.rand(3..7))) / 10**r.rand(2..6))) }
      periods = [ ALL, { start: (first + span / 3).to_s, end: (first + span / 3 + r.rand(0..span)).to_s } ]
      st format("random-%03d", i), "generated statement #{i}", transactions, currency: currency, categories: categories, exchange_rates: rates,
        asks: everything(intervals: %w[month] + [ %w[day week quarter year].sample(random: r) ], periods: periods)
    end
  end

  def categories
    add "constants", "colours, icons and what an uncategorised or new category looks like", "constants"
    good = { name: "New", color: "#4da568", icon: "pill", classification: "expense", parent: nil }
    tree = [ k("food", color: "#eb5429"), k("groceries", "food", color: "#eb5429"), k("rent", color: "#db5a54"), k("pay", nil, "income", color: "#e99537") ]
    save = ->(id, name, change, existing = tree) { add "save-#{id}", name, "save", categories: existing, save: { id: "new", **good, **change } }
    save.("new", "a new top-level category", {})
    save.("sub", "a subcategory takes its parent's colour", { parent: "food" })
    save.("third-level", "a parent that is a subcategory", { parent: "groceries" })
    save.("other-classification", "a parent of the other classification", { parent: "pay" })
    save.("third-level-other-classification", "both at once", { parent: "groceries", classification: "income" })
    save.("no-name", "no name", { name: "" })
    save.("blank-name", "a name of spaces, no-break and ideographic ones included", { name: " \t\u00a0\u3000\n" })
    save.("null-name", "a null name", { name: nil })
    save.("no-color", "no colour", { color: "" })
    save.("no-color-sub", "no colour, though the parent has one", { color: "", parent: "food" })
    save.("no-icon", "no icon", { icon: " " })
    save.("nothing", "nothing filled in", { name: "", color: "", icon: "" })
    save.("everything-wrong", "every problem at once", { name: "", color: "", icon: "", parent: "groceries", classification: "income" })
    save.("taken-name", "a name in use", { name: "food" })
    save.("taken-name-case", "a name in use in other letters is free", { name: "FOOD" })
    save.("taken-name-spaces", "a name in use with a space after it is free", { name: "food " })
    save.("taken-and-deep", "a name in use on a third level", { name: "rent", parent: "groceries", classification: "income" })
    save.("taken-blank", "a blank name in use", { name: "" }, [ k("nameless", name: "") ])
    save.("taken-blank-no-color", "a blank name in use and no colour", { name: "", color: "" }, [ k("nameless", name: "") ])
    save.("foreign-name", "a name another family uses", { name: "theirs" }, [ k("theirs", foreign: true) ])
    save.("odd-color", "a colour that is no colour, and an icon that is no icon", { color: "chartreuse", icon: "no-such-icon" })
    save.("sub-same-color", "a subcategory of a parent whose own parent is gone", { parent: "lost" }, [ k("lost", "gone", color: "#61c9ea") ])
    change = ->(id, name, target, changes, existing = tree) do
      now = existing.find { |c| c[:id] == target }
      add "change-#{id}", name, "save", categories: existing, save: { id: target, name: now[:name] || target, color: now[:color] || "#6172F3", icon: "shapes", classification: now[:classification], parent: now[:parent], **changes }
    end
    change.("nothing", "saving what is there", "groceries", {})
    change.("rename", "a new name", "food", { name: "Meals" })
    change.("rename-taken", "a name in use", "food", { name: "rent" })
    change.("parent-of-parent", "a category with subcategories gets a parent", "food", { parent: "rent" })
    change.("parent-of-parent-other", "the same with a parent of the other classification", "food", { parent: "pay" })
    change.("own-parent", "its own parent", "rent", { parent: "rent" })
    change.("own-parent-again", "saving a category that is its own parent", "a", {}, [ k("a", "a") ])
    change.("own-parent-with-children", "its own parent, with subcategories", "food", { parent: "food" })
    change.("under-its-child", "under its own subcategory", "food", { parent: "groceries" })
    change.("move", "to another parent", "groceries", { parent: "rent" })
    change.("detach", "to the top level", "groceries", { parent: nil, color: "#61c9ea" })
    change.("sub-color", "a subcategory cannot have its own colour", "groceries", { color: "#61c9ea" })
    change.("parent-color", "a parent's colour", "food", { color: "#61c9ea" })
    change.("parent-classification", "a parent's classification, away from its subcategories'", "food", { classification: "income" })
    change.("sub-classification", "a subcategory's classification", "groceries", { classification: "income" })
    change.("mixed-again", "saving a subcategory after its parent changed", "b", {}, [ k("a", nil, "income"), k("b", "a", "expense") ])

    add "bootstrap-empty", "the default categories", "bootstrap"
    add "bootstrap-again", "defaults that are there are left alone", "bootstrap", categories: [ k("i", name: "Income", color: "#000000"), k("t", "i", name: "Travel"), k("own", name: "My own") ]
    add "bootstrap-case", "names are compared with regard to case", "bootstrap", categories: [ k("i", name: "income") ]
    add "bootstrap-foreign", "another family's categories do not count", "bootstrap", categories: [ k("i", name: "Income", foreign: true) ]
    add "bootstrap-all", "nothing to add", "bootstrap", categories: default_names.map { |n| k(n) }

    spent = [ t("2026-06-01", "1", "food"), t("2026-06-01", "2", "groceries"), t("2026-06-01", "3", "rent"), t("2026-06-01", "4"), t("2026-06-01", "5", "food") ]
    [ [ "food", "rent" ], [ "food", nil ], [ "food", "groceries" ], [ "groceries", "food" ], [ "groceries", nil ], [ "rent", "pay" ], [ "pay", "rent" ], [ "food", "food" ] ].each do |from, to|
      add "replace-#{from}-#{to || "nothing"}", "#{from} replaced by #{to || "nothing"}", "replace", categories: tree, transactions: spent, remove: from, replacement: to
    end
  end

  # --- cases added when the port was audited ----------------------------------------

  STATISTICS = [ { ask: "statistics", interval: "month" } ].freeze

  # One transaction a month, from January 2024 on.
  def months(amounts, category = "food", currency = "USD") = amounts.each_with_index.map { |a, i| t((Date.new(2024, 1, 31) >> i).to_s, a, category, currency) }

  # The same amounts spent and received.
  def both_sides(id, name, amounts, **rest)
    st "audit-#{id}", name, months(amounts), categories: TREE, asks: STATISTICS, **rest
    st "audit-#{id}-income", "#{name}, received", months(amounts.map { |a| "-#{a}" }, "salary"), categories: TREE, asks: STATISTICS, **rest
  end

  def audit_statements
    # An average that ends exactly halfway is rounded away from zero.
    big = "100000000000000"
    { 2 => "0001", 4 => "0002", 8 => "0004", 16 => "0008", 20 => "0010" }.each do |count, last|
      both_sides "tie-#{count}", "#{count} months whose average ends halfway", [ "#{big}.#{last}" ] + [ big ] * (count - 1)
    end
    both_sides "tie-below", "an average just below halfway", [ "#{big}.0003" ] + [ big ] * 7
    st "audit-tie-rate", "an average that ends halfway after the twelfth place", months([ "900000000000.0001" ], "food", "EUR") + [ t("2024-02-01", "900000000000", "food") ],
      categories: TREE, asks: STATISTICS, exchange_rates: [ x("EUR", "USD", "2024-01-31", "1.00000001") ]
    # Around the places PostgreSQL gives an average: first digit groups that are equal, one less, one more.
    { "equal" => %w[10000 10000 10001], "below" => %w[10000 9999 9999], "above" => %w[10000 10000 20001], "equal-twelve" => %w[10000] * 11 + %w[10005], "thirteen" => %w[1] * 12 + %w[2],
      "tiny-equal" => %w[0.0001 0.0001 0.0001], "tiny-seven" => %w[0.0001] * 6 + %w[0.0002], "wide" => %w[999999999999999.9999 0.0001 0.0001], "full" => %w[999999999999999.9999] * 3, "zeros" => %w[0 0 0], "zero-and-more" => %w[0 0 0.0001] }.each do |id, amounts|
      both_sides "group-#{id}", "months of #{amounts.tally.map { |a, n| "#{n} x #{a}" }.join(", ")}", amounts
    end
    # Halfway between two doubles.
    { "tenths" => %w[0.1 0.7], "thirds" => %w[33.3333 66.6667], "cents" => %w[1.13 1.19], "descending" => %w[9.9 7.7 5.5 3.3], "far" => %w[0.0001 999999999999999.9999], "last-digit" => %w[999999999999999.9998 999999999999999.9999], "six" => %w[6.06 1.01 5.05 2.02 4.04 3.03], "same" => %w[8.88 8.88 8.88 8.88] }.each do |id, amounts|
      both_sides "median-#{id}", "months of #{amounts.join(", ")}", amounts
    end
    st "audit-median-across-zero", "sums on both sides of zero, from a negative rate", months(%w[10 20], "food") + [ t("2024-03-31", "50", "food", "EUR"), t("2024-04-30", "7", "food", "EUR") ],
      categories: TREE, exchange_rates: [ x("EUR", "USD", "2024-03-31", "-1.1"), x("EUR", "USD", "2024-04-30", "-0.3") ]
    st "audit-median-negative", "sums that are mostly below zero on the expense side", months(%w[1 2 3], "food", "EUR") + [ t("2024-05-01", "1", "food") ],
      categories: TREE, exchange_rates: %w[2024-01-31 2024-02-29 2024-03-31].map { |d| x("EUR", "USD", d, "-2.5") }

    # Days.
    every = %w[day week month quarter year]
    days = ->(id, name, dates) { st "audit-days-#{id}", name, dates.each_with_index.map { |d, i| t(d, (3**i).to_s, i.odd? ? "food" : nil) }, categories: TREE, asks: everything(intervals: every) }
    days.("week-53", "a week that has days of two years, and a 53rd week", %w[2020-12-27 2020-12-28 2020-12-31 2021-01-01 2021-01-03 2021-01-04])
    days.("centuries", "February in years that divide by 100", %w[1900-02-28 1900-03-01 2000-02-28 2000-02-29 2000-03-01 2100-02-28 2100-03-01])
    days.("month-ends", "the last day of every month of 2025 and the first of the next", (1..12).flat_map { |m| [ Date.new(2025, m, -1), Date.new(2025, m, -1) + 1 ] }.map(&:to_s))
    days.("weekdays", "every day of two weeks", (0..13).map { |n| (Date.new(2024, 2, 26) + n).to_s })
    [ [ "first-years", %w[0001-01-01 0001-01-07 0001-01-08 0001-12-31 0002-01-01] ], [ "last-year", %w[9999-01-01 9999-09-30 9999-10-01 9999-12-31] ], [ "long-ago", %w[1600-02-28 1600-03-01 1752-09-02 1752-09-14 1899-12-31] ] ].each do |id, dates|
      st "audit-days-#{id}", "dates from #{dates.first} to #{dates.last}", dates.each_with_index.map { |d, i| t(d, (3**i).to_s) }, asks: everything(intervals: every, periods: [ { start: dates[1], end: dates[-2] }, { start: dates[0], end: dates[0] } ])
    end
    leap = %w[2024-02-28 2024-02-29 2024-03-01 2023-12-31 2024-01-01].each_with_index.map { |d, i| t(d, (10**i).to_s, "groceries") }
    st "audit-period-leap", "periods that start or end on a leap day or at new year", leap, categories: TREE,
      asks: everything(periods: [ %w[2024-02-29 2024-02-29], %w[2024-02-28 2024-02-29], %w[2024-02-29 2024-03-01], %w[2023-12-31 2023-12-31], %w[2024-01-01 2024-02-28], %w[2022-01-01 2023-12-30] ].map { |s, e| { start: s, end: e } })

    # Every kind, account status and value of `excluded` together; no two amounts add up to a third.
    mixed = Transaction.kinds.keys.product(%w[active draft disabled pending_deletion], [ false, true, nil ]).each_with_index.map do |(kind, status, excluded), i|
      t((Date.new(2025, 1, 1) + i * 9).to_s, "#{i.odd? ? "-" : ""}#{1000 + i * i}.#{format("%02d", i)}", %w[food groceries salary bonus][i % 4], kind: kind, status: status, excluded: excluded)
    end
    st "audit-every-flag", "every kind, status and exclusion", mixed, categories: TREE, asks: everything(intervals: %w[month year], periods: [ ALL, { start: "2025-03-01", end: "2026-02-28" } ])
    st "audit-all-excluded", "nothing left to count", [ t("2026-06-01", "10", "food", excluded: true), t("2026-06-01", "-10", "salary", kind: "one_time"), t("2026-06-01", "5", nil, excluded: nil) ], categories: TREE
    st "audit-hidden-only", "nothing in a visible account", [ t("2026-06-01", "10", "food", status: "disabled"), t("2026-06-01", "-10", "salary", status: "pending_deletion") ], categories: TREE

    # Currencies and rates.
    day = "2026-06-01"
    codes = [ "EUR", "eur", "Eur", "EUR ", " EUR", "", "%", "_UR", "E%", "EURO", nil ]
    st "audit-codes", "only the code that is the same letter for letter has a rate", codes.each_with_index.map { |c, i| t(day, (7**i).to_s, "food", c) }, categories: TREE, exchange_rates: [ x("EUR", "USD", day, "2"), x("EUR", "usd", day, "100"), x("EUR", "US", day, "1000") ]
    st "audit-code-empty", "an empty code can have a rate", [ t(day, "5", "food", "") ], categories: TREE, exchange_rates: [ x("", "USD", day, "3") ]
    st "audit-code-null-and-empty-rate", "a missing code finds no rate, not even that of the empty code", [ t(day, "5", "food", nil) ], categories: TREE, exchange_rates: [ x("", "USD", day, "3") ], asks: [ { ask: "totals" } ]
    st "audit-code-quote", "codes with a quote and a backslash", [ t(day, "5", "food", "A'B"), t(day, "7", "food", "A\\B") ], categories: TREE, exchange_rates: [ x("A'B", "USD", day, "3"), x("A\\B", "USD", day, "11") ]
    st "audit-neighbours", "the rates of the days before and after are not used", [ t("2026-06-02", "10", "food", "EUR"), t("2026-06-03", "100", "food", "EUR"), t("2026-06-04", "1000", "food", "EUR") ], categories: TREE, exchange_rates: [ x("EUR", "USD", "2026-06-01", "2"), x("EUR", "USD", "2026-06-03", "3"), x("EUR", "USD", "2026-06-05", "5") ]
    st "audit-many-currencies", "four currencies on one day", %w[EUR GBP JPY CHF USD].each_with_index.map { |c, i| t(day, (10.0**i / 8).to_s, %w[food rent][i % 2], c) }, categories: TREE, exchange_rates: [ x("EUR", "USD", day, "1.0823"), x("GBP", "USD", day, "1.27125"), x("JPY", "USD", day, "0.006372"), x("GBP", "EUR", day, "9"), x("USD", "EUR", day, "9"), x("USD", "GBP", day, "9") ]
    st "audit-rate-all-zero", "a rate of zero leaves counted transactions and no money", [ t(day, "10", "food", "EUR"), t(day, "-10", "salary", "EUR") ], categories: TREE, exchange_rates: [ x("EUR", "USD", day, "0") ]
    st "audit-rate-zero-places", "a rate of zero with many places", months(%w[0 0], "food", "EUR") + [ t("2024-03-01", "1", "food") ], categories: TREE, exchange_rates: [ x("EUR", "USD", "2024-01-31", "0.00000000") ]
    st "audit-rate-negative-income", "a negative rate does not move an amount to the other side", [ t(day, "-10", "salary", "EUR"), t(day, "10", "food", "EUR"), t(day, "-3", "bonus"), t(day, "4", "groceries") ], categories: TREE, exchange_rates: [ x("EUR", "USD", day, "-2") ]
    st "audit-rate-small", "the smallest amount at a small rate", [ t(day, "0.0001", "food", "EUR"), t(day, "0.0002", "rent", "EUR") ], categories: TREE, exchange_rates: [ x("EUR", "USD", day, "0.0000000001") ]
    st "audit-rate-large", "a small amount at a large rate", [ t(day, "0.0001", "food", "BTC"), t(day, "-1.2345", "salary", "BTC") ], categories: TREE, exchange_rates: [ x("BTC", "USD", day, "104231.98765432") ]
    st "audit-rate-28-digits", "a product of 28 digits", [ t(day, "9999999999.9999", "food", "EUR") ], categories: TREE, exchange_rates: [ x("EUR", "USD", day, "1.0123456789") ]
    st "audit-smallest-weight", "the smallest amount next to the largest", [ t(day, "0.0001", "food"), t(day, "999999999999999.9999", "rent"), t(day, "0.0001") ], categories: TREE
    st "audit-largest-weight", "a total of 19 digits as a double", [ t(day, "999999999999999.9999", "groceries"), t(day, "123456789012345.6789", "dining") ], categories: TREE
    st "audit-weight-sevenths", "seven equal parts", %w[food groceries dining rent salary bonus].push(nil).map { |c| t(day, "0.01", c) }, categories: TREE
    # Ruby keeps sixteen of the seventeen digits a double may need.
    { "below-one" => [ "0.0123", "1.0823456789012345" ], "tiny" => [ "0.0001", "0.00123456789012345678" ], "huge" => [ "123456789012345.6789", "157.345" ] }.each do |id, (amount, rate)|
      st "audit-weight-digits-#{id}", "a weight whose double has seventeen digits: #{amount} at #{rate}", [ t(day, amount, "food", "EUR"), t(day, amount, "rent", "GBP"), t(day, "-#{amount}", "salary", "EUR") ],
        categories: TREE, exchange_rates: [ x("EUR", "USD", day, rate), x("GBP", "USD", day, "0.5") ]
    end
    st "audit-pennies", "three hundred amounts of 0.1", Array.new(300) { |i| t((Date.new(2026, 6, 1) + i % 30).to_s, "0.1", "food") }, categories: TREE

    # Trees.
    st "audit-tree-circle", "two categories that are each other's parent", [ t(day, "1", "a"), t(day, "2", "b"), t(day, "4", "c") ], categories: [ k("a", "b"), k("b", "a"), k("c") ]
    st "audit-tree-child-first", "a subcategory listed before its parent", [ t(day, "1", "a"), t(day, "2", "b"), t(day, "4", "c") ], categories: [ k("b", "a"), k("c", "a"), k("a") ]
    st "audit-tree-under-own-parent", "a subcategory of a category that is its own parent", [ t(day, "1", "a"), t(day, "2", "b") ], categories: [ k("a", "a"), k("b", "a") ]
    st "audit-tree-two-dangling", "two categories whose parent is gone", [ t(day, "1", "a"), t(day, "2", "b"), t(day, "4", "c") ], categories: [ k("a", "gone"), k("b", "gone"), k("c") ]
    st "audit-tree-foreign-both", "money without a category next to money in another family's", [ t(day, "1"), t(day, "2", "b"), t(day, "4", "a") ], categories: [ k("a"), k("b", foreign: true) ],
      asks: everything + [ nil, "b", "a" ].flat_map { |c| %w[median average].map { |ask| { ask: ask, classification: "expense", interval: "month", category: c } } }
    st "audit-tree-foreign-child", "a subcategory in another family adds to its parent in this one", [ t(day, "1", "a"), t(day, "2", "b") ], categories: [ k("a"), k("b", "a", foreign: true) ], asks: [ { ask: "period", classification: "expense", **ALL } ]
    wide = (1..40).map { |n| k("k#{n}", n > 8 ? "k#{n % 8 + 1}" : nil, n.even? ? "income" : "expense", name: "Category #{n}%_") }
    st "audit-tree-wide", "forty categories", (1..40).flat_map { |n| [ t(day, "#{n}.25", "k#{n}"), t(day, "-#{n}.5", "k#{41 - n}") ] }, categories: wide
  end

  def audit_random
    180.times do |i|
      r = Random.new(77_000 + i)
      categories = %w[a b c d e f g].first(r.rand(1..7)).map { |id| k(id, nil, %w[income expense].sample(random: r)) }
      # Any parent at all, itself and a missing one included: the tables allow it.
      categories.each { |c| c[:parent] = (categories.map { |o| o[:id] } + [ "gone" ]).sample(random: r) if r.rand(3).zero? }
      # Another family's category, with no ties to this family's: those have cases of their own.
      categories.last.merge!(foreign: true, parent: nil) if r.rand(4).zero? && categories.none? { |c| c[:parent] == categories.last[:id] }
      ends = [ Date.new(2024, 2, 27), Date.new(2024, 12, 29), Date.new(2025, 3, 30), Date.new(2025, 6, 29), Date.new(2025, 9, 29), Date.new(2026, 1, 30) ]
      amounts = [ "0", "0.0001", "0.0005", "0.05", "1", "2.5", "10", "33.3333", "66.6667", "99.99", "1234.5678", "9999", "10000", "10000.0001", "87654321.1234" ]
      transactions = Array.new(r.rand(2..24)) do
        amount = amounts.sample(random: r)
        row = t((ends.sample(random: r) + r.rand(0..4)).to_s, r.rand(2).zero? ? "-#{amount}" : amount, (categories.map { |c| c[:id] } + [ nil ]).sample(random: r), [ "USD", "EUR", "eur", "GBP", nil ].sample(random: r))
        row[:kind] = Transaction.kinds.keys.sample(random: r) if r.rand(5).zero?
        row[:excluded] = [ true, nil ].sample(random: r) if r.rand(8).zero?
        row[:status] = %w[draft disabled pending_deletion].sample(random: r) if r.rand(5).zero?
        row
      end
      currency = %w[USD EUR JPY].sample(random: r)
      rates = transactions.map { |z| [ z[:currency], z[:date] ] }.uniq.reject { |from, _| from.nil? }.select { r.rand < 0.7 }
        .map { |from, date| x(from, currency, date, [ "-1", "-0.75", "0", "0.5", "1", "1.10", "1.08235", "0.0063721", "3", "157.345000" ].sample(random: r)) }
      from = ends.sample(random: r) + r.rand(0..4)
      st format("audit-random-%03d", i), "generated statement #{i} of the audit", transactions, currency: currency, categories: categories, exchange_rates: rates,
        asks: everything(intervals: %w[day week month quarter year].sample(2, random: r), periods: [ ALL, { start: from.to_s, end: (from + r.rand(0..200)).to_s } ])
    end
  end

  def audit_categories
    good = { name: "New", color: "#4da568", icon: "pill", classification: "expense", parent: nil }
    tree = [ k("food", color: "#eb5429"), k("groceries", "food", color: "#eb5429"), k("rent", color: "#db5a54"), k("pay", nil, "income", color: "#e99537") ]
    save = ->(id, name, change, existing = tree) { add "audit-save-#{id}", name, "save", categories: existing, save: { id: "new", **good, **change } }
    # What is a space and what only looks like one.
    [ 0x09, 0x0b, 0x0c, 0x0d, 0x1c, 0x1f, 0x20, 0x7f, 0x85, 0xa0, 0xad, 0x1680, 0x180e, 0x2000, 0x2007, 0x200a, 0x200b, 0x200d, 0x2028, 0x2029, 0x202f, 0x205f, 0x2060, 0x2800, 0x3000, 0x3164, 0xfeff ].each do |code|
      save.(format("space-%04x", code), format("a name of the character U+%04X alone", code), { name: [ code ].pack("U") })
    end
    save.("space-around", "a name with spaces around it is kept as it is", { name: " New\t" })
    save.("space-color", "a colour of a no-break space", { color: "\u00a0" })
    save.("space-icon", "an icon of a zero-width space", { icon: "\u200b" })
    # Names are compared letter for letter.
    names = [ k("percent", name: "100%"), k("under", name: "a_c"), k("quote", name: "O'Brien"), k("back", name: "a\\b"), k("accent", name: "Caf\u00e9"), k("sharp", name: "Stra\u00dfe"), k("smile", name: "\u{1f600}") ]
    { "percent" => "100%", "percent-other" => "100", "percent-pattern" => "1%", "underscore" => "a_c", "underscore-pattern" => "abc", "quote" => "O'Brien", "backslash" => "a\\b", "backslash-two" => "a\\\\b", "accent" => "Caf\u00e9", "accent-apart" => "Cafe\u0301", "accent-none" => "Cafe",
      "accent-capital" => "CAF\u00c9", "sharp-s" => "Strasse", "emoji" => "\u{1f600}", "emoji-other" => "\u{1f601}", "newline" => "100%\n", "long" => "x" * 300 }.each do |id, name|
      save.("name-#{id}", "the name #{name[0, 20].inspect} next to names with odd characters", { name: name }, names)
    end
    save.("parent-gone", "a parent that is not there", { parent: "gone" })
    save.("parent-foreign", "a parent in another family gives its colour", { parent: "theirs" }, [ k("theirs", foreign: true, color: "#61c9ea") ])
    save.("parent-foreign-side", "a parent in another family, of the other classification", { parent: "theirs" }, [ k("theirs", nil, "income", foreign: true) ])
    save.("parent-own-parent", "a parent that is its own parent", { parent: "a" }, [ k("a", "a") ])
    change = ->(id, name, target, changes, existing) do
      now = existing.find { |c| c[:id] == target }
      add "audit-change-#{id}", name, "save", categories: existing, save: { id: target, name: now[:name] || target, color: now[:color] || "#6172F3", icon: "shapes", classification: now[:classification], parent: now[:parent], **changes }
    end
    change.("dangling", "saving a category whose parent is gone keeps its colour", "b", { color: "#61c9ea" }, [ k("a"), k("b", "gone") ])
    change.("dangling-parent", "a category whose parent is gone may get subcategories", "b", { parent: "a", classification: "income" }, [ k("a", "gone", "income", color: "#61c9ea"), k("b") ])
    change.("same-name-stored", "saving one of two that have the same name", "a", {}, [ k("a", name: "Twin"), k("b", name: "Twin") ])
    change.("to-own-name", "the name it has is not taken", "a", { color: "#61c9ea" }, [ k("a", name: "Only"), k("b") ])
    change.("circle", "saving a category that is its own parent's parent", "a", {}, [ k("a", "b"), k("b", "a") ])
    change.("own-parent-move", "a category that is its own parent, and so has a subcategory, under another", "a", { parent: "b" }, [ k("a", "a"), k("b") ])
    change.("own-parent-detach", "a category that is its own parent to the top level", "a", { parent: nil }, [ k("a", "a"), k("b") ])
    change.("move-with-children-side", "a category with subcategories under one of the other classification, name taken", "a", { parent: "p", name: "p" }, [ k("a"), k("b", "a"), k("p", nil, "income") ])
    change.("both-sides", "a subcategory and its classification move together", "groceries", { parent: "pay", classification: "income" }, tree)

    add "audit-bootstrap-near", "names that are nearly those of defaults", "bootstrap", categories: [ k("a", name: "Income "), k("b", name: "FEES"), k("c", name: "Food and Drink"), k("d", name: "Rent & Utilities"), k("e", name: "Home%") ]
    add "audit-bootstrap-twice", "a default that is there twice, and one as a subcategory of the other side", "bootstrap", categories: [ k("a", name: "Fees"), k("b", name: "Fees"), k("c", nil, "income", name: "Shopping") ]

    odd = [ k("a"), k("b", "a"), k("c", "a"), k("d", "b"), k("own", "own"), k("lost", "gone") ]
    held = [ "a", "b", "c", "d", "own", "lost", nil, "a" ].each_with_index.map { |c, i| t("2026-06-01", (i + 1).to_s, c, status: i.odd? ? "disabled" : "active", kind: i == 7 ? "one_time" : "standard", excluded: i == 2) }
    [ [ "a", "b" ], [ "a", nil ], [ "b", "a" ], [ "b", "d" ], [ "own", nil ], [ "own", "a" ], [ "own", "own" ], [ "lost", "a" ], [ "d", "lost" ] ].each do |from, to|
      add "audit-replace-#{from}-#{to || "nothing"}", "#{from} replaced by #{to || "nothing"} in a tree with every oddity", "replace", categories: odd, transactions: held, remove: from, replacement: to
    end
  end

  def write
    chosen
    random_statements
    categories
    audit_statements
    audit_random
    audit_categories
    header = {
      "schema_version" => 1,
      "layer" => "oracle",
      "generated_by" => "bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/income.rb",
      "conventions" => "see blood-trial/spec/income.md; decimals are strings; category null is uncategorised; what a transaction leaves out is kind standard, status active, not excluded"
    }
    lines = header.map { |key, v| "#{key.to_json}: #{v.to_json}" }
    FIXTURES.join("income_oracle.json").write("{\n#{lines.join(",\n")},\n\"cases\": [\n#{@cases.map(&:to_json).join(",\n")}\n]\n}\n")
    asks = @cases.flat_map { |c| c["asks"] || [] }
    puts "#{@cases.size} cases: #{@cases.map { |c| c["kind"] }.tally}, asks: #{asks.map { |a| a["ask"] }.tally}"
  end

  # Checks that the cases transcribed from the Ruby tests say what Rails does. Their expectations
  # list only what the Ruby test asserts.
  def verify
    cases = JSON.parse(FIXTURES.join("income.json").read)["cases"]
    bad = cases.reject do |c|
      wants = c["asks"] ? c["asks"].map { |a| a["expected"] } : [ c["expected"] ]
      gots = c["asks"] ? run(c) : [ run(c) ]
      agrees = wants.zip(gots).all? { |want, got| within?(want, got) }
      puts "#{agrees ? "ok  " : "FAIL"} #{c["id"]}#{" got #{gots.to_json}" unless agrees}"
      agrees
    end
    abort "#{bad.size} of #{cases.size} cases disagree with Rails" if bad.any?
    puts "#{cases.size} cases agree with Rails"
  end

  def within?(want, got)
    return want == got unless want.is_a?(Hash)
    want.all? do |key, v|
      key == "categories" && v.first&.key?("category") ? v.all? { |row| got[key].any? { |g| within?(row, g) } } : v == got[key]
    end
  end
end

oracle = IncomeOracle.new
ARGV.include?("verify") ? oracle.verify : oracle.write
