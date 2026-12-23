# Reference data for the Blood `anchor` package, produced by running the real Rails code.
#
#   bin/dx oracle test/models/valuation/name_test.rb        # once, to load the schema
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/anchor.rb
#
# Writes blood-trial/fixtures/anchor_oracle.json. First replays the inputs of
# blood-trial/fixtures/anchor.json (transcribed from the Ruby tests) and stops if Rails disagrees
# with an expected value there.
#
# The script empties the tables inside one transaction that is rolled back at the end, and runs
# each case in a savepoint of its own. Both are opened with `joinable: false`, as Rails' own test
# fixtures are, so every `save!` in the code under test gets a real savepoint: when the database
# refuses one, what was saved before it stays, as it would in production.

require "json"
require "active_support/testing/time_helpers"

class AnchorOracle
  include ActiveSupport::Testing::TimeHelpers

  FIXTURES = Rails.root.join("blood-trial/fixtures")
  VALUATIONS = %w[reconciliation opening_anchor current_anchor].freeze

  def self.connection = ActiveRecord::Base.connection

  def self.rolled_back
    connection.begin_transaction(joinable: false, _lazy: false)
    yield
  ensure
    connection.rollback_transaction
  end

  def evaluate(op, input)
    result = nil
    self.class.rolled_back do
      travel_to(noon(input["today"])) if input["today"]
      result = send("op_#{op}", input)
    ensure
      travel_back
    end
    result
  end

  # Facts about Rails that ../../spec/anchor.md states and the port does not reproduce.
  def observations
    found = {}
    self.class.rolled_back do
      travel_to(noon("2025-06-15"))
      home = Family.create!(name: "home")
      account = home.accounts.create!(name: "A", balance: 10, currency: "USD", accountable: Property.new)
      account.create_reconciliation(balance: 5, date: Date.current, dry_run: true)
      found["valuations_after_dry_run"] = Valuation.count
      account.update!(name: "B")
      found["valuations_after_dry_run_and_an_unrelated_save"] = Valuation.count
      found["opening_balance_money"] = begin
        account.opening_balance_money.to_s
      rescue NoMethodError => e
        e.class.name
      end
      found["current_balance_result_has_error_message"] = Account::CurrentBalanceManager::Result.new.respond_to?(:error_message)
      account.create_reconciliation(balance: "abc", date: "2025-06-15")
      found["amount_after_reconciling_to_the_text_abc"] = decimal(account.entries.reload.last.amount)
      opened = Account.create_and_sync(family: home, name: "L", currency: "USD", accountable_type: "Loan", balance: "500", accountable_attributes: { initial_balance: "" })
      found["opening_amount_when_initial_balance_is_blank_text"] = decimal(opened.entries.first.amount)
    ensure
      travel_back
    end
    found
  end

  private
    def noon(date) = Time.utc(*date.split("-").map(&:to_i), 12)

    def decimal(number) = number && BigDecimal(number.to_s).to_s("F")

    def number(text) = text && BigDecimal(text)

    def day(text) = text && Date.iso8601(text)

    def uuid(n) = format("00000000-0000-4000-8000-%012d", n)

    def load_world(input)
      @ids = {}
      @made = 0
      @security = nil
      family = Family.create!(name: "home")
      a = input["account"]
      @account = family.accounts.create!(
        name: "Test", balance: number(a["balance"]), cash_balance: number(a["balance"]), currency: a["currency"],
        accountable: a["type"].constantize.new, plaid_account: (link(family) if a["linked"])
      )
      Array(input["entries"]).each_with_index { |e, i| load_entry(e, i) }
      Array(input["balances"]).each do |b|
        total, cash = number(b["balance"]), number(b["cash_balance"])
        @account.balances.create!(date: day(b["date"]), currency: b["currency"], balance: total, cash_balance: cash,
                                  start_cash_balance: cash, start_non_cash_balance: total - cash)
      end
    end

    def link(family)
      item = PlaidItem.create!(family: family, name: "Bank", access_token: "token", plaid_id: "item")
      PlaidAccount.create!(plaid_item: item, plaid_id: "account", plaid_type: "depository", currency: "USD", name: "Linked", current_balance: 1)
    end

    # Valuation ids increase in input order, because `.first` on the anchors orders by id.
    # Not validated: a ledger may hold what the rules would refuse today (an entry that has
    # since become older than 30 years).
    def load_entry(e, index)
      detail = case e["kind"]
      when "transaction" then Transaction.new
      when "trade"
        @security ||= Security.create!(ticker: "AAPL")
        Trade.new(security: @security, qty: 1, price: number(e["amount"]), currency: e["currency"])
      else Valuation.new(id: uuid(index + 1), kind: e["kind"])
      end
      entry = Entry.new(account: @account, date: day(e["date"]), name: e["name"], amount: number(e["amount"]), currency: e["currency"],
                        created_at: Time.utc(2025, 1, 1) + index, entryable: detail)
      entry.save!(validate: false)
      @ids[entry.id] = e["id"]
    end

    def entries_now(account)
      rows = Entry.where(account_id: account.id).order(:created_at).to_a
      rows.reject { |e| @ids.key?(e.id) }.each { |e| @ids[e.id] = "new#{@made += 1}" }
      rows.sort_by { |e| @ids.keys.index(e.id) }.map do |e|
        { "id" => @ids.fetch(e.id), "kind" => e.valuation? ? e.entryable.kind : e.entryable_type.downcase, "date" => e.date.iso8601,
          "name" => e.name, "amount" => decimal(e.amount), "currency" => e.currency }
      end
    end

    # What a freshly loaded account says about itself.
    def state(id)
      account = Account.find(id)
      {
        "entries" => entries_now(account),
        "balance" => decimal(account.balance),
        "has_opening_anchor" => account.has_opening_anchor?,
        "opening_date" => account.opening_anchor_date.iso8601,
        "opening_balance" => decimal(account.opening_anchor_balance),
        "has_current_anchor" => account.has_current_anchor?,
        "current_date" => account.current_anchor_date.iso8601,
        "current_balance" => decimal(account.current_anchor_balance),
        "start_date" => account.start_date.iso8601
      }
    end

    # One account object for the whole case when "reuse" is true (its managers remember what they
    # read), a freshly loaded one for each call otherwise.
    def op_calls(input)
      load_world(input)
      kept = Account.find(@account.id)
      { "calls" => input["calls"].map { |c| run_call(input["reuse"] ? kept : Account.find(@account.id), c) } }
    end

    def run_call(account, call)
      travel_to(noon(call["today"])) if call["today"]
      syncs = Sync.count
      Sync.update_all(status: "completed") # so that a second call makes a sync of its own
      told = begin
        answer(account, call)
      rescue ActiveRecord::ActiveRecordError => e
        { "success" => false, "raised" => e.class.name, "error" => e.message }
      end
      told.merge("synced" => Sync.count > syncs).merge(state(account.id))
    end

    def answer(account, call)
      case call["op"]
      when "read" then {}
      when "set_opening"
        r = account.set_opening_anchor_balance(balance: number(call["balance"]), date: day(call["date"]))
        { "success" => r.success?, "changes_made" => r.changes_made?, "error" => r.error, "raised" => nil }
      when "set_current"
        r = account.set_current_balance(number(call["balance"]))
        { "success" => r.success?, "changes_made" => r.changes_made?, "error" => r.error, "raised" => nil }
      when "reconcile" then reconcile(account, call)
      end
    end

    def reconcile(account, call)
      how = { balance: number(call["balance"]), date: day(call["date"]), dry_run: call["dry_run"] }
      # The controllers pass form text on, not numbers and dates.
      how.merge!(balance: call["balance"].to_s, date: call["date"].to_s) if call["as_text"]
      r = if call["entry"]
        entry = Entry.find(@ids.key(call["entry"]))
        # ValuationsController#confirm_update gives the entry its new values before asking.
        entry.assign_attributes(amount: how[:balance], date: how[:date], currency: account.currency) if call["assigned_first"]
        account.update_reconciliation(entry, **how)
      else
        account.create_reconciliation(**how)
      end
      { "success" => r.success?, "error" => r.error_message, "raised" => nil,
        "old_cash_balance" => decimal(r.old_cash_balance), "old_balance" => decimal(r.old_balance),
        "new_cash_balance" => decimal(r.new_cash_balance), "new_balance" => decimal(r.new_balance) }
    end

    def op_open(input)
      @ids, @made = {}, 0
      a = input["account"]
      attributes = { family: Family.create!(name: "home"), name: a["name"], currency: a["currency"], accountable_type: a["type"], balance: number(a["balance"]) }
      # Only loans have the attribute; for the others the form sends nothing.
      attributes[:accountable_attributes] = { initial_balance: a["initial_balance"] } if a.key?("initial_balance")
      account = begin
        Account.create_and_sync(attributes)
      rescue ActiveRecord::ActiveRecordError => e
        return { "raised" => e.class.name, "error" => e.message, "accounts" => Account.count }
      end
      { "raised" => nil, "error" => nil, "accounts" => Account.count, "synced" => account.syncs.any?, "cash_balance" => decimal(Account.find(account.id).cash_balance) }.merge(state(account.id))
    end

    def op_name(input) = { "name" => Valuation::Name.new(input["kind"], input["type"]).to_s }
