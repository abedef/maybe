# The Rails half of the benchmarks. Run by ../run.py inside the reference container:
#
#   bin/rails runner blood-trial/bench/rails/bench.rb calc OUT RUNS SECONDS INPUT.json...
#   bin/rails runner blood-trial/bench/rails/bench.rb materialize OUT RUNS SECONDS INPUT.json
#
# For each input it empties the database, loads the ledger and times the app's own classes. It
# prints one line of JSON per measurement and writes the last answer to OUT/<case>-<mode>.txt, in
# the form the Blood half (../*.blood) uses, so that run.py can compare the two.
#
# Modes, since Rails does part of its work in SQL:
#   preloaded  the records are read before the clock starts: Ruby's own work only
#   queries    everything a cold request does, database queries included, with no Rails cache
#   cached     the same with a warm in-memory Rails cache, as a second request finds it
#
# Production settings: run.py sets RAILS_ENV=production, so classes are loaded up front, YJIT is on
# (config/initializers) and queries are not logged. No Rails code is changed. The garbage is
# collected before each run, outside the clock; collections during a run count.
require "json"
require "active_support/testing/time_helpers"

abort "bench: not a benchmark database" unless ActiveRecord::Base.connection.current_database == "maybe_bench"
abort "bench: run it in production mode" unless Rails.env.production? && Rails.application.config.eager_load && !Rails.logger.debug?

STDOUT.sync = true
COMMAND, OUT, RUNS, SECONDS, *INPUTS = ARGV
EPOCH = Date.new(1970, 1, 1)
DB = ActiveRecord::Base.connection
NO_CACHE = ActiveSupport::Cache::NullStore.new

