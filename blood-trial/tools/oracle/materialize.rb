# Reference data for the materializers of the Blood `store` package, produced by the real Ruby code.
#
#   bin/dx oracle test/models/balance/materializer_test.rb test/models/holding/materializer_test.rb   # once: loads the schema
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/materialize.rb           # writes materialize_oracle.json, materialize_edges.json and materialize_schema.json
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/materialize.rb verify    # runs materialize.json (from the Ruby tests) through Rails
#
# A case is an account with its ledger and the rows already saved for it, and one or more syncs.
# Each sync is `Account::Syncer#perform_sync` (or `Balance::Materializer` with a strategy the case
# names), and after each the whole contents of `balances` and `holdings` for the account are read
# back from Postgres as text, generated columns included, with the account's own two amounts.
#
# Every case starts from emptied tables in a transaction that is rolled back. The clock is stopped,
# no provider is configured, ids are given out in order and the random cases have fixed seeds, so
# running the script twice writes the same files.
require "json"
require "active_support/testing/time_helpers"

class MaterializeOracle
  include ActiveSupport::Testing::TimeHelpers

  TODAY = Date.new(2026, 6, 15)
  FIXTURES = Rails.root.join("blood-trial/fixtures")
  EMPTIED = %w[balances holdings trades valuations entries security_prices securities exchange_rates].freeze
  STORED = %w[balance cash_balance start_cash_balance start_non_cash_balance cash_inflows cash_outflows
              non_cash_inflows non_cash_outflows net_market_flows cash_adjustments non_cash_adjustments].freeze
  GENERATED = %w[start_balance end_cash_balance end_non_cash_balance end_balance].freeze
  BALANCE_COLUMNS = [ "day", "currency", *STORED, "flows_factor", *GENERATED, "origin", "written" ].freeze
  HOLDING_COLUMNS = %w[security day currency qty price amount origin written].freeze
  ERRORS = {
    "Money::Currency::UnknownCurrencyError" => "unknown_currency",
    "ActiveRecord::RangeError" => "numeric_overflow",
    "ActiveRecord::RecordInvalid" => "invalid_account",
    "ActiveRecord::NotNullViolation" => "not_null",
    "ArgumentError" => "no_currency",
    "NoMethodError" => "nil_amount"
  }.freeze

  def initialize
    ExchangeRate.define_singleton_method(:provider) { nil }
    Security.define_singleton_method(:provider) { nil }
    @cases = []
  end

  # --- running one case ------------------------------------------------------

  def noon(offset, second = 0) = (TODAY + offset).in_time_zone.change(hour: 12) + second

  # Seconds after noon: the rows a case starts with were saved at 0, sync n runs at n + 1.
  def run(c)
    results = []
    travel_to(noon(0)) do
      ActiveRecord::Base.transaction do
        account = build(c)
        others = snapshot_of_others(account)
        c["syncs"].each_with_index do |sync, n|
          travel_to(noon(sync["days_later"] || 0, n + 1))
          change(account, sync)
          results << answer(account, sync, n)
          raise "#{c["id"]}: another account changed" unless snapshot_of_others(account) == others
        end
        raise ActiveRecord::Rollback
      end
    end
    results
  end

  def answer(account, sync, n)
    fresh = Account.find(account.id)
    market = [ ExchangeRate.count, Security::Price.count ]
    begin
      # A savepoint, so that what a refused sync leaves behind can be read.
      ActiveRecord::Base.transaction(requires_new: true) do
        if sync["given_rows"]
          given(fresh, sync["given_rows"])
        elsif sync["only"] == "holdings"
          Holding::Materializer.new(fresh, strategy: sync["strategy"].to_sym).materialize_holdings
        elsif sync["strategy"]
          Balance::Materializer.new(fresh, strategy: sync["strategy"].to_sym).materialize_balances
        else
          Account::Syncer.new(fresh).perform_sync(nil)
        end
      end
    rescue *ERRORS.keys.map(&:constantize) => e
      # These two are too general to accept unseen: only the ones the materializers are known for.
      raise if e.instance_of?(ArgumentError) && e.message != "Invalid argument type"
      raise if e.is_a?(NoMethodError) && !e.message.match?(/undefined method '[-+]' for nil/)
      error = ERRORS.fetch(e.class.name)
    end
    raise "a sync wrote market data" unless market == [ ExchangeRate.count, Security::Price.count ]
    { "error" => error, **contents(account, n) }.compact
  end

  # The Ruby tests stub both calculators; so does a case that gives its rows.
  def given(account, rows)
    balances = rows.map { |r| Balance.new(account_id: account.id, date: day(r["day"]), **r.except("day")) }
    materializer = Balance::Materializer.new(account, strategy: :forward)
    materializer.define_singleton_method(:materialize_holdings) { @holdings = [] }
    materializer.define_singleton_method(:calculate_balances) { @balances = balances }
    materializer.materialize_balances
  end

  def contents(account, n)
    balances = select("balances", account, [ "currency", *STORED, "flows_factor", *GENERATED ], "date, currency COLLATE \"C\"", n)
    holdings = select("holdings", account, %w[security_id currency qty price amount], "security_id, date, currency COLLATE \"C\"", n)
    a = ActiveRecord::Base.connection.select_one("SELECT balance::text, cash_balance::text, updated_at FROM accounts WHERE id = '#{account.id}'")
    {
      "account" => { "balance" => a["balance"], "cash_balance" => a["cash_balance"], "written" => written(a["updated_at"]) },
      "balances" => balances.map { |r| [ off(r["date"]), r["currency"], *r.values_at(*STORED), r["flows_factor"].to_i, *r.values_at(*GENERATED), r["origin"], r["written"] ] },
      "holdings" => holdings.map { |r| [ @names[r["security_id"]], off(r["date"]), *r.values_at(*%w[currency qty price amount origin written]) ] }
    }
  end

  def select(table, account, columns, order, n)
    list = columns.map { |c| "#{c}::text AS #{c}" }.join(", ")
    ActiveRecord::Base.connection.select_all("SELECT id, date, created_at, updated_at, #{list} FROM #{table} WHERE account_id = '#{account.id}' ORDER BY #{order}").to_a.each do |r|
      # Which sync first saved the row (0 for one the case started with): an upsert keeps the row.
      r["origin"] = (@origins[r["id"]] ||= n + 1)
      # Rails leaves created_at of a new row to Postgres's clock, which nobody can stop.
      raise "created_at moved" if r["origin"] == 0 && utc(r["created_at"]).to_i != noon(0).to_i
      r["written"] = written(r["updated_at"])
    end
  end

  def utc(time) = time.is_a?(String) ? Time.find_zone("UTC").parse(time) : time

  # Which sync wrote updated_at last; 0 for none.
  def written(time) = utc(time).sec

  def snapshot_of_others(account)
    %w[balances holdings entries].map { |t| ActiveRecord::Base.connection.select_values("SELECT md5(t::text) FROM #{t} t WHERE account_id <> '#{account.id}' ORDER BY id") }
  end

  def day(offset) = TODAY + offset
  def off(date) = (date.to_date - TODAY).to_i
  def num(d) = d.to_d.to_s("F").sub(/\.0\z/, "")

  # --- records ---------------------------------------------------------------

  def next_id = format("00000000-0000-4000-9000-%012x", @serial += 1)

  def build(c)
    ActiveRecord::Base.connection.execute("TRUNCATE #{EMPTIED.join(", ")}")
    @serial = 0
    @origins = {}
    @entries = []
    @ids = c["securities"].each_with_index.to_h { |n, i| [ n, format("00000000-0000-4000-8000-%012x", i + 1) ] }
    @names = @ids.invert
    @ids.each { |n, id| Security.create!(id:, ticker: "ORACLE-#{n}", name: n) }
    @family = Family.create!(name: "Oracle", currency: "USD")
    a = c["account"]
    account = @family.accounts.create!(name: "Oracle", balance: 0, currency: "USD", accountable: a["type"].constantize.new)
    # Straight to the columns: some cases hold what the model would refuse.
    account.update_columns(balance: a["balance"], cash_balance: a["cash_balance"], currency: a["currency"], name: a.fetch("name", "Oracle"))
    link(account, a["linked"])
    add(account, c)
    bystander(c)
    account
  end

  def link(account, linked)
    if linked
      item = PlaidItem.create!(family: @family, name: "Bank", access_token: "none", plaid_id: "item-#{next_id}")
      plaid = PlaidAccount.create!(plaid_item: item, plaid_id: "account-#{next_id}", plaid_type: "depository", currency: "USD", name: "Bank", current_balance: 0)
      account.update_columns(plaid_account_id: plaid.id)
    else
      account.update_columns(plaid_account_id: nil)
    end
  end

  # An account next door with a row in every table, on days and in securities the case uses too.
  def bystander(c)
    other = @family.accounts.create!(name: "Next door", balance: 7, cash_balance: 7, currency: "USD", accountable: Investment.new)
    saved = { "holdings" => [], "balances" => [ -40, 0, 40 ].map { |d| { "day" => d, "balance" => "7" } } }
    c["securities"].first(1).each { |s| saved["holdings"] = [ -40, 0, 40 ].map { |d| { "security" => s, "day" => d, "qty" => "7", "price" => "1", "amount" => "7", "currency" => "USD" } } }
    saved["entries"] = [ { "type" => "transaction", "day" => -30, "amount" => "7", "currency" => "USD" } ]
    add(other, saved, own: false)
  end

  def add(account, c, own: true)
    (c["prices"] || []).each { |p| Security::Price.create!(id: next_id, security_id: @ids.fetch(p["security"]), date: day(p["day"]), price: p["price"].to_d, currency: p["currency"]) }
    (c["exchange_rates"] || []).each { |r| ExchangeRate.create!(id: next_id, from_currency: r["from"], to_currency: r["to"], date: day(r["day"]), rate: r["rate"].to_d) }
    (c["entries"] || []).each { |e| add_entry(account, e, own) }
    (c["holdings"] || []).each do |h|
      row = Holding.new(id: next_id, account:, security_id: @ids.fetch(h["security"]), date: day(h["day"]), qty: h["qty"].to_d, price: h["price"].to_d, amount: h["amount"].to_d, currency: h["currency"], created_at: ordered)
      row.updated_at = row.created_at
      row.save!(validate: false)
      @origins[row.id] = 0
    end
    (c["balances"] || []).each do |b|
      row = Balance.new(id: next_id, account:, date: day(b["day"]), currency: b["currency"] || "USD", created_at: ordered, updated_at: ordered, **b.except("day", "currency"))
      row.save!(validate: false)
      @origins[row.id] = 0
    end
  end

  # Creation order breaks ties, and the clock is stopped, so it is written out in microseconds.
  def ordered = noon(0) + Rational(@serial, 1_000_000)

  def add_entry(account, e, own)
    entryable = case e["type"]
    when "transaction" then Transaction.new
    when "trade" then Trade.new(security_id: @ids.fetch(e["security"]), qty: e["qty"].to_d, price: e["price"].to_d, currency: e["price_currency"] || e["currency"])
    else Valuation.new(kind: e["type"])
    end
    entryable.id = next_id
    entry = account.entries.new(id: next_id, name: "Entry", date: day(e["day"]), amount: e["amount"].to_d, currency: e["currency"], excluded: e["excluded"] || false, entryable:, created_at: ordered)
    entry.save!(validate: false)
    @entries << entry.id if own
  end

  # What happened to the account since the sync before.
  def change(account, sync)
    account.update_columns(currency: sync["currency"]) if sync.key?("currency")
    link(account, sync["linked"]) if sync.key?("linked")
    (sync["remove_entries"] || []).each { |i| Entry.find(@entries[i]).destroy! }
    add(account, sync)
  end

  # --- building cases --------------------------------------------------------

  def define(id, name, type = "Investment", linked: false, currency: "USD", balance: "0", cash: "0", account: {}, syncs: [ {} ], note: nil, **input)
    raise "duplicate id #{id}" if @cases.any? { |x| x["id"] == id }
    c = { "id" => id, "name" => name, "source" => "tools/oracle/materialize.rb" }
    c["note"] = note if note
    c["account"] = { "type" => type, "currency" => currency, "balance" => balance, "cash_balance" => cash, "linked" => linked, **account.stringify_keys }
    c.merge!(input.deep_stringify_keys)
    c["syncs"] = syncs.map(&:deep_stringify_keys)
    lists = [ c, *c["syncs"] ].flat_map { |x| x.values_at("entries", "prices", "holdings").compact.flatten }
    c["securities"] = lists.filter_map { |x| x["security"] }.uniq.sort
    c["expected"] = run(c)
    @cases << c
  end

  def opening(day, amount, currency = "USD") = { type: "opening_anchor", day:, amount:, currency: }
  def current(day, amount, currency = "USD") = { type: "current_anchor", day:, amount:, currency: }
  def recon(day, amount, currency = "USD") = { type: "reconciliation", day:, amount:, currency: }
  def txn(day, amount, currency = "USD") = { type: "transaction", day:, amount:, currency: }
  def trade(security, day, qty, price, currency = "USD", price_currency: nil)
    { type: "trade", day:, amount: num((qty.to_d * price.to_d).round(4).clamp(-BigDecimal("999999999999999"), BigDecimal("999999999999999"))), currency:, security:, qty:, price:, price_currency: }.compact
  end
  def price(security, day, price, currency = "USD") = { security:, day:, price:, currency: }
  def rate(from, to, day, rate) = { from:, to:, day:, rate: }
  def held(security, day, qty, price, currency = "USD", amount: nil) = { security:, day:, qty:, price:, amount: amount || num((qty.to_d * price.to_d).round(4)), currency: }
  # A saved balance with every column set to something no calculation gives.
  def saved(day, balance = "4321.1234", currency = "USD", **rest)
    odd = STORED.drop(2).each_with_index.to_h { |c, i| [ c.to_sym, "#{i + 1}.000#{i + 1}" ] }
    { day:, currency:, balance:, cash_balance: "99.0009", flows_factor: 1, **odd, **rest }
  end

  KINDS = %w[Depository CreditCard Property Vehicle OtherAsset Loan OtherLiability Investment Crypto].freeze

  def chosen
    KINDS.each do |kind|
      ledger = [ opening(-4, "1000.10"), txn(-3, "25.2525"), txn(-3, "-40.4"), recon(-2, "777.7777"), txn(-1, "12.5"), txn(0, "-3.0001") ]
      define "fwd-kind-#{kind.downcase}", "one ledger, not linked: #{kind}", kind, entries: ledger, balance: "5", cash: "6"
      define "rev-kind-#{kind.downcase}", "the same ledger linked, with a current anchor: #{kind}", kind, linked: true, entries: ledger + [ current(1, "1500.55") ], balance: "5", cash: "6"
      define "fwd-empty-#{kind.downcase}", "nothing at all, not linked: the account goes to zero: #{kind}", kind, balance: "1234.5678", cash: "34.5678"
      define "rev-empty-#{kind.downcase}", "nothing at all, linked: one row from the cached balance: #{kind}", kind, linked: true, balance: "1234.5678", cash: "34.5678"
    end

    # The account row
    define "acct-forward-writes", "forward copies the newest end balances onto the account", "Depository", balance: "1", cash: "2", entries: [ opening(-2, "100"), txn(-1, "40") ]
    define "acct-forward-unchanged", "an account that is already right is not written", "Depository", balance: "60", cash: "60", entries: [ opening(-2, "100"), txn(-1, "40") ]
    define "acct-forward-cash-only", "only the cash differs", "Depository", balance: "60", cash: "59", entries: [ opening(-2, "100"), txn(-1, "40") ]
    define "acct-forward-null-cash", "no cash balance yet", "Depository", balance: "60", cash: nil, entries: [ opening(-2, "100"), txn(-1, "40") ]
    define "acct-forward-null-balance", "no balance yet", "Depository", balance: nil, cash: nil, entries: [ opening(-2, "100"), txn(-1, "40") ]
    define "acct-forward-null-balance-empty", "no balance and no entries", "Depository", balance: nil
    define "acct-reverse-untouched", "reverse leaves the account alone although it is wrong", "Depository", linked: true, balance: "1", cash: "2", entries: [ opening(-2, "100"), txn(-1, "40"), current(0, "75") ]
    define "acct-end-not-balance", "the account takes end_balance, not balance, where they differ", "Depository", entries: [ opening(-2, "100"), trade("A", 0, "3", "10") ], syncs: [ {}, { days_later: 1 } ]
    define "acct-newest-is-future", "the newest balance may be in the future", "Depository", entries: [ opening(-1, "100"), txn(3, "40") ]
    define "acct-stops-before-today", "the newest balance may be older than today", "Depository", entries: [ opening(-6, "100"), txn(-4, "40") ]
    define "acct-blank-name", "an account without a name cannot be saved", "Depository", account: { name: nil }, entries: [ opening(-2, "100") ], balances: [ saved(-5), saved(-2) ]
    define "acct-space-name", "nor one whose name is spaces", "Depository", account: { name: "  " }, entries: [ opening(-2, "100") ]
    define "acct-blank-name-linked", "a linked one is not saved, so it does not matter", "Depository", linked: true, account: { name: nil }, entries: [ current(0, "100") ]

    # Upsert and purge of balances
    define "bal-overwrite", "every column of a saved balance is overwritten, the row stays", "Depository", entries: [ opening(-2, "100"), txn(0, "40") ], balances: [ saved(-2), saved(-1), saved(0, flows_factor: -1) ]
    define "bal-overwrite-reverse", "the same going back", "CreditCard", linked: true, balance: "80", entries: [ opening(-2, "100"), txn(0, "40") ], balances: [ saved(-2), saved(-1), saved(0) ]
    define "bal-purge-both-ends", "days before the first and after the last row go", "Depository", entries: [ opening(-2, "100"), txn(-1, "40") ], balances: [ saved(-9), saved(-3), saved(-2), saved(-1), saved(0), saved(5) ]
    define "bal-purge-both-ends-reverse", "going back purges balances as well", "Depository", linked: true, balance: "80", entries: [ opening(-2, "100") ], balances: [ saved(-9), saved(-3), saved(-2), saved(1), saved(5) ]
    define "bal-purge-currency", "balances in another currency are purged outside the range and kept inside it", "Depository", entries: [ opening(-2, "100"), txn(-1, "40") ], balances: [ saved(-3, "1", "EUR"), saved(-2, "2", "EUR"), saved(-1, "3", "EUR"), saved(0, "4", "EUR") ]
    define "bal-other-currency-newer", "the account follows its own currency", "Depository", entries: [ opening(-2, "100"), txn(-1, "40") ], balances: [ saved(-1, "3", "EUR") ]
    define "bal-no-rows", "a range that ends before it starts: nothing is written or purged", "Depository", linked: true, entries: [ current(-3, "900"), opening(-1, "100") ], balances: [ saved(-9), saved(-2), saved(5) ]
    define "bal-no-rows-holdings", "the same with holdings, which are still saved", linked: true, entries: [ current(-3, "900"), opening(-1, "100") ], balances: [ saved(-9) ], holdings: [ held("A", 0, "2", "10") ]
    define "bal-no-rows-forward", "forward, an opening anchor after every other entry still gives one row", "Depository", entries: [ txn(-3, "5"), opening(-1, "100") ], balances: [ saved(-3), saved(-1) ]

    # Upsert and purge of holdings
    buy = [ opening(-3, "1000"), trade("A", -2, "4", "10") ]
    define "hold-overwrite", "a saved holding is overwritten, the row stays", entries: buy, holdings: [ held("A", -2, "9", "9", amount: "9"), held("A", 0, "8", "8", amount: "8") ]
    define "hold-purge-before", "holdings before the start date go", entries: buy, holdings: [ held("A", -5, "1", "1"), held("A", -4, "1", "1"), held("A", -3, "1", "1") ]
    define "hold-purge-untraded", "holdings of a security never traded go", entries: buy, holdings: [ held("B", -1, "1", "1"), held("B", 0, "1", "1") ]
    define "hold-purge-all", "without trades every holding goes", entries: [ opening(-3, "1000"), txn(-1, "5") ], holdings: [ held("A", -1, "1", "1"), held("B", 3, "1", "1") ]
    define "hold-purge-not-investment", "whatever kind of account it is", "Depository", entries: [ opening(-3, "1000") ], holdings: [ held("A", -1, "1", "1") ]
    define "hold-future-stays", "a holding after today stays, and stretches the balances", entries: buy, holdings: [ held("A", 2, "5", "11") ]
    define "hold-other-currency-stays", "a holding in another currency stays and is counted a second time", entries: buy, holdings: [ held("A", -1, "4", "9", "EUR"), held("A", 0, "4", "9", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "2") ]
    define "hold-reverse-keeps", "going back purges no holdings", linked: true, entries: buy + [ current(0, "1000") ], holdings: [ held("A", 0, "4", "12"), held("A", -9, "1", "1"), held("B", -1, "3", "5") ]
    define "hold-reverse-foreign", "a linked holding in another currency is counted twice", linked: true, entries: [ current(0, "1000") ], holdings: [ held("A", 0, "10", "20", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "1.5") ]
    define "hold-reverse-foreign-no-rate", "the same without a rate", linked: true, entries: [ current(0, "1000") ], holdings: [ held("A", 0, "10", "20", "EUR") ]
    define "hold-start-date-future", "a first entry two days ahead: no holdings are calculated, older ones go", entries: [ trade("A", 2, "4", "10") ], holdings: [ held("A", 0, "1", "1"), held("A", 1, "1", "1") ]
    define "hold-no-price", "a security without a price on any day covered", entries: [ trade("A", 1, "4", "10") ], holdings: [ held("A", 0, "1", "1") ]
    define "hold-oversold", "negative holdings are saved", entries: [ trade("A", -2, "1", "10"), trade("A", -1, "-4", "11") ]
    define "hold-amount-rounds", "amounts are rounded once", entries: [ trade("A", 0, "0.5", "0.0001"), trade("B", 0, "-0.5", "0.0003"), trade("C", 0, "0.4999", "0.0001") ]
    define "hold-traded-elsewhere", "securities are ordered by id in the table whatever the order of trades", entries: [ trade("C", -1, "1", "3"), trade("A", -1, "1", "1"), trade("B", -2, "1", "2") ]

    # Loading
    define "load-market-prices", "market prices beat trade prices", entries: buy, prices: [ price("A", -4, "7"), price("A", -3, "8"), price("A", -1, "11.5"), price("A", 0, "12"), price("A", 1, "99") ]
    define "load-price-currency", "market prices in another currency, at the rate of today", entries: buy, prices: [ price("A", -1, "11.5", "EUR"), price("A", 0, "12", "EUR") ], exchange_rates: [ rate("EUR", "USD", -1, "9"), rate("EUR", "USD", 0, "1.1") ]
    define "load-entry-rates", "entries are converted at the rate of their own day", "Depository", entries: [ opening(-3, "100"), txn(-2, "10", "EUR"), txn(-1, "10", "EUR"), txn(0, "10", "GBP") ], exchange_rates: [ rate("EUR", "USD", -2, "1.23456"), rate("EUR", "USD", -1, "2"), rate("GBP", "EUR", 0, "7"), rate("USD", "GBP", 0, "7") ]
    define "load-long-rate", "a rate with many decimals", "Depository", entries: [ opening(-1, "100"), txn(0, "12345.6789", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "1.234567890123456789") ]
    define "load-lowercase-entry", "codes match without regard to case", "Depository", entries: [ opening(-1, "100"), txn(0, "10", "eur") ], exchange_rates: [ rate("EUR", "USD", 0, "3") ]
    define "load-lowercase-account", "an account in small letters keeps them in every row", currency: "usd", entries: buy
    define "load-lowercase-account-saved", "and its old rows in capitals are other rows", currency: "usd", entries: buy, balances: [ saved(-2) ], holdings: [ held("A", -1, "4", "9") ]
    define "load-lowercase-rate", "a rate stored in small letters is not found", "Depository", entries: [ opening(-1, "100"), txn(0, "10", "EUR") ], exchange_rates: [ rate("eur", "USD", 0, "3") ]
    define "load-trade-price-currency", "a trade whose price is in another currency than its entry", entries: [ opening(-3, "1000"), trade("A", -1, "4", "10", "USD", price_currency: "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "2"), rate("EUR", "USD", -1, "3") ]
    define "load-excluded", "excluded entries count", "Depository", entries: [ opening(-2, "100"), txn(-1, "40").merge(excluded: true) ]
    define "load-same-day-trades", "the first trade of a day prices it", entries: [ trade("A", -1, "4", "10"), trade("A", -1, "1", "12"), trade("A", -1, "-2", "9") ]
    define "load-two-openings", "of two opening anchors the one with the lower id counts", "Depository", entries: [ opening(-2, "500"), opening(-4, "300"), txn(-3, "9") ]
    define "load-two-currents", "and of two current anchors", "Depository", linked: true, entries: [ opening(-4, "300"), current(0, "600"), current(-1, "550"), txn(-1, "9") ]
    define "load-foreign-anchor", "an anchor in another currency", "Depository", entries: [ opening(-2, "100", "EUR"), txn(-1, "10") ], exchange_rates: [ rate("EUR", "USD", -2, "1.5") ]
    define "load-foreign-current", "a current anchor in another currency", "Depository", linked: true, entries: [ current(0, "100", "EUR"), txn(-1, "10") ], exchange_rates: [ rate("EUR", "USD", 0, "1.5") ]
    define "load-first-entry-valuation", "a valuation starts the holdings", entries: [ opening(-6, "1000"), trade("A", -1, "4", "10") ], prices: [ price("A", -7, "8"), price("A", -8, "7") ]
    define "load-zero-rate-price", "a rate of zero prices a holding at zero", entries: buy, prices: [ price("A", 0, "12", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "0") ]
    define "load-zero-rate-entry", "a rate of zero erases an entry", "Depository", entries: [ opening(-1, "100"), txn(0, "10", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "0") ]
    define "load-negative-rate-entry", "a negative rate turns an entry round", "Depository", entries: [ opening(-1, "100"), txn(0, "10", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "-2") ]
    define "load-negative-rate-price", "a negative rate gives a negative price", entries: buy, prices: [ price("A", 0, "12", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "-2") ]
    define "load-zero-rate-unused", "a bad rate nobody needs", "Depository", entries: [ opening(-1, "100"), txn(0, "10", "EUR") ], exchange_rates: [ rate("EUR", "USD", -1, "0"), rate("EUR", "USD", 0, "2"), rate("GBP", "USD", 0, "-1"), rate("USD", "USD", 0, "-1") ]

    # Refused syncs change nothing
    kept = { balances: [ saved(-9), saved(-1) ], holdings: [ held("A", -9, "1", "1"), held("A", -1, "1", "1") ] }
    define "err-entry-currency", "an entry in a currency that does not exist", entries: [ opening(-2, "100"), trade("A", -1, "4", "10"), txn(-1, "5", "ZZZ") ], **kept
    define "err-price-currency", "a market price in one", entries: buy, prices: [ price("A", -1, "9", "ZZZ") ], **kept
    define "err-price-currency-out-of-range", "one outside the days covered is not read", entries: buy, prices: [ price("A", -9, "9", "ZZZ") ]
    define "err-trade-currency-unused", "a trade price nobody uses", entries: [ opening(-3, "1000"), trade("A", -1, "4", "10", "USD", price_currency: "ZZZ") ], prices: [ price("A", -1, "9") ]
    define "err-holding-currency", "a saved holding in one, that a sync does not purge", entries: buy, holdings: [ held("A", -1, "1", "1", "ZZZ") ]
    define "err-holding-currency-purged", "one that it does purge", entries: buy, holdings: [ held("B", -1, "1", "1", "ZZZ") ]
    define "err-account-currency", "an account in one", currency: "ZZZ", entries: buy, **kept
    define "err-account-currency-empty", "an account in one with nothing to convert", currency: "ZZZ"
    define "err-account-currency-empty-linked", "the same linked", currency: "ZZZ", linked: true, balance: "12"
    define "err-amount-too-big", "a holding worth more than its column holds", entries: [ trade("A", -1, "99999999", "99999999999") ], **kept
    define "err-balance-too-big", "a balance too large for its column, after the holdings were saved", entries: [ opening(-3, "999999999999999"), txn(-1, "-999999999999999"), trade("A", -2, "1", "10") ], **kept
    define "err-generated-too-big", "a generated column too large although no other is", "CreditCard", entries: [ opening(-2, "999999999999990"), recon(-1, "0"), txn(-1, "900000000000000"), txn(-1, "200000000000000") ], **kept
    define "err-null-balance-linked", "a linked account with no balance and no current anchor", "Depository", linked: true, balance: nil, entries: [ txn(-1, "5") ], balances: [ saved(-9) ]
    define "err-null-balance-linked-investment", "the same for an investment account, holdings and all", linked: true, balance: nil, entries: [ trade("A", -1, "4", "10") ], **kept
    define "err-null-balance-linked-loan", "the same for a loan", "Loan", linked: true, balance: nil
    define "err-null-balance-anchored", "a current anchor makes up for it", "Depository", linked: true, balance: nil, entries: [ txn(-1, "5"), current(0, "10") ]
    define "err-null-currency", "an account without a currency", "Depository", currency: nil, balance: "3"
    define "err-null-currency-entries", "the same with entries", "Depository", currency: nil, balance: "3", entries: [ txn(-1, "5") ]

    # One sync after another
    define "seq-again", "the same ledger twice: the same rows, written again", entries: buy, prices: [ price("A", -1, "11"), price("A", 0, "12") ], syncs: [ {}, {} ]
    define "seq-again-reverse", "the same going back", linked: true, balance: "900", entries: buy, holdings: [ held("A", 0, "4", "12") ], syncs: [ {}, {} ]
    define "seq-drift", "a trade today that the bank has not reported yet: every sync undoes it once more", linked: true, entries: [ trade("A", -3, "10", "100"), trade("A", 0, "2", "120"), current(0, "1500") ], holdings: [ held("A", -1, "10", "110") ], syncs: [ {}, {}, {} ]
    define "seq-next-day", "a day later the last known holdings carry on", entries: buy, syncs: [ {}, { days_later: 1 }, { days_later: 2 } ]
    define "seq-next-day-reverse", "a day later without news from the bank", linked: true, balance: "900", entries: buy, holdings: [ held("A", 0, "4", "12") ], syncs: [ {}, { days_later: 1 } ]
    define "seq-next-day-reverse-news", "a day later with news from the bank", linked: true, balance: "900", entries: buy, holdings: [ held("A", 0, "4", "12") ], syncs: [ {}, { days_later: 1, entries: [ trade("A", 1, "2", "13") ], holdings: [ held("A", 1, "6", "13") ] } ]
    define "seq-entry-removed", "an entry removed: the days it added go", "Depository", entries: [ opening(-3, "100"), txn(-1, "40"), txn(0, "1") ], syncs: [ {}, { remove_entries: [ 2 ] }, { remove_entries: [ 1 ] } ]
    define "seq-trade-removed", "the only trade removed: its holdings go", entries: buy, syncs: [ {}, { remove_entries: [ 1 ] } ]
    define "seq-one-security-removed", "one of two securities removed", entries: buy + [ trade("B", -1, "1", "7") ], syncs: [ {}, { remove_entries: [ 2 ] } ]
    define "seq-all-removed", "every entry removed", entries: buy, syncs: [ {}, { remove_entries: [ 0, 1 ] } ]
    define "seq-earlier-entry", "an earlier entry added", entries: buy, syncs: [ {}, { entries: [ txn(-6, "5") ] } ]
    define "seq-currency-changed", "the account's currency changed: the old rows stay beside the new and holdings are counted twice", entries: buy, exchange_rates: [ -3, -2, -1, 0 ].map { |d| rate("USD", "EUR", d, "0.5") }, syncs: [ {}, { currency: "EUR" } ]
    define "seq-currency-changed-cash", "the same without holdings", "Depository", entries: [ opening(-2, "100"), txn(-1, "40") ], syncs: [ {}, { currency: "EUR" }, { currency: "USD" } ]
    define "seq-linked-later", "linked after a forward sync", entries: buy, syncs: [ {}, { linked: true, entries: [ current(0, "980") ], holdings: [ held("B", 0, "3", "5") ] } ]
    define "seq-unlinked-later", "unlinked after a reverse sync: rows of untraded securities go", linked: true, entries: buy + [ current(0, "980") ], holdings: [ held("A", 0, "4", "12"), held("B", 0, "3", "5") ], syncs: [ {}, { linked: false } ]
    define "seq-error-then-fixed", "a refused sync, then one that works", entries: buy + [ txn(-1, "5", "ZZZ") ], syncs: [ {}, { remove_entries: [ 2 ] } ]

    # The strategy is an argument of the materializer; only the syncer ties it to the link
    define "arg-reverse-unlinked", "reverse asked for on an account that is not linked", "Depository", balance: "60", entries: [ txn(-1, "40") ], syncs: [ { strategy: "reverse" } ]
    define "arg-forward-linked", "forward asked for on a linked account", "Depository", linked: true, balance: "61", entries: [ opening(-2, "100"), txn(-1, "40") ], syncs: [ { strategy: "forward" } ]
    define "arg-holdings-forward", "holdings alone, forward", entries: buy, holdings: [ held("A", -9, "1", "1"), held("B", 0, "1", "1") ], balances: [ saved(-9) ], syncs: [ { only: "holdings", strategy: "forward" } ]
    define "arg-holdings-reverse", "holdings alone, back", linked: true, entries: buy, holdings: [ held("A", 0, "4", "12"), held("A", -9, "1", "1") ], balances: [ saved(-9) ], syncs: [ { only: "holdings", strategy: "reverse" } ]
  end

  CURRENCIES = %w[USD USD USD EUR GBP JPY].freeze

  def random(count, base, linked:, foreign_holdings: false, prefix:)
    count.times do |i|
      r = Random.new(base + i)
      amount = ->(whole) { num(BigDecimal(r.rand(1..whole * 10_000)) / 10_000) }
      signed = ->(whole) { (r.rand(2).zero? ? "-" : "") + amount.(whole) }
      type = r.rand(3).zero? ? KINDS.sample(random: r) : %w[Investment Crypto].sample(random: r)
      currency = CURRENCIES.sample(random: r)
      names = %w[A B C].first(r.rand(1..3))
      entry = lambda do |days|
        case r.rand(5)
        when 0, 1 then txn(r.rand(days), signed.(400), CURRENCIES.sample(random: r))
        when 2 then trade(names.sample(random: r), r.rand(days), (r.rand(3).zero? ? "-" : "") + amount.(20), amount.(90), CURRENCIES.sample(random: r))
        when 3 then trade(names.sample(random: r), r.rand(days), %w[0.5 1.5 -0.5 2.25].sample(random: r), %w[0.0001 0.0003 0.0005 0.0007].sample(random: r))
        when 4 then recon(r.rand(days), amount.(3000), CURRENCIES.sample(random: r))
        end
      end
      entries = Array.new(r.rand(0..6)) { entry.(-6..1) }
      entries << opening(r.rand(-8..-5), amount.(3000), currency) if r.rand(2).zero?
      entries << current(r.rand(4).zero? ? -1 : 0, amount.(3000), currency) if linked && r.rand(4) > 0
      # The model allows one valuation a day; which of two would count is up to Postgres.
      days = []
      entries.reject! { |e| e[:type] !~ /trade|transaction/ && (days.include?(e[:day]) || !days.push(e[:day])) }
      prices = names.product((-9..1).to_a).select { r.rand < 0.4 }.map { |n, d| price(n, d, amount.(90), CURRENCIES.sample(random: r)) }
      rates = CURRENCIES.uniq.permutation(2).to_a.product((-6..1).to_a).select { r.rand < 0.5 }.map { |(f, t), d| rate(f, t, d, num(BigDecimal(r.rand(1..30_000)) / 10_000)) }
      holdings = names.product([ -9, -3, -1, 0, 2 ]).select { r.rand < (linked ? 0.5 : 0.2) }.map { |n, d| held(n, d, amount.(20), amount.(90), foreign_holdings ? CURRENCIES.sample(random: r) : currency) }
      balances = [ -12, -5, -2, 0, 3 ].select { r.rand < 0.3 }.map { |d| saved(d, amount.(500), r.rand(4).zero? ? "GBP" : currency) }
      syncs = [ {} ]
      if r.rand(2).zero? && !foreign_holdings
        later = r.rand(0..1)
        syncs << { days_later: later, entries: [ entry.(-6..later) ].reject { |e| e[:type] == "reconciliation" }, remove_entries: entries.empty? ? [] : [ r.rand(entries.size) ] }
        syncs << { linked: !linked } if r.rand(4).zero?
      end
      define format("%s-random-%03d", prefix, i), "generated ledger #{i}", type, linked:, currency:, balance: signed.(3000), cash: amount.(10), entries:, prices:, exchange_rates: rates, holdings:, balances:, syncs:
    end
  end

  # --- edges the first set leaves out ----------------------------------------

  # These go to `materialize_edges.json`; the format is the same.
  def edges
    buy = [ opening(-3, "1000"), trade("A", -2, "4", "10") ]
    cash = [ opening(-2, "100"), txn(-1, "40") ]

    # Text the account row may hold: what counts as blank, and how codes are spelled
    { "empty" => "", "tab" => "\t\n", "nbsp" => "\u00a0", "ideographic" => "\u3000 ", "nel" => "\u0085", "narrow" => "\u202f\u2009" }.each do |n, name|
      define "edge-name-#{n}", "a name of nothing but white space is blank (#{n})", "Depository", account: { name: }, entries: cash
    end
    define "edge-name-zero-width", "a zero-width space is not white space", "Depository", account: { name: "\u200b" }, entries: cash
    define "edge-name-mixed", "a letter between spaces", "Depository", account: { name: "\u00a0a\u3000" }, entries: cash
    define "edge-name-nbsp-linked", "a blank name does not matter to a linked account", "Depository", linked: true, account: { name: "\u00a0" }, entries: [ current(0, "100") ]
    [ "", "  ", "\u00a0" ].each_with_index do |code, i|
      define "edge-currency-blank-#{i}", "a blank currency and nothing to convert: the account cannot be saved", "Depository", currency: code, balance: "3"
      define "edge-currency-blank-linked-#{i}", "the same linked: it is not saved", "Depository", currency: code, linked: true, balance: "3"
      define "edge-currency-blank-entries-#{i}", "the same with entries: no such currency", "Depository", currency: code, entries: [ txn(-1, "5") ]
    end
    define "edge-currency-mixed-case", "an account in Usd, an entry in uSD, a holding in usD", currency: "Usd", entries: [ opening(-3, "1000", "uSD"), trade("A", -2, "4", "10", "USd") ], holdings: [ held("A", -1, "4", "9", "usD") ]
    define "edge-currency-mixed-case-linked", "the same going back", linked: true, currency: "Usd", entries: [ current(0, "1000", "uSD"), trade("A", -2, "4", "10", "USd") ], holdings: [ held("A", 0, "4", "9", "usD") ]
    [ "%", "U_D", "US", "USD ", "USDD", "'; --", "{USD}", "US,EUR" ].each_with_index do |code, i|
      define "edge-code-#{i}", "a code that is none: #{code.inspect}", "Depository", entries: [ opening(-1, "100"), txn(0, "10", code) ]
      define "edge-code-rate-#{i}", "a rate filed under it is nobody's: #{code.inspect}", "Depository", entries: [ opening(-1, "100"), txn(0, "10", "EUR") ], exchange_rates: [ rate(code, "USD", 0, "3"), rate("EUR", code, 0, "5") ]
    end
    define "edge-code-lowercase-price", "market prices and trades in small letters", entries: [ opening(-3, "1000"), trade("A", -2, "4", "10", "USD", price_currency: "eur") ], prices: [ price("A", 0, "12", "gbp") ], exchange_rates: [ rate("EUR", "USD", 0, "1.1"), rate("GBP", "USD", 0, "1.3") ]

    # Prices no day uses
    define "edge-price-today-linked", "going back, today's market price is not looked at, nor its currency", linked: true, entries: buy + [ current(0, "900") ], holdings: [ held("A", 0, "4", "12") ], prices: [ price("A", 0, "9", "ZZZ"), price("A", -1, "11") ]
    define "edge-price-today-linked-no-holding", "the same without a holding today", linked: true, entries: buy + [ current(0, "900") ], prices: [ price("A", 0, "9", "ZZZ") ]
    define "edge-price-today-linked-rate", "nor its rate", linked: true, entries: buy + [ current(0, "900") ], holdings: [ held("A", 0, "4", "12") ], prices: [ price("A", 0, "9", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "-1") ]
    define "edge-price-yesterday-linked", "yesterday's is", linked: true, entries: buy + [ current(0, "900") ], holdings: [ held("A", 0, "4", "12") ], prices: [ price("A", -1, "9", "ZZZ") ]
    define "edge-price-first-day", "the first day covered", linked: true, entries: buy + [ current(0, "900") ], holdings: [ held("A", 0, "4", "12") ], prices: [ price("A", -4, "9", "ZZZ") ]
    define "edge-price-before-first-day", "and the day before that", linked: true, entries: buy + [ current(0, "900") ], holdings: [ held("A", 0, "4", "12") ], prices: [ price("A", -5, "9", "ZZZ") ]
    define "edge-price-tomorrow", "and tomorrow", entries: buy, prices: [ price("A", 1, "9", "ZZZ") ]
    define "edge-price-untraded", "a price of a security the account does not have", entries: buy + [ trade("B", -1, "1", "1") ], prices: [ price("B", -1, "3") ], syncs: [ {}, { remove_entries: [ 2 ], prices: [ price("B", 0, "9", "ZZZ") ] } ]

    # Rounding: ties go away from zero, once per product
    %w[0.0001 -0.0001 0.0003 -0.0003 2.0001 -2.0001 1000000.0001].each_with_index do |amount, i|
      define "edge-round-entry-#{i}", "#{amount} at a half", "Depository", entries: [ opening(-2, "1"), txn(-1, amount, "EUR") ], exchange_rates: [ rate("EUR", "USD", -1, "0.5") ]
      define "edge-round-entry-below-#{i}", "#{amount} just under a half", "CreditCard", entries: [ opening(-2, "1"), txn(-1, amount, "EUR") ], exchange_rates: [ rate("EUR", "USD", -1, "0.49999999999999999999") ]
    end
    define "edge-round-price-then-amount", "a price is rounded before it is multiplied", entries: [ trade("A", -1, "10000", "0.0001", "USD", price_currency: "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "0.5") ]
    define "edge-round-price-to-zero", "a price that rounds to nothing", entries: [ trade("A", -1, "10000", "0.0001", "USD", price_currency: "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "0.4999") ]
    define "edge-round-many", "many small foreign entries, each rounded alone", "Depository", entries: [ opening(-2, "1") ] + Array.new(9) { |i| txn(-1, i.even? ? "0.0001" : "-0.0001", "EUR") } + [ txn(-1, "0.0005", "EUR") ], exchange_rates: [ rate("EUR", "USD", -1, "0.5") ]
    define "edge-round-holding", "a foreign holding counted in the balance", linked: true, entries: [ current(0, "10") ], holdings: [ held("A", 0, "1", "0.0001", "EUR"), held("B", 0, "-1", "0.0003", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "0.5") ]
    define "edge-rate-tiny", "a rate of a hundred-millionth", "Depository", entries: [ opening(-1, "1"), txn(0, "123456789012.3456", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "0.00000001") ]
    define "edge-rate-huge", "a rate of a hundred million", "Loan", entries: [ opening(-1, "1"), txn(0, "-0.0001", "EUR"), txn(0, "123.4567", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "100000000.00000001") ]
    define "edge-rate-28-digits", "as many digits as a decimal here holds", "Depository", entries: [ opening(-1, "1"), txn(0, "12345678901.2345", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "1.234567890123456789012345678") ]
    define "edge-rate-40-digits", "a rate with more digits than a decimal here holds", "Depository", entries: [ opening(-1, "1"), txn(0, "3", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "0.3333333333333333333333333333333333333333") ]

    # Nothing, and next to nothing
    define "edge-zero-amounts", "entries of zero are outflows of zero", entries: [ opening(-3, "0"), txn(-2, "0"), trade("A", -1, "0", "10"), trade("B", -1, "3", "0") ]
    define "edge-zero-price", "a market price of zero is a price", entries: buy, prices: [ price("A", -1, "0") ]
    define "edge-zero-qty-holding", "a bank that reports zero shares", linked: true, entries: buy + [ current(0, "900") ], holdings: [ held("A", 0, "0", "12") ]
    define "edge-only-opening", "an opening anchor alone, years ago to the day", "Depository", entries: [ opening(-365, "12.3456") ]
    define "edge-only-recon", "a reconciliation alone", entries: [ recon(-2, "12.3456") ]
    define "edge-only-current-forward", "a current anchor alone on an account that is not linked", "Property", entries: [ current(-1, "12.3456") ]
    define "edge-only-future", "one entry tomorrow", "Depository", entries: [ txn(1, "5") ]
    define "edge-only-future-linked", "the same linked", "Depository", linked: true, balance: "9", entries: [ txn(1, "5") ]
    define "edge-only-far-future-linked", "one entry next week, linked: the account opens after today", linked: true, balance: "9", entries: [ trade("A", 7, "1", "5") ], holdings: [ held("A", 0, "1", "5") ], balances: [ saved(-1), saved(9) ]
    define "edge-no-entries-linked-holdings", "linked with holdings and no entries", linked: true, balance: "500", holdings: [ held("A", 0, "3", "50"), held("B", -5, "2", "7"), held("C", 4, "1", "9") ]
    define "edge-holding-future-only-linked", "the newest holding counts as today's, even one after today", linked: true, balance: "500", entries: [ trade("A", -2, "1", "9") ], holdings: [ held("A", 3, "8", "10"), held("A", -1, "2", "9") ]

    define "edge-no-entries-linked-foreign", "foreign holdings and no entries, linked: converted at their own day's rate", linked: true, balance: "500", holdings: [ held("A", 0, "3", "50", "EUR"), held("A", -1, "3", "40", "EUR") ], exchange_rates: [ rate("EUR", "USD", 0, "1.5"), rate("EUR", "USD", -1, "3") ]
    define "edge-no-entries-linked-bad-currency", "holdings and no entries in an account whose currency does not exist", linked: true, currency: "ZZZ", balance: "500", holdings: [ held("A", 0, "3", "50") ]
    define "edge-rate-to-itself", "a rate from a currency to itself is not looked at", entries: buy + [ txn(-1, "5") ], exchange_rates: [ rate("USD", "USD", -1, "-1"), rate("USD", "USD", 0, "0") ]
    { "from" => [ "eur", "USD" ], "to" => [ "EUR", "usd" ] }.each do |side, (from, to)|
      define "edge-rate-lowercase-#{side}", "a rate filed in small letters (#{side}) is not found, for entries or for prices", entries: buy + [ txn(-1, "5", "EUR") ], prices: [ price("A", -1, "9", "EUR") ], exchange_rates: [ rate(from, to, -1, "3"), rate(from, to, 0, "3") ]
      define "edge-rate-lowercase-#{side}-bad", "nor does it matter that it is a bad one (#{side})", entries: buy + [ txn(-1, "5", "EUR") ], prices: [ price("A", -1, "9", "EUR") ], exchange_rates: [ rate(from, to, -1, "0"), rate(from, to, 0, "-3") ]
    end

    # Anchors
    define "edge-open-and-current-same-day", "opened and current on one day", linked: true, entries: [ opening(-1, "300"), current(-1, "500"), txn(-1, "20") ]
    define "edge-current-in-future", "a current anchor ahead of today", linked: true, entries: [ current(2, "500"), txn(1, "20"), trade("A", -1, "2", "10") ]
    define "edge-current-in-past", "a current anchor days old, with entries since", linked: true, entries: [ current(-3, "500"), txn(-1, "20"), txn(-5, "7") ], balances: [ saved(-2), saved(-3) ]
    define "edge-opening-after-entries-linked", "entries before the opening anchor", "CreditCard", linked: true, entries: [ txn(-6, "20"), opening(-3, "100"), txn(-2, "5"), current(0, "105") ]
    define "edge-recon-and-flows", "a reconciliation on a day with entries", entries: [ opening(-4, "1000"), recon(-2, "2500"), txn(-2, "30"), txn(-2, "-4.5"), trade("A", -2, "5", "20"), txn(-1, "1") ]
    KINDS.each do |kind|
      define "edge-recon-foreign-#{kind.downcase}", "a foreign reconciliation on a day with foreign entries: #{kind}", kind, entries: [ opening(-3, "1000"), recon(-1, "2500", "GBP"), txn(-1, "30", "EUR"), txn(-1, "-4.5", "GBP") ], exchange_rates: [ rate("GBP", "USD", -1, "1.33335"), rate("EUR", "USD", -1, "1.08885"), rate("GBP", "USD", 0, "9") ]
    end

    # Very large, and signs
    define "edge-large", "the largest amount a column holds", "Depository", entries: [ opening(-2, "999999999999999.9999"), txn(-1, "0.0001") ]
    define "edge-large-negative", "and the smallest", "Loan", entries: [ opening(-2, "-999999999999999.9999"), txn(-1, "0.0001") ]
    define "edge-large-cancels", "two large entries that cancel out in the balance but not in the columns", "Depository", entries: [ opening(-2, "0"), txn(-1, "900000000000000"), txn(-1, "-900000000000000") ]
    define "edge-large-column", "a day's outflows too large for their column", "Depository", entries: [ opening(-2, "0"), txn(-1, "900000000000000"), txn(-1, "900000000000000"), txn(-1, "-900000000000000"), txn(-1, "-900000000000000") ], balances: [ saved(-1) ]
    define "edge-large-times-small", "many shares of little worth", entries: [ trade("A", -1, "999999999999999.9999", "0.0001") ]
    define "edge-short", "a short sale bought back", entries: [ opening(-5, "100"), trade("A", -4, "-3", "10"), trade("A", -2, "5", "8"), trade("A", -1, "-2", "9") ], prices: [ price("A", -3, "11") ]

    # Calendar: today moved to a leap day, a month end and a new year
    { "leap" => 624, "after-leap" => 625, "new-year" => 200, "month-end" => 76 }.each do |n, d|
      ledger = [ opening(d - 3, "1000"), trade("A", d - 1, "4", "10"), txn(d, "5", "EUR") ]
      rates = [ rate("EUR", "USD", d, "1.5"), rate("EUR", "USD", d - 1, "7") ]
      define "edge-day-#{n}", "forward over #{TODAY + d}", entries: ledger, exchange_rates: rates, balances: [ saved(d - 4), saved(d + 1) ], syncs: [ { days_later: d }, { days_later: d + 1 } ]
      define "edge-day-#{n}-linked", "and back", linked: true, balance: "950", entries: ledger, exchange_rates: rates, holdings: [ held("A", d, "4", "11") ], syncs: [ { days_later: d }, { days_later: d + 1 } ]
    end

    # More of one sync after another
    define "seq-edge-earlier-today", "the clock set back a day", entries: buy, syncs: [ {}, { days_later: -1 } ]
    define "seq-edge-earlier-today-linked", "the same linked", linked: true, balance: "900", entries: buy, holdings: [ held("A", 0, "4", "12") ], syncs: [ {}, { days_later: -1 } ]
    define "seq-edge-back-and-forth", "linked, unlinked and linked again", balance: "900", entries: buy + [ txn(-1, "3") ], syncs: [ { linked: true }, { linked: false }, { linked: true }, { linked: false } ]
    define "seq-edge-first-entry-removed", "the first entry removed: the days before go", entries: [ txn(-6, "5") ] + buy.drop(1), syncs: [ {}, { remove_entries: [ 0 ] } ]
    define "seq-edge-first-entry-removed-linked", "the same linked: the balances go, the holdings stay", linked: true, balance: "900", entries: [ txn(-6, "5") ] + buy.drop(1), holdings: [ held("A", 0, "4", "12") ], syncs: [ {}, { remove_entries: [ 0 ] } ]
    define "seq-edge-currency-case", "the account's currency respelled: every row doubles", entries: buy, syncs: [ {}, { currency: "usd" } ]
  end

  # Wider than `random`: more currencies and spellings, long rates, zeros and extremes, days around
  # month ends, and up to four syncs. What Postgres would decide stays out: two valuations on a day,
  # and a reverse sync over holdings of one security and day in two currencies.
  def random_edges(count, base)
    codes = %w[USD USD EUR GBP JPY KWD CHF usd eur Gbp]
    count.times do |i|
      r = Random.new(base + i)
      linked = r.rand(2).zero?
      foreign = r.rand(3).zero?
      shift = [ 0, 0, 15, 16, 199, 200, 624, 625 ].sample(random: r)
      at = ->(range) { shift + r.rand(range) }
      size = lambda do
        case r.rand(8)
        when 0 then "0"
        when 1 then "0.000#{r.rand(1..9)}"
        when 2 then num(BigDecimal(r.rand(1..10**15)) / 10_000)
        else num(BigDecimal(r.rand(1..5_000_000)) / 10_000)
        end
      end
      signed = ->(s) { s != "0" && r.rand(2).zero? ? "-#{s}" : s }
      type = KINDS.sample(random: r)
      type = %w[Investment Crypto].sample(random: r) if r.rand(2).zero?
      currency = %w[USD USD EUR JPY usd].sample(random: r)
      names = %w[A B C D].first(r.rand(1..4))
      entry = lambda do |days|
        case r.rand(6)
        when 0, 1, 2 then txn(at.(days), signed.(size.()), codes.sample(random: r))
        when 3 then trade(names.sample(random: r), at.(days), signed.(num(BigDecimal(r.rand(0..300_000)) / 10_000)), size.(), codes.sample(random: r), price_currency: r.rand(2).zero? ? codes.sample(random: r) : nil)
        when 4 then trade(names.sample(random: r), at.(days), %w[0.5 -0.5 1.5 0.0001].sample(random: r), "0.000#{r.rand(1..9)}")
        when 5 then recon(at.(days), signed.(size.()), codes.sample(random: r))
        end
      end
      entries = Array.new(r.rand(0..9)) { entry.(-9..2) }
      entries << opening(at.(-12..-2), signed.(size.()), codes.sample(random: r)) if r.rand(2).zero?
      entries << current(at.(-2..1), signed.(size.()), codes.sample(random: r)) if r.rand(linked ? 4 : 2) > 0
      days = []
      entries.reject! { |e| e[:type] !~ /trade|transaction/ && (days.include?(e[:day]) || !days.push(e[:day])) }
      prices = names.product((-13..1).to_a).select { r.rand < 0.3 }.map { |n, d| price(n, shift + d, size.(), codes.sample(random: r)) }
      upper = codes.map(&:upcase).uniq
      rates = upper.product(upper, (-13..2).to_a).select { |f, t, _| f != t && t == currency.upcase || r.rand < 0.01 && f != t }.select { r.rand < 0.6 }
        .map { |f, t, d| rate(f, t, shift + d, [ num(BigDecimal(r.rand(1..30_000)) / 10_000), "0.5", num(BigDecimal(r.rand(1..10**14)) / 10**13), "0.00000#{r.rand(1..99)}" ].sample(random: r)) }
      holdings = names.product([ -14, -6, -2, -1, 0, 1 ]).select { r.rand < 0.3 }.map { |n, d| held(n, shift + d, signed.(num(BigDecimal(r.rand(0..200_000)) / 10_000)), num(BigDecimal(r.rand(0..900_000)) / 10_000), foreign ? codes.sample(random: r) : currency) }
      balances = [ -16, -7, -1, 0, 1, 4 ].select { r.rand < 0.3 }.map { |d| saved(shift + d, signed.(size.()), r.rand(3).zero? ? "GBP" : currency) }
      syncs = [ { days_later: shift } ]
      now_linked = linked
      # A reverse sync reads the holdings: with foreign ones only a forward sync may follow.
      r.rand(0..3).times do
        change = { days_later: shift += r.rand(0..1), entries: [ entry.(-6..0) ].reject { |e| e[:type] == "reconciliation" } }
        if foreign && now_linked
          change[:linked] = now_linked = false
        elsif !foreign && r.rand(4).zero?
          change[:linked] = now_linked = !now_linked
        end
        syncs << change
      end
      define format("edge-random-%03d", i), "generated ledger #{i}, wider", type, linked:, currency:, balance: signed.(size.()), cash: size.(), entries:, prices:, exchange_rates: rates, holdings:, balances:, syncs:
    end
  end

  # --- output ----------------------------------------------------------------

  def write
    chosen
    random(90, 6000, linked: false, prefix: "fwd")
    random(90, 7000, linked: true, prefix: "rev")
    random(30, 8000, linked: true, foreign_holdings: true, prefix: "mix")
    save_cases("materialize_oracle.json")
    @cases = []
    edges
    random_edges(120, 9000)
    save_cases("materialize_edges.json")
    save("materialize_schema.json", { "schema_version" => 1, "layer" => "oracle", "generated_by" => GENERATED_BY, "conventions" => "what Postgres says of the tables Rails made (db/schema.rb)" }, tables, "tables")
  end

  GENERATED_BY = "bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/materialize.rb".freeze

  def save_cases(file)
    header = {
      "schema_version" => 1, "layer" => "oracle",
      "generated_by" => GENERATED_BY,
      "conventions" => "see spec/materialize.md: days count from today, amounts are Postgres's own text, `origin` is the sync that first saved a row and `written` the last one that wrote it (0: before the first)",
      "balance_columns" => BALANCE_COLUMNS, "holding_columns" => HOLDING_COLUMNS
    }
    save(file, header, @cases)
    syncs = @cases.flat_map { |c| c["expected"] }
    puts "#{file}: #{@cases.size} cases, #{syncs.size} syncs (#{syncs.filter_map { |s| s["error"] }.tally}), #{syncs.sum { |s| s["balances"].size }} balances, #{syncs.sum { |s| s["holdings"].size }} holdings"
  end

  def save(file, header, items, key = "cases")
    lines = header.map { |k, v| "#{k.to_json}: #{v.to_json}" }
    FIXTURES.join(file).write("{\n#{lines.join(",\n")},\n\"#{key}\": [\n#{items.map(&:to_json).join(",\n")}\n]\n}\n")
  end

  TABLES = %w[accounts balances entries exchange_rates holdings securities security_prices trades valuations].freeze

  # The catalogue's own account of each table. The Blood test asks the same questions of its tables.
  def tables
    db = ActiveRecord::Base.connection
    TABLES.map do |t|
      columns = db.select_rows(<<~SQL)
        SELECT a.attname, format_type(a.atttypid, a.atttypmod), CASE WHEN a.attnotnull THEN 'not null' ELSE 'null' END,
               CASE WHEN a.attgenerated = 's' THEN 'generated' WHEN d.oid IS NULL THEN '' ELSE 'default' END,
               COALESCE(pg_get_expr(d.adbin, d.adrelid), '')
        FROM pg_attribute a LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
        WHERE a.attrelid = '#{t}'::regclass AND a.attnum > 0 AND NOT a.attisdropped ORDER BY a.attname
      SQL
      unique = db.select_values("SELECT regexp_replace(pg_get_indexdef(indexrelid), '^.* USING ', '') FROM pg_index WHERE indrelid = '#{t}'::regclass AND indisunique ORDER BY 1")
      foreign = db.select_values("SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conrelid = '#{t}'::regclass AND contype = 'f' AND confrelid = ANY (ARRAY[#{TABLES.map { |x| "'#{x}'" }.join(", ")}]::regclass[]) ORDER BY 1")
      { "table" => t, "columns" => columns, "unique" => unique, "foreign" => foreign }
    end
  end

  # Checks that the cases transcribed from the Ruby tests say what Rails does.
  def verify
    bad = 0
    cases = JSON.parse(FIXTURES.join("materialize.json").read)["cases"]
    cases.each do |c|
      got = run(c.deep_dup)
      ok = c["expected"].zip(got).all? do |want, have|
        want["balance_count"].in?([ nil, have["balances"].size ]) && want["holding_count"].in?([ nil, have["holdings"].size ]) &&
          (want["balances"] || []).all? do |w|
            row = have["balances"].map { |b| BALANCE_COLUMNS.zip(b).to_h }.find { |b| b["day"] == w["day"] }
            row && w.all? { |k, v| k.in?(%w[day currency]) ? row[k] == v : row[k].to_d == v.to_d }
          end
      end
      puts "#{ok ? "ok  " : "FAIL"} #{c["id"]}"
      bad += 1 unless ok
    end
    abort "#{bad} of #{cases.size} cases disagree with Rails" if bad > 0
    puts "#{cases.size} cases agree with Rails"
  end
end

oracle = MaterializeOracle.new
ARGV.include?("verify") ? oracle.verify : oracle.write