end

class AnchorCases
  TYPES = Accountable::TYPES
  TODAY = "2025-06-15"
  OVERFLOW = "1000000000000000"
  CODES = %w[USD EUR JPY].freeze
  VALUATION_KINDS = %w[reconciliation opening_anchor current_anchor].freeze

  attr_reader :cases

  def initialize
    @cases = []
    names
    opening
    current
    reconciling
    opening_accounts
    readers
    repeated
    random_ledgers
    other_currencies
    blank_texts
    edges
    wide_ledgers
  end

  private
    def add(op, name, input)
      @cases << { "id" => format("o-%s-%03d", op, @cases.count { |c| c["op"] == op } + 1), "name" => name, "source" => "rails", "op" => op, "input" => input }
    end

    def account(type = "Depository", balance = "1000", currency: "USD", linked: false)
      { "type" => type, "currency" => currency, "balance" => balance, "linked" => linked }
    end

    def entry(id, kind, date, amount = "100", currency = "USD") = { "id" => id, "kind" => kind, "date" => date, "name" => "Entry #{id}", "amount" => amount, "currency" => currency }

    def balance(date, total, cash, currency = "USD") = { "date" => date, "currency" => currency, "balance" => total, "cash_balance" => cash }

    def calls(name, account, entries, calls, balances: [], today: TODAY, reuse: false)
      add("calls", name, { "today" => today, "account" => account, "entries" => entries, "balances" => balances, "reuse" => reuse, "calls" => calls })
    end

    def set_opening(balance, date = nil, **more) = { "op" => "set_opening", "balance" => balance, "date" => date }.merge(more.transform_keys(&:to_s))
    def set_current(balance, **more) = { "op" => "set_current", "balance" => balance }.merge(more.transform_keys(&:to_s))
    def reconcile(balance, date, entry: nil, dry_run: false, **more)
      { "op" => "reconcile", "balance" => balance, "date" => date, "entry" => entry, "dry_run" => dry_run }.merge(more.transform_keys(&:to_s))
    end

    def names
      TYPES.product(%w[reconciliation opening_anchor current_anchor]).each { |type, kind| add("name", "#{kind} on #{type}", { "kind" => kind, "type" => type }) }
      add("name", "a kind that is no valuation", { "kind" => "transaction", "type" => "Property" })
      add("name", "a kind that is no valuation, cash", { "kind" => "trade", "type" => "Depository" })
    end

    def opening
      TYPES.each { |type| calls("first anchor on #{type}, no entries, default date", account(type), [], [ set_opening("1500") ]) }
      # The default date: the day before the oldest entry or two years ago, whichever is earlier.
      { "on the day two years ago" => "2023-06-15", "the day after" => "2023-06-16", "the day before" => "2023-06-14", "long ago" => "2001-01-01",
        "today" => TODAY, "in the future" => "2025-07-01", "on a first of March" => "2021-03-01", "on March 1 of a leap year" => "2020-03-01" }.each do |label, date|
        calls("default date, oldest entry #{label}", account, [ entry("a", "transaction", date) ], [ set_opening("1500") ])
        calls("default date, oldest entry a valuation #{label}", account, [ entry("a", "reconciliation", date), entry("b", "transaction", "2025-06-01") ], [ set_opening("1500") ])
      end
      %w[2024-02-29 2024-03-01 2026-02-28 2025-01-01 2025-12-31].each { |today| calls("default date on #{today}", account, [], [ set_opening("1") ], today: today) }
      # Entries at the 30 year limit: the default date can fall outside it.
      { "1995-06-15" => "at the limit", "1995-06-16" => "one day inside", "1995-06-17" => "two days inside", "1990-01-01" => "older than the limit" }.each do |date, label|
        calls("default date, oldest entry #{label}", account, [ entry("a", "transaction", date) ], [ set_opening("1") ])
        calls("anchor dated #{label}", account, [], [ set_opening("1", date) ])
        calls("change the amount of an anchor #{label}", account, [ entry("a", "opening_anchor", date) ], [ set_opening("2"), set_opening("2") ])
      end
      calls("30 years before a leap day", account, [], [ set_opening("1", "1994-02-28"), set_opening("1", "1994-03-01") ], today: "2024-02-29")
      # An explicit date against the oldest entry.
      %w[2025-05-31 2025-06-01 2025-06-02].each do |date|
        calls("anchor dated #{date}, oldest entry 2025-06-01", account, [ entry("a", "transaction", "2025-06-01") ], [ set_opening("5", date) ])
        calls("anchor dated #{date}, oldest entry a trade", account("Investment"), [ entry("a", "trade", "2025-06-01") ], [ set_opening("5", date) ])
      end
      calls("anchor in the future of an empty account", account, [], [ set_opening("5", "2025-08-01") ])
      # With an anchor in place the anchor is itself the oldest entry, so a date can only move back.
      anchored = [ entry("a", "opening_anchor", "2025-01-10", "100"), entry("t", "transaction", "2025-03-01") ]
      { "the same date" => "2025-01-10", "one day later" => "2025-01-11", "one day earlier" => "2025-01-09", "no date" => nil }.each do |label, date|
        calls("existing anchor, same amount, #{label}", account, anchored, [ set_opening("100", date) ])
        calls("existing anchor, new amount, #{label}", account, anchored, [ set_opening("250.25", date) ])
      end
      calls("same amount with more digits", account, anchored, [ set_opening("100.0000") ])
      calls("an amount that rounds to the stored one", account, anchored, [ set_opening("100.00004"), set_opening("100.00004") ])
      calls("an anchor after the oldest entry", account, [ entry("t", "transaction", "2025-01-01"), entry("a", "opening_anchor", "2025-02-01") ], [ set_opening("7"), set_opening("8", "2025-01-15"), set_opening("9", "2024-12-31") ])
      calls("anchor in another currency keeps it", account, [ entry("a", "opening_anchor", "2025-01-10", "100", "EUR") ], [ set_opening("7") ])
      calls("new anchor takes the account currency", account(currency: "JPY"), [ entry("t", "transaction", "2025-01-10", "100", "EUR") ], [ set_opening("7") ])
      calls("two opening anchors", account, [ entry("b", "opening_anchor", "2024-02-01", "1"), entry("a", "opening_anchor", "2024-01-01", "2") ], [ set_opening("7"), set_opening("8", "2023-12-31") ])
      # Moving the anchor onto another valuation cannot happen by date: every valuation is later.
      calls("anchor shares its day with a reconciliation", account, [ entry("a", "opening_anchor", "2024-02-01"), entry("r", "reconciliation", "2024-02-01") ], [ set_opening("7"), set_opening("7", "2024-01-31") ])
      amounts.each { |amount| calls("opening balance #{amount}", account, [], [ set_opening(amount), set_opening(amount) ]) }
      calls("an amount too large on an existing anchor", account, anchored, [ set_opening(OVERFLOW) ])
      calls("too large and too old", account, [], [ set_opening(OVERFLOW, "1990-01-01") ])
    end

    def amounts
      %w[0 -500.5 0.00005 0.00004999999999999999999 1.00005 1.00015 -1.00005 99.99994999 123456789012345.6789 999999999999999.9999 999999999999999.99994999 999999999999999.99995 1000000000000000 -1000000000000000]
    end

    def current
      TYPES.each do |type|
        calls("manual #{type} without entries", account(type), [], [ set_current("1400"), set_current("1250.5") ])
        calls("manual #{type} with an opening anchor", account(type), [ entry("a", "opening_anchor", "2024-01-01", "600") ], [ set_current("1400"), set_current("1400") ])
        calls("manual #{type} with a reconciliation", account(type), [ entry("r", "reconciliation", "2025-05-01") ], [ set_current("1400"), set_current("1400"), set_current("90", today: "2025-06-16") ])
        calls("linked #{type}", account(type, linked: true), [], [ set_current("1400"), set_current("1400"), set_current("1400", today: "2025-06-16"), set_current("9") ])
      end
      # Cash accounts: the opening anchor moves by the difference.
      %w[Depository CreditCard].each do |type|
        anchor = entry("a", "opening_anchor", "2024-01-01", "600.1234")
        calls("#{type}: adjust down to a negative opening balance", account(type, "100"), [ anchor, entry("t", "transaction", "2025-01-01") ], [ set_current("-900.25") ])
        calls("#{type}: no difference", account(type, "100"), [ anchor ], [ set_current("100") ])
        calls("#{type}: no anchor and no difference makes one of 0", account(type, "100"), [ entry("t", "transaction", "2025-01-01") ], [ set_current("100") ])
        calls("#{type}: no anchor, old entries", account(type, "100"), [ entry("t", "transaction", "2015-01-01") ], [ set_current("150") ])
        calls("#{type}: a rounding tie moves both", account(type, "100"), [ anchor ], [ set_current("100.00005"), set_current("100.00005") ])
        calls("#{type}: too little to move", account(type, "100"), [ anchor ], [ set_current("100.00004") ])
        calls("#{type}: only a current anchor", account(type, "100"), [ entry("c", "current_anchor", TODAY, "100") ], [ set_current("150") ])
        calls("#{type}: a reconciliation in the future", account(type, "100"), [ anchor, entry("r", "reconciliation", "2025-07-01") ], [ set_current("150") ])
      end
      calls("cash, anchor older than 30 years", account, [ entry("a", "opening_anchor", "1995-06-15", "1") ], [ set_current("1000"), set_current("1001") ])
      calls("cash, oldest entry one day inside 30 years", account, [ entry("t", "transaction", "1995-06-16") ], [ set_current("1001") ])
      calls("cash, too large for both", account, [], [ set_current("5000000000000000") ])
      calls("cash, the anchor fits and the cached balance does not", account("Depository", "500000000000000"), [], [ set_current(OVERFLOW) ])
      calls("cash, the anchor moves and the cached balance does not fit", account("Depository", "500000000000000"), [ entry("a", "opening_anchor", "2024-01-01", "1") ], [ set_current("999999999999999.99995"), set_current("7") ])
      calls("cash, the anchor is unchanged and the cached balance does not fit", account("CreditCard", "999999999999999.9999"), [ entry("a", "opening_anchor", "2024-01-01", "1") ], [ set_current("999999999999999.99995") ])
      calls("cash, the cached balance fits and the anchor does not", account("Depository", "-500000000000000"), [ entry("a", "opening_anchor", "2024-01-01", "1") ], [ set_current("600000000000000") ])
      # Everything else: a valuation today, whatever kind stands there already.
      %w[reconciliation opening_anchor current_anchor].each do |kind|
        calls("a #{kind} stands on today", account("Property"), [ entry("v", kind, TODAY, "5", "EUR") ], [ set_current("1400") ])
        calls("linked, a #{kind} stands on today", account(linked: true), [ entry("v", kind, TODAY, "5") ], [ set_current("1400") ])
        calls("linked, the current anchor would move onto a #{kind}", account(linked: true), [ entry("c", "current_anchor", "2025-06-14", "5"), entry("v", kind, TODAY, "5") ], [ set_current("5"), set_current("6") ])
      end
      calls("a transaction stands on today", account("Property"), [ entry("t", "transaction", TODAY) ], [ set_current("1400") ])
      calls("investment with balances", account("Investment"), [ entry("t", "trade", "2025-06-01") ], [ set_current("1400") ], balances: [ balance(TODAY, "1000", "400") ])
      calls("linked, anchor in the future moves back to today", account(linked: true), [ entry("c", "current_anchor", "2025-07-01", "5") ], [ set_current("5") ])
      calls("linked, anchor in another currency keeps it", account(linked: true), [ entry("c", "current_anchor", "2025-06-01", "5", "EUR") ], [ set_current("6") ])
      calls("linked, reconciliations elsewhere do not matter", account("Property", linked: true), [ entry("r", "reconciliation", "2025-06-01") ], [ set_current("6") ])
      calls("linked, two current anchors", account(linked: true), [ entry("b", "current_anchor", "2025-06-02", "5"), entry("a", "current_anchor", "2025-06-01", "6") ], [ set_current("7") ])
      amounts.each do |amount|
        calls("current balance #{amount}, cash", account, [], [ set_current(amount) ])
        calls("current balance #{amount}, property", account("Property"), [], [ set_current(amount) ])
        calls("current balance #{amount}, linked", account(linked: true), [], [ set_current(amount), set_current(amount) ])
      end
    end

    def reconciling
      days = [ balance(TODAY, "1000", "400"), balance("2025-06-10", "900.1234", "900.1234"), balance("2025-06-05", "-50.5", "25") ]
      existing = [ entry("r", "reconciliation", "2025-06-10", "900"), entry("t", "transaction", "2025-06-05") ]
      [ false, true ].each do |dry|
        label = dry ? "preview" : "save"
        TYPES.each { |type| calls("#{label}: new on #{type}", account(type), [], [ reconcile("1200", TODAY, dry_run: dry) ], balances: days) }
        calls("#{label}: new, no balances", account, [], [ reconcile("1200", TODAY, dry_run: dry) ])
        calls("#{label}: new, balance only in another currency", account, [], [ reconcile("1200", TODAY, dry_run: dry) ], balances: [ balance(TODAY, "7", "3", "EUR") ])
        calls("#{label}: new, balances in two currencies", account(currency: "EUR"), [], [ reconcile("1200", TODAY, dry_run: dry) ], balances: [ balance(TODAY, "7", "3", "EUR"), balance(TODAY, "70", "30") ])
        calls("#{label}: new on a transaction's day", account, existing, [ reconcile("1200", "2025-06-05", dry_run: dry) ], balances: days)
        calls("#{label}: new on a taken day updates it", account, existing, [ reconcile("1200", "2025-06-10", dry_run: dry) ], balances: days)
        %w[opening_anchor current_anchor].each do |kind|
          calls("#{label}: new on the day of the #{kind}", account(currency: "EUR"), [ entry("v", kind, "2025-06-10") ], [ reconcile("1200", "2025-06-10", dry_run: dry) ])
          calls("#{label}: move the #{kind}", account, [ entry("v", kind, "2025-06-10"), entry("t", "transaction", "2025-06-01") ], [ reconcile("1200", TODAY, entry: "v", dry_run: dry) ], balances: days)
        end
        calls("#{label}: change the amount", account, existing, [ reconcile("1200", "2025-06-10", entry: "r", dry_run: dry) ], balances: days)
        calls("#{label}: change nothing", account, existing, [ reconcile("900", "2025-06-10", entry: "r", dry_run: dry) ], balances: days)
        calls("#{label}: change the date", account, existing, [ reconcile("900", TODAY, entry: "r", dry_run: dry) ], balances: days)
        calls("#{label}: change the date to a day without a balance", account, existing, [ reconcile("900", "2025-06-01", entry: "r", dry_run: dry) ], balances: days)
        calls("#{label}: change the date from a day without a balance", account, [ entry("r", "reconciliation", "2025-06-01") ], [ reconcile("900", TODAY, entry: "r", dry_run: dry) ], balances: days)
        calls("#{label}: the entry already has its new values", account, existing, [ reconcile("950", TODAY, entry: "r", dry_run: dry, assigned_first: true) ], balances: days)
        calls("#{label}: move onto another valuation", account, existing + [ entry("s", "reconciliation", TODAY) ], [ reconcile("900", TODAY, entry: "r", dry_run: dry) ], balances: days)
        calls("#{label}: change a transaction", account, existing, [ reconcile("77", "2025-06-10", entry: "t", dry_run: dry) ], balances: days)
        calls("#{label}: no amount", account, existing, [ reconcile(nil, TODAY, dry_run: dry) ])
        calls("#{label}: no amount, with a balance", account, existing, [ reconcile(nil, TODAY, dry_run: dry), reconcile(nil, TODAY, entry: "r", dry_run: dry) ], balances: days)
        calls("#{label}: no date", account, existing, [ reconcile("1", nil, dry_run: dry), reconcile("1", nil, entry: "r", dry_run: dry) ], balances: days)
        calls("#{label}: no amount and no date", account, existing, [ reconcile(nil, nil, dry_run: dry) ], balances: days)
        calls("#{label}: form text", account, existing, [ reconcile("12.34565", "2025-06-10", dry_run: dry, as_text: true), reconcile(nil, nil, dry_run: dry, as_text: true), reconcile(nil, "2025-06-10", dry_run: dry, as_text: true) ], balances: days)
        %w[1995-06-14 1995-06-15 1995-06-16].each { |date| calls("#{label}: dated #{date}", account, existing, [ reconcile("1", date, dry_run: dry), reconcile("1", date, entry: "r", dry_run: dry) ]) }
        calls("#{label}: an old entry, nothing changed", account, [ entry("r", "reconciliation", "1990-01-01", "1") ], [ reconcile("1", "1990-01-01", entry: "r", dry_run: dry) ])
        calls("#{label}: too old, onto a taken day", account, [ entry("r", "reconciliation", "1990-01-01"), entry("s", "reconciliation", "2025-01-01") ], [ reconcile(nil, "1990-01-01", entry: "s", dry_run: dry) ])
        calls("#{label}: in the future", account, [], [ reconcile("1", "2026-01-01", dry_run: dry) ])
        amounts.each { |amount| calls("#{label}: amount #{amount}", account("Investment"), [], [ reconcile(amount, TODAY, dry_run: dry) ], balances: days) }
      end
      calls("preview, then save, then preview again", account, [], [ reconcile("5", TODAY, dry_run: true), reconcile("5", TODAY), reconcile("6", TODAY, dry_run: true) ], balances: days)
    end

    def opening_accounts
      open = ->(name, a, today = TODAY) { add("open", name, { "today" => today, "account" => { "name" => "New", "type" => "Depository", "currency" => "USD", "balance" => "1000" }.merge(a) }) }
      TYPES.each { |type| open.("open a #{type}", { "type" => type }) }
      loan = { "type" => "Loan", "balance" => "900" }
      { "larger" => "1500", "zero" => "0", "negative" => "-3", "with a rounding tie" => "10.00005", "too large" => OVERFLOW }.each { |label, amount| open.("a loan with an initial balance #{label}", loan.merge("initial_balance" => amount)) }
      open.("a loan with a null initial balance", loan.merge("initial_balance" => nil))
      amounts.each { |amount| open.("open with #{amount}", { "balance" => amount }) }
      open.("no name", { "name" => "" })
      open.("a name of spaces", { "name" => "  " })
      open.("no balance", { "balance" => nil })
      open.("no currency", { "currency" => "" })
      open.("nothing filled in", { "name" => "", "balance" => nil, "currency" => "" })
      open.("no balance but an initial balance", loan.merge("balance" => nil, "initial_balance" => "5"))
      open.("on a leap day", {}, "2024-02-29")
      open.("in yen", { "currency" => "JPY" })
    end

    def readers
      look = ->(name, entries, **how) { calls("read: #{name}", how.fetch(:account, account), entries, [ { "op" => "read" } ], today: how.fetch(:today, TODAY)) }
      look.("no entries", [])
      look.("no entries on March 1 of a leap year", [], today: "2024-03-01")
      look.("one transaction", [ entry("t", "transaction", "2025-03-01") ])
      look.("one valuation", [ entry("r", "reconciliation", "2025-03-01") ])
      look.("valuation the day before a transaction", [ entry("t", "transaction", "2025-03-02"), entry("r", "reconciliation", "2025-03-01") ])
      look.("valuation and transaction on one day", [ entry("t", "transaction", "2025-03-01"), entry("r", "reconciliation", "2025-03-01") ])
      look.("valuation the day after a trade", [ entry("t", "trade", "2025-03-01"), entry("r", "reconciliation", "2025-03-02") ])
      look.("only a current anchor", [ entry("c", "current_anchor", "2025-03-01", "12.5") ])
      look.("only future entries", [ entry("t", "transaction", "2025-08-01") ])
      look.("opening anchor after older entries", [ entry("t", "transaction", "2025-01-01"), entry("a", "opening_anchor", "2025-03-01", "12.5") ])
      look.("both anchors", [ entry("a", "opening_anchor", "2025-03-01", "12.5"), entry("c", "current_anchor", "2025-04-01", "-1.0001") ], account: account(linked: true))
      look.("two of each anchor", [ entry("a", "opening_anchor", "2025-03-03", "1"), entry("b", "opening_anchor", "2025-03-01", "2"), entry("c", "current_anchor", "2025-04-04", "3"), entry("d", "current_anchor", "2025-04-02", "4") ])
    end

    # A valuation in another currency takes the account's, even when nothing else changes.
    def other_currencies
      [ "r", nil ].each do |id|
        calls("save: change only the currency#{" (found by its day)" unless id}", account, [ entry("r", "reconciliation", "2025-06-10", "900", "EUR") ],
              [ reconcile("900", "2025-06-10", entry: id) ], balances: [ balance("2025-06-10", "5", "3", "EUR"), balance("2025-06-10", "50", "30") ])
      end
      calls("the valuation on today is in another currency", account("Vehicle"), [ entry("r", "reconciliation", TODAY, "900", "EUR") ], [ set_current("900") ])
    end

    # The same calls with one account object and with a fresh one each time.
    def repeated
      [ true, false ].each do |reuse|
        label = reuse ? "one account object" : "a fresh account object each time"
        %w[Depository CreditCard].each { |type| calls("three new balances in a row, #{label}, #{type}", account(type), [], [ set_current("1100"), set_current("1300"), set_current("1600") ], reuse: reuse) }
        older = [ entry("t", "transaction", "2025-06-01") ]
        calls("set the same dated opening balance twice, #{label}", account, older, [ set_opening("5", "2025-01-01"), set_opening("5", "2025-01-01") ], reuse: reuse)
        calls("move the opening date later, #{label}", account, older, [ set_opening("5", "2025-01-01"), set_opening("5", "2025-02-01"), set_opening("5", "2025-06-01") ], reuse: reuse)
        calls("no entries at first, #{label}", account, [], [ set_opening("5", "2025-01-01"), set_opening("5", "2025-02-01") ], reuse: reuse)
        calls("three balances of a linked account, #{label}", account(linked: true), [], [ set_current("1"), set_current("2", today: "2025-06-16"), set_current("2") ], reuse: reuse)
      end
    end

    # Accounts of every type with up to six entries crowded around the dates the rules look at,
    # and one to three calls.
    def random_ledgers
      320.times do |seed|
        rng = Random.new(4000 + seed)
        pick = ->(list) { list[rng.rand(list.size)] }
        today = Date.iso8601(pick.(%w[2025-06-15 2024-02-29 2025-03-01 2025-01-01 2024-12-31 2026-02-28]))
        dates = [ 0, 0, -1, -2, -5, 1, 3 ].map { |n| today + n } + [ today - 2.years, today - 30.years ].flat_map { |d| [ d - 1, d, d + 1 ] }
        date = -> { pick.(dates).iso8601 }
        amount = -> { pick.([ "0", "1000", (rng.rand(-2_000_000..2_000_000).to_d / 100).to_s("F"), (rng.rand(-99_999_999..99_999_999).to_d / 10_000).to_s("F") ]) }
        asked = -> { pick.([ amount.(), amount.(), (rng.rand(-9_999_999..9_999_999).to_d / 1000 + "0.00005".to_d).to_s("F"), (rng.rand(-99_999_999..99_999_999).to_d / 1_000_000).to_s("F") ]) }
        code = pick.(CODES)
        coin = -> { rng.rand(5).zero? ? pick.(CODES) : code }
        singles = { "opening_anchor" => rng.rand(2), "current_anchor" => rng.rand(3).zero? ? 1 : 0 }
        kinds = singles.flat_map { |kind, n| [ kind ] * n } + Array.new(rng.rand(5)) { pick.(%w[transaction transaction trade reconciliation]) }
        taken = []
        entries = kinds.shuffle(random: rng).each_with_index.filter_map do |kind, i|
          on = date.()
          valuation = %w[reconciliation opening_anchor current_anchor].include?(kind)
          next if valuation && taken.include?(on)
          taken << on if valuation
          entry("e#{i}", kind, on, amount.(), coin.())
        end
        balances = Array.new(rng.rand(6)) { balance(date.(), amount.(), amount.(), coin.()) }.uniq { |b| b.values_at("date", "currency") }
        steps = Array.new(1 + rng.rand(3)) do
          case rng.rand(8)
          when 0..2 then set_current(asked.())
          when 3, 4 then set_opening(asked.(), rng.rand(2).zero? ? nil : date.())
          else
            existing = entries.any? && rng.rand(2).zero? ? pick.(entries)["id"] : nil
            reconcile(rng.rand(12).zero? ? nil : asked.(), rng.rand(15).zero? ? nil : date.(), entry: existing, dry_run: rng.rand(3).zero?)
          end
        end
        calls("ledger #{seed}", account(pick.(TYPES + %w[Depository CreditCard Depository]), amount.(), currency: code, linked: rng.rand(3).zero?), entries, steps, balances: balances, today: today.iso8601)
      end
    end

    # Entries that break a rule besides those on dates and amounts, and names that only look filled in.
    def blank_texts
      nameless = ->(*fields, name: "") { entry(*fields).merge("name" => name) }
      [ "", "  ", "\u00a0\u3000", "\t\n\v\f\r" ].each do |name|
        shown = name.inspect
        calls("change an opening anchor named #{shown}", account, [ nameless.("a", "opening_anchor", "2025-01-10", name: name) ], [ set_opening("100"), set_opening("7"), set_opening("7", "1990-01-01") ])
        calls("cash, adjust an opening anchor named #{shown}", account, [ nameless.("a", "opening_anchor", "2025-01-10", name: name) ], [ set_current("1000"), set_current("7") ])
        calls("linked, change a current anchor named #{shown}", account(linked: true), [ nameless.("c", "current_anchor", "2025-06-14", name: name) ], [ set_current("7") ])
        calls("the valuation on today is named #{shown}", account("Property"), [ nameless.("r", "reconciliation", TODAY, name: name) ], [ set_current("1400"), set_current("100") ])
        [ false, true ].each do |dry|
          calls("#{dry ? "preview" : "save"}: an entry named #{shown}", account, [ nameless.("t", "transaction", "2025-06-01", name: name), nameless.("r", "reconciliation", "2025-06-10", name: name) ],
                [ reconcile("5", TODAY, entry: "t", dry_run: dry), reconcile("5", "2025-06-10", dry_run: dry), reconcile(nil, nil, entry: "r", dry_run: dry), reconcile("100", "2025-06-10", entry: "r", dry_run: dry) ])
        end
        add("open", "a name of #{shown}", { "today" => TODAY, "account" => { "name" => name, "type" => "Vehicle", "currency" => "USD", "balance" => "1" } })
        add("open", "a currency of #{shown}", { "today" => TODAY, "account" => { "name" => "New", "type" => "Vehicle", "currency" => name, "balance" => "1" } })
      end
      calls("the valuation on today has no name and the amount is too large", account("Property"), [ nameless.("r", "reconciliation", TODAY) ], [ set_current(OVERFLOW) ])
      # An anchor keeps its own currency, so that is validated too; a reconciliation replaces it.
      calls("change an opening anchor without a currency", account, [ entry("a", "opening_anchor", "2025-01-10", "100", "") ], [ set_opening("100"), set_opening("7"), set_current("9") ])
      calls("change a current anchor without name and currency", account(linked: true), [ nameless.("c", "current_anchor", "2025-06-14", "100", "") ], [ set_current("7") ])
      calls("no name, no currency, day taken", account(linked: true), [ nameless.("c", "current_anchor", "2025-06-14", "100", ""), entry("r", "reconciliation", TODAY) ], [ set_current("7") ])
      calls("no name, no currency, too old", account, [ nameless.("a", "opening_anchor", "1990-01-10", "100", "") ], [ set_opening("7") ])
      calls("reconcile an entry without a currency", account, [ entry("r", "reconciliation", "2025-06-10", "100", "") ], [ reconcile("100", "2025-06-10", entry: "r") ])
    end

    def edges
      # Text is copied and compared as it is: letter case, SQL wildcards, quotes.
      calls("currencies that differ in case", account(currency: "usd"), [ entry("r", "reconciliation", "2025-06-10", "100", "USD") ], [ reconcile("100", "2025-06-10"), reconcile("6", TODAY) ],
            balances: [ balance("2025-06-10", "5", "3", "USD"), balance("2025-06-10", "50", "30", "usd"), balance(TODAY, "8", "2", "Usd") ])
      calls("a currency with wildcards", account(currency: "U%_"), [], [ reconcile("6", TODAY), set_current("7") ], balances: [ balance(TODAY, "8", "2", "USD"), balance("2025-06-10", "9", "1", "U%_") ])
      calls("a name with wildcards and quotes", account, [ entry("a", "opening_anchor", "2025-01-10").merge("name" => "100%_\\ 'x' \"y\" \u00e9") ], [ set_opening("7"), reconcile("8", "2025-01-10") ])
      # Rounding: ties of either sign, next to a tie, and a difference that is itself a tie.
      %w[-0.00005 -0.00004999 -0.00015 0.00015 0.0001 -0.0001 0.00000000000000000001 -2.67495 2.67485 -999999999999999.9999 -999999999999999.99994 -999999999999999.99995 -0].each do |amount|
        calls("opening balance #{amount}", account, [ entry("a", "opening_anchor", "2025-01-10", "0") ], [ set_opening(amount), set_opening(amount) ])
        calls("current balance #{amount}, cash with an anchor of 0.0001", account("CreditCard", "0.0002"), [ entry("a", "opening_anchor", "2025-01-10", "0.0001") ], [ set_current(amount), set_current(amount) ])
        calls("reconcile at #{amount} with cash below zero", account("Loan"), [], [ reconcile(amount, TODAY, dry_run: true), reconcile(amount, TODAY) ], balances: [ balance(TODAY, "-10.0001", "-20.0003") ])
        add("open", "open a loan of 0.0001 with #{amount}", { "today" => TODAY, "account" => { "name" => "New", "type" => "Loan", "currency" => "KWD", "balance" => "0.0001", "initial_balance" => amount } })
      end
      calls("cash, the moved anchor just fits", account("Depository", "-0.0001"), [ entry("a", "opening_anchor", "2025-01-10", "0") ], [ set_current("999999999999999.9998") ])
      calls("cash, the moved anchor just does not fit", account("Depository", "-0.0001"), [ entry("a", "opening_anchor", "2025-01-10", "0") ], [ set_current("999999999999999.9999") ])
      calls("cash, the moved anchor just does not fit below zero", account("Depository", "0.0001"), [ entry("a", "opening_anchor", "2025-01-10", "0") ], [ set_current("-999999999999999.9999") ])
      calls("the largest split of a balance", account("Investment"), [], [ reconcile("999999999999999.9999", TODAY), reconcile("-999999999999999.9999", TODAY) ], balances: [ balance(TODAY, "-499999999999999.9999", "499999999999999.9999") ])
      # Month ends, leap days and years: the default date, the limit and the day before.
      %w[2025-03-31 2026-02-28 2026-03-01 2028-02-28 2028-02-29 2028-03-01 2100-03-01 2025-12-31 2026-01-01].each do |today|
        on = Date.iso8601(today)
        calls("defaults on #{today}", account, [], [ { "op" => "read" }, set_opening("1") ], today: today)
        calls("oldest entry around two years before #{today}", account, [ entry("t", "transaction", (on - 2.years + 1).iso8601) ], [ { "op" => "read" }, set_opening("1") ], today: today)
        calls("limit on #{today}", account("Property"), [ entry("r", "reconciliation", (on - 30.years + 2).iso8601) ],
              [ reconcile("1", (on - 30.years).iso8601), reconcile("2", (on - 30.years + 1).iso8601, entry: "r"), set_opening("3") ], today: today)
      end
      %w[2024-03-01 2025-03-01 2025-01-01 2025-05-01].each { |date| calls("read: a transaction on #{date}", account, [ entry("t", "transaction", date) ], [ { "op" => "read" } ]) }
      # Ties on a day, and entries of every kind on it.
      calls("everything on one day", account("Investment"), [ entry("t", "transaction", TODAY), entry("u", "trade", TODAY), entry("r", "reconciliation", TODAY), entry("v", "transaction", TODAY) ],
            [ reconcile("5", TODAY), set_current("6"), reconcile("7", TODAY, entry: "u"), reconcile("8", TODAY, entry: "v"), set_opening("9", TODAY) ])
      calls("a trade moves onto a valuation's day", account("Investment"), [ entry("u", "trade", "2025-06-01"), entry("r", "reconciliation", TODAY) ], [ reconcile("7", TODAY, entry: "u"), reconcile("8", "1990-01-01", entry: "u") ])
      calls("a preview of a new day keeps the old day's figures", account("Crypto"), [ entry("a", "opening_anchor", "2025-06-05") ], [ reconcile("7", TODAY, entry: "a", dry_run: true), reconcile("7", nil, entry: "a", dry_run: true), reconcile(nil, "2025-06-05", entry: "a", dry_run: true) ],
            balances: [ balance("2025-06-05", "0", "0"), balance(TODAY, "3", "5") ])
      # The balance is refused by its column although the opening balance would fit.
      { "a small initial balance" => "5", "an initial balance of 0" => "0" }.each do |label, amount|
        [ OVERFLOW, "-999999999999999.99995" ].each { |much| add("open", "a loan of #{much} with #{label}", { "today" => TODAY, "account" => { "name" => "New", "type" => "Loan", "currency" => "USD", "balance" => much, "initial_balance" => amount } }) }
      end
      add("open", "a loan with no name, a balance too large and an initial balance", { "today" => TODAY, "account" => { "name" => "", "type" => "Loan", "currency" => "USD", "balance" => OVERFLOW, "initial_balance" => "5" } })
      # A linked account looks at no other valuation, a manual one at no current anchor.
      calls("linked, then its anchor is reconciled away", account("Investment", linked: true), [ entry("c", "current_anchor", TODAY, "5", "EUR") ], [ reconcile("6", "2025-06-01"), reconcile("7", TODAY), set_current("7"), reconcile("8", "2025-06-02", entry: "c"), set_current("8") ])
      calls("manual, with a current anchor from when it was linked", account, [ entry("c", "current_anchor", "2025-06-01", "5"), entry("a", "opening_anchor", "2025-01-01", "5") ], [ set_current("6"), reconcile("6", "2025-06-01"), set_current("7"), reconcile("9", "2025-05-01"), set_current("8") ])
    end

    # Like random_ledgers with more to go wrong: several anchors of a kind, blank names and
    # currencies, ties below zero, other days.
    def wide_ledgers
      100.times do |seed|
        rng = Random.new(90_000 + seed)
        pick = ->(list) { list[rng.rand(list.size)] }
        today = Date.iso8601(pick.(%w[2025-06-15 2028-02-29 2026-03-01 2025-07-31 2026-01-01 2100-03-01]))
        dates = [ 0, 0, 0, -1, -1, -3, 1 ].map { |n| today + n } + [ today - 2.years, today - 30.years ].flat_map { |d| [ d - 1, d, d + 1, d + 2 ] } + [ today.beginning_of_month, today.end_of_year ]
        date = -> { pick.(dates).iso8601 }
        amount = -> { pick.([ "0", "-0.0001", "250", (rng.rand(-99_999..99_999).to_d / 10_000).to_s("F"), (rng.rand(-9_999_999_999_999..9_999_999_999_999).to_d / 10_000).to_s("F") ]) }
        asked = -> { pick.([ amount.(), "250.00005", "-250.00005", (rng.rand(-9_999_999..9_999_999).to_d / 100_000).to_s("F"), (rng.rand(-99_999_999..99_999_999).to_d / 1_000_000).to_s("F"), rng.rand(9).zero? ? OVERFLOW : "1" ]) }
        coin = -> { rng.rand(5).zero? ? pick.(CODES + [ "usd" ]) : "USD" }
        taken = []
        entries = Array.new(rng.rand(7)) { pick.(%w[transaction trade reconciliation opening_anchor current_anchor]) }.each_with_index.filter_map do |kind, i|
          on = date.()
          valuation = VALUATION_KINDS.include?(kind)
          next if valuation && taken.include?(on)
          taken << on if valuation
          made = entry("e#{i}", kind, on, amount.(), kind != "trade" && rng.rand(12).zero? ? "" : coin.())
          rng.rand(8).zero? ? made.merge("name" => pick.([ "", " ", "\u2003" ])) : made
        end
        balances = Array.new(rng.rand(8)) { balance(date.(), amount.(), amount.(), coin.()) }.uniq { |b| b.values_at("date", "currency") }
        steps = Array.new(1 + rng.rand(4)) do
          case rng.rand(8)
          when 0..2 then set_current(asked.())
          when 3, 4 then set_opening(asked.(), rng.rand(2).zero? ? nil : date.())
          else
            existing = entries.any? && rng.rand(2).zero? ? pick.(entries)["id"] : nil
            reconcile(rng.rand(8).zero? ? nil : asked.(), rng.rand(10).zero? ? nil : date.(), entry: existing, dry_run: rng.rand(3).zero?)
          end
        end
        calls("wide ledger #{seed}", account(pick.(TYPES), amount.(), linked: rng.rand(3).zero?), entries, steps, balances: balances, today: today.iso8601)
      end
    end