class RailsBench
  include ActiveSupport::Testing::TimeHelpers

  def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)
  def day(number) = EPOCH + number
  def off(date) = (date.to_date - EPOCH).to_i

  # Exact decimal text without zeros at the end.
  def num(x)
    s = x.to_d.to_s("F")
    s = s.sub(/\.?0+\z/, "") if s.include?(".")
    s == "-0" ? "0" : s
  end

  # Rails works these out in floating point (percentages, medians), so both sides give 6 places.
  def rough(x) = num(x.to_d.round(6))

  # The sampling rule, the same as in ../sample.blood. The first second goes to warming up the JIT and
  # the caches, and its runs are thrown away; a first run over 5 s counts at once. Then at most RUNS
  # runs, no new one once SECONDS have passed, but at least 3. A first run over 60 s is the only one.
  def bench(input, name, mode, prepare: -> { }, &work)
    run = lambda do |collect|
      given = prepare.call
      GC.start if collect
      from = clock
      answer = work.call(given)
      [ clock - from, answer ]
    end
    began = clock
    first, answer = run.call(true)
    samples = first > 5_000_000_000 ? [ first ] : []
    run.call(false) while clock - began < 1_000_000_000
    spent = samples.sum
    until first > 60_000_000_000 || samples.size >= RUNS.to_i || (samples.size >= 3 && spent > SECONDS.to_f * 1e9)
      took, answer = run.call(true)
      samples << took
      spent += took
    end
    lines = yield_lines(name, answer)
    File.write(File.join(OUT, "#{input["dataset"]}-#{input["size"]}-#{name}-#{mode}.txt"), lines.join("\n") + "\n")
    puts({ bench: 1, side: "rails", dataset: input["dataset"], size: input["size"], name:, mode:, lines: lines.size, samples_ns: samples, vm_load: File.read("/proc/loadavg").split.first.to_f }.to_json)
  end

  # --- loading -------------------------------------------------------------------------------------

  def insert(model, rows) = rows.each_slice(5_000) { |some| model.insert_all!(some) }

  def load_input(input)
    DB.execute("TRUNCATE families, securities, exchange_rates, transactions, trades, valuations, entries, balances, holdings, transfers CASCADE")
    family = Family.create!(name: "Bench", currency: input["currency"])
    now = Time.current
    input["accounts"].group_by { |a| a["kind"] }.each do |kind, accounts|
      kind.constantize.insert_all!(accounts.map { |a| { id: a["id"] } })
      insert(Account, accounts.map { |a| { id: a["id"], family_id: family.id, name: a["name"], currency: a["currency"], balance: a["balance"], accountable_type: kind, accountable_id: a["id"] } })
    end
    # Parents come first in the list.
    insert(Category, input["categories"].map { |c| { id: c["id"], family_id: family.id, name: c["name"], parent_id: c["parent"].presence, classification: c["classification"] } })
    insert(FamilyMerchant, input["merchants"].map { |m| { id: m["id"], family_id: family.id, name: m["name"], type: "FamilyMerchant" } })
    insert(Security, input["securities"].each_with_index.map { |id, i| { id:, ticker: "SEC#{i}" } })
    insert(Security::Price, input["prices"].map { |p| { security_id: p["security"], date: day(p["date"]), price: p["price"], currency: "USD" } })
    insert(ExchangeRate, input["rates"].map { |r| { from_currency: r["from"], to_currency: r["to"], date: day(r["date"]), rate: r["rate"] } })
    transactions, valuations = input["entries"].partition { |e| e["type"] == "transaction" }
    insert(Transaction, transactions.map { |e| { id: e["id"], category_id: e["category"].presence, merchant_id: e["merchant"].presence, kind: e["kind"] } })
    insert(Valuation, valuations.map { |e| { id: e["id"], kind: e["type"] } })
    insert(Trade, input["trades"].map { |t| { id: t["id"], security_id: t["security"], qty: t["qty"], price: t["price"], currency: "USD" } })
    entries = input["entries"].map do |e|
      { account_id: e["account"], entryable_type: e["type"] == "transaction" ? "Transaction" : "Valuation", entryable_id: e["id"], date: day(e["date"]),
        amount: e["amount"], currency: e["currency"], name: e["name"], excluded: e["excluded"] }
    end
    entries += input["trades"].map do |t|
      { account_id: input["accounts"][0]["id"], entryable_type: "Trade", entryable_id: t["id"], date: day(t["date"]), amount: t["amount"], currency: "USD", name: "Trade", excluded: false }
    end
    # Later in the file is created later, which is what breaks ties.
    insert(Entry, entries.each_with_index.map { |e, i| e.merge(created_at: now + i / 1_000_000r, updated_at: now) })
    DB.execute("VACUUM ANALYZE")
    family
  end

  def fresh_account(input) = Account.find(input["accounts"][0]["id"])
  def fresh_family = Family.first

  # --- answers -------------------------------------------------------------------------------------

  BALANCE = %i[balance cash_balance start_cash_balance start_non_cash_balance cash_inflows cash_outflows non_cash_inflows
               non_cash_outflows net_market_flows cash_adjustments non_cash_adjustments].freeze

  def yield_lines(name, answer)
    case name
    when /\Abalance\./ then answer.map { |b| [ off(b.date), *BALANCE.map { |c| num(b[c]) }, b.flows_factor.to_i ].join("|") }
    when "csv.rows" then (answer || Import::Row.all.map(&:attributes)).map { |r| ROW.map { |c| r[c.to_sym] || r[c] }.join("\t") }.sort
    when "transfer.match" then (answer || Transfer.pluck(:inflow_transaction_id, :outflow_transaction_id)).map { |pair| pair.join("|") }.sort
    when "rules.matching" then answer.sort
    when /\Aholding\./ then answer.map { |h| [ h.security_id, off(h.date), num(h.qty), num(h.price), num(h.amount), h.currency ].join("|") }.sort
    else answer
    end
  end

  # --- the measurements ----------------------------------------------------------------------------

  def cash(input)
    { "balance.forward" => Balance::ForwardCalculator, "balance.reverse" => Balance::ReverseCalculator }.each do |name, calculator|
      # Converting the entries, and finding the anchors, is part of reading them here.
      primed = lambda do
        c = calculator.new(fresh_account(input))
        c.send(:sync_cache).send(:converted_entries)
        c.send(:sync_cache).send(:converted_holdings)
        %i[opening_anchor_date opening_anchor_balance current_anchor_date current_anchor_balance].each { |m| c.account.public_send(m) }
        c
      end
      bench(input, name, "preloaded", prepare: primed) { |c| c.calculate }
      bench(input, name, "queries", prepare: -> { calculator.new(fresh_account(input)) }) { |c| c.calculate }
    end
  end

  def invest(input)
    account = fresh_account(input)
    insert(Holding, input["held"].map { |h| { account_id: account.id, security_id: h["security"], date: day(input["today"]), qty: h["qty"], price: h["price"], amount: h["amount"], currency: "USD" } })
    forward = -> { Holding::ForwardCalculator.new(fresh_account(input)) }
    reverse = lambda do
      fresh = fresh_account(input)
      Holding::ReverseCalculator.new(fresh, portfolio_snapshot: Holding::PortfolioSnapshot.new(fresh))
    end
    { "holding.forward" => forward, "holding.reverse" => reverse }.each do |name, make|
      primed = lambda do
        c = make.call
        c.send(:portfolio_cache)
        c.portfolio_snapshot.to_h if name == "holding.reverse"
        c
      end
      bench(input, name, "preloaded", prepare: primed) { |c| c.calculate }
      bench(input, name, "queries", prepare: make) { |c| c.calculate }
    end
  end

  # Once without a Rails cache and once with a warm one.
  def reported(input, name, prepare: -> { fresh_family }, &work)
    Rails.cache = NO_CACHE
    bench(input, name, "queries", prepare:, &work)
    Rails.cache = ActiveSupport::Cache::MemoryStore.new(size: 256.megabytes)
    work.call(prepare.call)
    bench(input, name, "cached", prepare:, &work)
  ensure
    Rails.cache = NO_CACHE
  end

  def book(input)
    month = Period.custom(start_date: day(input["today"]).beginning_of_month, end_date: day(input["today"]).end_of_month)
    reported(input, "income.totals") do |family|
      t = family.income_statement.totals
      [ [ t.transactions_count, num(t.income_money.amount), num(t.expense_money.amount) ].join("|") ]
    end
    reported(input, "income.month") do |family|
      statement = family.income_statement
      { "expense" => statement.expense_totals(period: month), "income" => statement.income_totals(period: month) }.flat_map do |side, t|
        [ "#{side}|#{num(t.total)}" ] + t.category_totals.map { |ct| [ side, ct.category.id || "none", num(ct.total), rough(ct.weight) ].join("|") }.sort
      end
    end
    reported(input, "income.statistics") do |family|
      s = family.income_statement
      [ [ "family", rough(s.median_expense), rough(s.avg_expense), rough(s.median_income) ].join("|") ] +
        family.categories.map { |c| [ c.id, rough(s.median_expense(category: c)), rough(s.avg_expense(category: c)) ].join("|") }.sort
    end

    budget = Budget.create!(family: fresh_family, start_date: month.start_date, end_date: month.end_date, currency: "USD", budgeted_spending: input["budgeted"], expected_income: input["expected_income"])
    insert(BudgetCategory, input["budget_categories"].map { |b| { id: b["id"], budget_id: budget.id, category_id: b["category"], budgeted_spending: b["budgeted"], currency: "USD" } })
    reported(input, "budget.figures", prepare: -> { Budget.find(budget.id) }) { |b| budget_lines(b) }

    search = { "search.totals" => {}, "search.filtered" => { search: "store", categories: input["categories"].first(12).pluck("name"), amount: "150", amount_operator: "greater" } }
    search.each do |name, filters|
      reported(input, name) do |family|
        t = Transaction::Search.new(family, filters:).totals
        [ [ t.count, num(t.income_money.amount), num(t.expense_money.amount) ].join("|") ]
      end
    end

    rule = matching_rule(input)
    bench(input, "rules.matching", "queries", prepare: -> { Rule.find(rule.id) }) { |r| r.send(:matching_resources_scope).pluck(:id) }
  end

  def budget_lines(b)
    whole = [ b.actual_spending, b.available_to_spend, b.allocated_spending, b.available_to_allocate, b.actual_income, b.remaining_expected_income ].map { |x| num(x) }
    whole += [ b.percent_of_budget_spent, b.overage_percent, b.allocated_percent, b.actual_income_percent, b.surplus_percent, b.estimated_spending, b.estimated_income ].map { |x| rough(x) }
    [ whole.join("|") ] + b.budget_categories.map do |bc|
      [ bc.id, num(bc.actual_spending), num(bc.available_to_spend), rough(bc.percent_of_budget_spent), rough(bc.median_monthly_expense), rough(bc.avg_monthly_expense) ].join("|")
    end.sort + b.to_donut_segments_json.map { |s| "segment|#{s[:id]}|#{num(s[:amount])}" }.sort
  end

  # An amount over 60, and a name with a text in it or one merchant.
  def matching_rule(input)
    parts = [ [ "transaction_name", "like", "NUMBER 1" ], [ "transaction_merchant", "=", input["merchants"][0]["id"] ] ]
    rule = Rule.new(family: fresh_family, resource_type: "transaction", conditions: [
      Rule::Condition.new(condition_type: "transaction_amount", operator: ">", value: "60"),
      Rule::Condition.new(condition_type: "compound", operator: "or", sub_conditions: parts.map { |t, o, v| Rule::Condition.new(condition_type: t, operator: o, value: v) })
    ], actions: [ Rule::Action.new(action_type: "set_transaction_name", value: "x") ])
    rule.save!(validate: false)
    rule
  end

  # Family#auto_match_transfers! reads candidates and writes transfers in one method. "queries" is the
  # whole method, writes included, rolled back outside the clock. "read_only" is the same query and the
  # same choice, copied from it without the writes: the work Blood's `auto_match` does.
  def transfer(input)
    bench(input, "transfer.match", "read_only", prepare: -> { fresh_family }) do |family|
      used, chosen = Set.new, []
      family.transfer_match_candidates.where(rejected_transfers: { id: nil }).each do |match|
        next if used.include?(match.inflow_transaction_id) || used.include?(match.outflow_transaction_id)
        chosen << [ match.inflow_transaction_id, match.outflow_transaction_id ]
        used << match.inflow_transaction_id << match.outflow_transaction_id
      end
      chosen
    end
    undo = lambda do
      DB.execute("DELETE FROM transfers")
      DB.execute("UPDATE transactions SET kind = 'standard' WHERE kind <> 'standard'")
      fresh_family
    end
    bench(input, "transfer.match", "queries", prepare: undo) do |family|
      family.auto_match_transfers!
      nil
    end
  end

  ROW = %w[account date qty ticker exchange_operating_mic price amount currency name category tags entity_type notes].freeze

  # Stands in for `import.rows`: keeps what generate_rows_from_csv would insert.
  class KeptRows
    attr_reader :kept
    def destroy_all = nil
    def insert_all!(rows) = @kept = rows
  end

  def csv(input)
    labels = %w[date amount name category tags account currency notes].to_h { |c| [ "#{c}_col_label", c ] }
    make = -> { TransactionImport.new(family: fresh_family, raw_file_str: input["csv"], date_format: "%m/%d/%Y", number_format: "1,234.56", signage_convention: "inflows_positive", **labels) }
    # The app's method with its two database calls caught, so parsing and mapping only.
    caught = lambda do
      import, rows = make.call, KeptRows.new
      import.define_singleton_method(:rows) { rows }
      import
    end
    bench(input, "csv.rows", "preloaded", prepare: caught) { |i| i.generate_rows_from_csv; i.rows.kept }
    import = make.call.tap(&:save!)
    stored = lambda do
      DB.execute("TRUNCATE import_rows")
      Import.find(import.id)
    end
    bench(input, "csv.rows", "queries", prepare: stored) { |i| i.generate_rows_from_csv; nil }
  end

  def sheet(input)
    lines = lambda do |s|
      [ "net|#{num(s.net_worth)}" ] + s.classification_groups.flat_map do |g|
        [ "#{g.classification}|#{num(g.total)}" ] + g.account_groups.map { |a| [ a.key, num(a.total), rough(a.weight), a.accounts.size ].join("|") }
      end
    end
    reported(input, "sheet.balance") { |family| lines.call(BalanceSheet.new(family)) }
  end

  def clear(account)
    account.balances.delete_all
    account.holdings.delete_all
  end

  # Balance::Materializer into empty tables, as the first sync of an account does. The rows of the last
  # run stay for run.py to compare with Blood's.
  def materialize(input)
    empty = lambda do
      clear(fresh_account(input))
      fresh_account(input)
    end
    bench(input, "materialize", "postgres", prepare: empty) { |a| Balance::Materializer.new(a, strategy: :forward).materialize_balances; [] }
  end

  def run(command, path)
    input = JSON.parse(File.read(path))
    load_input(input)
    travel_to(day(input["today"]).in_time_zone.change(hour: 12)) { command == "materialize" ? materialize(input) : send(input["dataset"], input) }
  end
end

Rails.cache = NO_CACHE
puts({ bench: 1, versions: { ruby: RUBY_DESCRIPTION, rails: Rails.version, postgres: DB.select_value("SHOW server_version"), yjit: RubyVM::YJIT.enabled?, env: Rails.env } }.to_json)
INPUTS.each { |path| RailsBench.new.run(COMMAND, path) }