end

oracle = AnchorOracle.new
raise "jobs would be sent" unless ActiveJob::Base.queue_adapter.is_a?(ActiveJob::QueueAdapters::TestAdapter)
tables = -> { [ Family, Account, Entry, Valuation, Balance, Sync, PlaidItem ].map(&:count) }
before = tables.()
cases = observations = nil

AnchorOracle.rolled_back do
  names = AnchorOracle.connection.tables - %w[schema_migrations ar_internal_metadata]
  AnchorOracle.connection.execute("TRUNCATE #{names.map { |n| AnchorOracle.connection.quote_table_name(n) }.join(", ")} CASCADE")

  test_layer = AnchorOracle::FIXTURES.join("anchor.json")
  if test_layer.exist?
    # A Ruby test looks at one entry or counts them; the oracle lists them all.
    view = lambda do |actual, key, want|
      case key
      when "entry_count" then actual["entries"].size
      when "valuation_count" then actual["entries"].count { |e| AnchorOracle::VALUATIONS.include?(e["kind"]) }
      when "entry" then actual["entries"].find { |e| e["id"] == want["id"] }&.slice(*want.keys)
      else actual.fetch(key)
      end
    end
    replayed = JSON.parse(test_layer.read)["cases"].each do |c|
      actual = oracle.evaluate(c["op"], c["input"])
      pairs = c["op"] == "calls" ? c["expected"]["calls"].zip(actual["calls"]) : [ [ c["expected"], actual ] ]
      pairs.each_with_index do |(expected, got), i|
        expected.each do |key, want|
          is = view.(got, key, want)
          abort "#{c["id"]} call #{i + 1} #{key}: the Ruby test says #{want.inspect}, Rails says #{is.inspect}" unless is == want
        end
      end
    end
    puts "replayed #{replayed.size} cases of anchor.json: Rails agrees"
  end

  cases = AnchorCases.new.cases.map { |c| c.merge("expected" => oracle.evaluate(c["op"], c["input"])) }
  observations = oracle.observations
end
abort "the database changed" unless tables.() == before

header = {
  "fixture" => "anchor_oracle", "version" => 1, "layer" => "oracle",
  "generated_by" => "bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/anchor.rb",
  "conventions" => "The same as anchor.json, with every field listed. \"raised\" is the exception a call let out; the others are caught by the manager and end up in \"error\".",
  "observations" => observations,
  "case_count" => cases.size, "counts" => cases.map { |c| c["op"] }.tally
}
lines = cases.map { |c| "    " + JSON.generate(c) }.join(",\n")
File.write(AnchorOracle::FIXTURES.join("anchor_oracle.json"), JSON.pretty_generate(header).delete_suffix("\n}") + ",\n  \"cases\": [\n#{lines}\n  ]\n}\n")
puts "wrote #{cases.size} cases: #{cases.map { |c| c["op"] }.tally}"
