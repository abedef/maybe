# Reference data for the Blood `sheet` package, produced by running the real Rails code
# (BalanceSheet, Balance::ChartSeriesBuilder, Account::Chartable).
#
#   bin/dx oracle test/models/balance_sheet_test.rb test/models/balance/chart_series_builder_test.rb \
#     test/models/account/chartable_test.rb                # once per database: loads the schema
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/sheet.rb
#
# Writes blood-trial/fixtures/sheet.json (transcribed from the Ruby tests; the script stops if
# Rails disagrees with a transcribed value) and blood-trial/fixtures/sheet_oracle.json (whatever
# Rails answered). Everything happens in one transaction that is rolled back: it empties the
# tables first, and each case runs in a savepoint of its own.

require "json"
require "active_support/testing/time_helpers"

class SheetOracle
  include ActiveSupport::Testing::TimeHelpers

  FIXTURES = Rails.root.join("blood-trial/fixtures")
  TODAY = Date.new(2025, 6, 15)
  VIEWS = %w[balance cash_balance holdings_balance].freeze
  # The order of the numbers in a balance row, after the date and the flows factor.
  AMOUNTS = %i[start_cash_balance start_non_cash_balance cash_inflows cash_outflows non_cash_inflows non_cash_outflows
               net_market_flows cash_adjustments non_cash_adjustments].freeze
  JSON_UP_TO = 3

  def initialize
    @random = Random.new(20_250_615)
    @tests = []
    @oracles = []
  end

  def run
    ActiveRecord::Base.connection.execute("TRUNCATE families, accounts, balances, exchange_rates, syncs CASCADE")
    test_cases
    sheet_cases
    chart_cases
    account_cases
    net_worth_cases
    audit_cases
    write("sheet", "test", @tests)
    write("sheet_oracle", "oracle", @oracles)
  end

  private
    # --- the world of a case ---------------------------------------------------------

    def evaluate(op, input)
      result = nil
      ActiveRecord::Base.transaction(requires_new: true) do
        travel_to(Time.utc(*(input["today"] || TODAY.iso8601).split("-").map(&:to_i), 12)) do
          load_world(input)
          result = begin
            send("op_#{op}", input)
          rescue Money::Currency::UnknownCurrencyError, ArgumentError, TypeError, NoMethodError, ActiveModel::ValidationError => e
            { "error" => e.class.name, "message" => e.message }
          end
        end
        raise ActiveRecord::Rollback
      end
      result
    end

    def load_world(input)
      @family = Family.create!(name: "home")
      @family.update_columns(currency: input["currency"]) if input["currency"]
      @accounts = input["accounts"].to_h { |a| [ a["id"], create_account(a) ] }
      @names = @accounts.to_h { |name, account| [ account.id, name ] }
      input["rates"].each do |from, to, date, rate|
        ExchangeRate.create!(from_currency: from, to_currency: to, date: date, rate: BigDecimal(rate))
      end
    end

    def create_account(a)
      known = Accountable::TYPES.include?(a["type"])
      account = @family.accounts.create!(
        name: a["id"], currency: a["currency"] || "USD", balance: BigDecimal(a["balance"] || "0"), status: a["status"],
        accountable: (known ? a["type"] : "Depository").constantize.new
      )
      account.update_columns(accountable_type: a["type"]) unless known
      account.update_columns(currency: nil) if a["currency"].nil?
      account.update_columns(balance: nil) if a.key?("balance") && a["balance"].nil?
      Sync.create!(syncable: account) if a["syncing"]
      rows = Array(a["rows"]).map do |date, factor, *amounts|
        numbers = AMOUNTS.zip(amounts.map { |n| BigDecimal(n) }).to_h
        { account_id: account.id, date: date, currency: account.currency || "USD", balance: 0, flows_factor: factor, **numbers }
      end
      Balance.insert_all!(rows) if rows.any?
      account
    end

    def period(input) = Period.custom(start_date: Date.iso8601(input["start_date"]), end_date: Date.iso8601(input["end_date"]))

    def plain(number) = BigDecimal(number.to_s).to_s("F")

    # --- operations -------------------------------------------------------------------

    def op_balance_sheet(input)
      sheet = @family.balance_sheet
      {
        "currency" => sheet.net_worth_money.currency.iso_code,
        "net_worth" => plain(sheet.net_worth_money.amount),
        "syncing" => sheet.syncing?,
        "account_groups" => sheet.account_groups.map(&:key),
        "classification_groups" => sheet.classification_groups.map { |g| describe_classification(g) }
      }
    end

    def describe_classification(group)
      {
        "classification" => group.classification, "name" => group.name, "icon" => group.icon,
        "total" => plain(group.total_money.amount), "syncing" => group.syncing?,
        "groups" => group.account_groups.map { |g| describe_group(g) }
      }
    end

    # The query has no ORDER BY, so accounts are listed in the order the case gives them.
    def describe_group(group)
      rows = group.accounts.sort_by { |row| @accounts.keys.index(@names.fetch(row.id)) }
      {
        "name" => group.name, "color" => group.color, "key" => group.key, "classification" => group.classification,
        "dom_ids" => [ group.dom_id, group.dom_id(tab: :asset), group.dom_id(tab: :all, mobile: true) ],
        "total" => plain(group.total_money.amount), "weight" => plain(group.weight), "syncing" => group.syncing?,
        "accounts" => rows.map { |row| [ @names.fetch(row.id), plain(row.converted_balance), row.syncing? ] }
      }
    end

    def op_chart(input)
      builder = Balance::ChartSeriesBuilder.new(
        account_ids: @accounts.values.map(&:id), currency: input["target"], period: period(input),
        interval: input["interval"], favorable_direction: input["favorable_direction"]
      )
      VIEWS.to_h { |view| [ view, describe_series(builder.send("#{view}_series")) ] }
    end

    def op_account_series(input)
      account = @accounts.values.first
      VIEWS.to_h do |view|
        [ view, describe_series(account.balance_series(period: period(input), view: view, interval: input["interval"])) ]
      end
    end

    def op_account_view(input)
      describe_series(@accounts.values.first.balance_series(period: period(input), view: input["view"]))
    end

    def op_net_worth_series(input)
      { "balance" => describe_series(@family.balance_sheet.net_worth_series(period: period(input))) }
    end

    def describe_series(series)
      currencies = series.values.flat_map { |v| [ v.value, v.trend.current, v.trend.previous ] }.map { |m| m.currency.iso_code }.uniq
      raise "mixed currencies" if currencies.size > 1
      raise "a trend is not of its value" unless series.values.all? { |v| v.trend.current == v.value }
      base = {
        "start_date" => series.start_date.iso8601, "end_date" => series.end_date.iso8601, "interval" => series.interval,
        "currency" => currencies.first, "dates" => series.values.map { |v| v.date.iso8601 },
        "values" => series.values.map { |v| plain(v.value.amount) },
        "previous" => series.values.map { |v| plain(v.trend.previous.amount) }
      }
      return base.merge("trend" => nil, "trend_error" => trend_error(series)) if series.values.empty?
      base["trend"] = { "value" => plain(series.trend.value.amount), "percent" => series.trend.percent.to_s, "color" => series.trend.color }
      # Percentages from 10^8 up are spelled differently by the port; they are left to the series package.
      json = series.to_json
      base["json"] = json if series.values.size <= JSON_UP_TO && !json.match?(/\de\+/)
      base
    end

    def trend_error(series)
      series.trend
      nil
    rescue ActiveModel::ValidationError => e
      e.class.name
    end

    # --- test layer -----------------------------------------------------------------------

    def transcribed(source, name, op, input, expected)
      input = { "accounts" => [], "rates" => [] }.merge(input)
      got = evaluate(op, input)
      expected.each do |key, want|
        have = observed(got, key)
        raise "#{name}: Rails says #{key} is #{have.inspect}, the Ruby test says #{want.inspect}" unless have == want
      end
      @tests << { id: format("sheet-test-%03d", @tests.size + 1), name: name, source: source, op: op, input: input, expected: expected }
    end

    def observed(got, key)
      whole = ->(text) { BigDecimal(text).to_i.to_s }
      totals = ->(i) { got["classification_groups"][i]["groups"].map { |g| [ g["name"], whole.(g["total"]) ] } }
      case key
      when "assets_total" then whole.(got["classification_groups"][0]["total"])
      when "liabilities_total" then whole.(got["classification_groups"][1]["total"])
      when "net_worth" then whole.(got["net_worth"])
      when "asset_groups" then totals.(0)
      when "liability_groups" then totals.(1)
      when "size" then got["balance"]["values"].size
      when "first_value" then whole.(got["balance"]["values"].first)
      when "last_values" then got["balance"]["values"].last(5).map(&whole)
      when "values" then got["balance"]["values"].map(&whole)
      else raise "unknown key #{key}"
      end
    end

    def ago(days) = (TODAY - days).iso8601

    # What test/support/balance_test_helper.rb#create_balance stores.
    def simple_row(date, balance, factor = 1) = [ date, factor, balance.to_s, "0", "0", "0", "0", "0", "0", "0", "0" ]

    def test_cases
      source = ->(name) { "test/models/balance_sheet_test.rb: #{name}" }
      accounts = lambda do |*list|
        list.each_with_index.map do |(type, balance, status), i|
          { "id" => "a#{i + 1}", "type" => type, "status" => status || "active", "currency" => "USD", "balance" => balance.to_s }
        end
      end
      sheet = lambda do |test, step, list, expected|
        transcribed(source.(test), step, "balance_sheet", { "currency" => "USD", "accounts" => accounts.(*list) }, expected)
      end
      sheet.("calculates total assets", "no accounts: assets", [], { "assets_total" => "0" })
      sheet.("calculates total assets", "total assets", [ [ "Depository", 1000 ], [ "OtherAsset", 5000 ], [ "CreditCard", 10000 ] ], { "assets_total" => "6000" })
      sheet.("calculates total liabilities", "no accounts: liabilities", [], { "liabilities_total" => "0" })
      sheet.("calculates total liabilities", "total liabilities", [ [ "CreditCard", 1000 ], [ "OtherLiability", 5000 ], [ "Depository", 10000 ] ], { "liabilities_total" => "6000" })
      sheet.("calculates net worth", "no accounts: net worth", [], { "net_worth" => "0" })
      sheet.("calculates net worth", "net worth", [ [ "CreditCard", 1000 ], [ "Depository", 50000 ] ], { "net_worth" => "49000" })
      sheet.("disabled accounts do not affect totals", "a disabled liability", [ [ "CreditCard", 1000 ], [ "Depository", 10000 ], [ "OtherLiability", 5000, "disabled" ] ],
             { "net_worth" => "9000", "assets_total" => "10000", "liabilities_total" => "1000" })
      sheet.("calculates asset group totals", "asset groups", [ [ "Depository", 1000 ], [ "Depository", 2000 ], [ "Investment", 3000 ], [ "OtherAsset", 5000 ], [ "CreditCard", 10000 ] ],
             { "asset_groups" => [ %w[Cash 3000], %w[Investments 3000], [ "Other Assets", "5000" ] ] })
      sheet.("calculates liability group totals", "liability groups", [ [ "CreditCard", 1000 ], [ "CreditCard", 2000 ], [ "OtherLiability", 3000 ], [ "OtherLiability", 5000 ], [ "Depository", 10000 ] ],
             { "liability_groups" => [ [ "Credit Cards", "3000" ], [ "Other Liabilities", "8000" ] ] })

      chart = lambda do |test, name, list, from, expected, rates: [], target: "USD", favorable: "up"|
        input = {
          "accounts" => list.each_with_index.map { |(type, rows), i| { "id" => "a#{i + 1}", "type" => type, "status" => "active", "currency" => "USD", "rows" => rows } },
          "rates" => rates, "target" => target, "start_date" => ago(from), "end_date" => ago(0), "interval" => "1 day", "favorable_direction" => favorable
        }
        transcribed("test/models/balance/chart_series_builder_test.rb: #{test}", name, "chart", input, expected)
      end
      chart.("balance series with fallbacks and gapfills", "gaps", [ [ "Depository", [ simple_row(ago(3), 1000), simple_row(ago(1), 1100), simple_row(ago(0), 1200) ] ] ], 30,
             { "size" => 31, "first_value" => "0", "last_values" => %w[0 1000 1000 1100 1200] })
      chart.("exchange rates apply locf when missing", "one rate", [ [ "Depository", [ simple_row(ago(2), 1000), simple_row(ago(1), 1100), simple_row(ago(0), 1200) ] ] ], 2,
             { "values" => %w[1000 2200 2400] }, rates: [ [ "USD", "EUR", ago(1), "2" ] ], target: "EUR")
      chart.("combines asset and liability accounts properly", "an asset and a liability",
             [ [ "Depository", [ simple_row(ago(3), 500), simple_row(ago(1), 1000), simple_row(ago(0), 1000) ] ],
               [ "CreditCard", [ simple_row(ago(3), 200, -1), simple_row(ago(2), 200, -1), simple_row(ago(0), 100, -1) ] ] ], 4,
             { "values" => %w[0 300 300 800 900] })
      debt = [ [ "CreditCard", [ simple_row(ago(1), 1000, -1), simple_row(ago(0), 500, -1) ] ] ]
      chart.("when favorable direction is down balance signage inverts", "favorable up", debt, 1, { "values" => %w[-1000 -500] })
      chart.("when favorable direction is down balance signage inverts", "favorable down", debt, 1, { "values" => %w[1000 500] }, favorable: "down")
    end

    # --- oracle layer: the balance sheet ------------------------------------------------

    def oracle(op, name, input)
      input = { "accounts" => [], "rates" => [] }.merge(input)
      id = format("sheet-%s-%03d", op.tr("_", "-"), @oracles.count { |c| c[:op] == op } + 1)
      @oracles << { id: id, name: name, source: "blood-trial/tools/oracle/sheet.rb", op: op, input: input, expected: evaluate(op, input) }
    end

    def sheet(name, list, rates: [], currency: "USD", today: TODAY.iso8601)
      accounts = list.each_with_index.map do |(type, balance, options), i|
        { "id" => "a#{i + 1}", "type" => type, "status" => "active", "currency" => "USD", "balance" => balance, "syncing" => false }.merge(options || {})
      end
      oracle("balance_sheet", name, { "today" => today, "currency" => currency, "accounts" => accounts, "rates" => rates })
    end

    def sheet_cases
      eur = { "currency" => "EUR" }
      types = Accountable::TYPES
      sheet("no accounts", [])
      types.each { |type| sheet("one #{type}", [ [ type, "1234.5678" ] ]) }
      sheet("every type", types.each_with_index.map { |t, i| [ t, "#{100 * (i + 1)}.01" ] })
      sheet("every type, listed backwards", types.reverse.each_with_index.map { |t, i| [ t, "#{100 * (i + 1)}.01" ] })
      sheet("types interleaved", %w[Loan Depository CreditCard Crypto Depository Loan Investment CreditCard].each_with_index.map { |t, i| [ t, "#{i + 1}.5" ] })
      %w[active draft disabled pending_deletion].each do |status|
        sheet("a #{status} asset and liability beside active ones", [ [ "Depository", "10" ], [ "Depository", "5", { "status" => status } ], [ "Loan", "3", { "status" => status } ], [ "Loan", "2" ] ])
        sheet("only #{status} accounts", [ [ "Depository", "5", { "status" => status, "syncing" => true } ], [ "Loan", "3", { "status" => status } ] ])
      end

      # Weights.
      sheet("a zero total has weights of zero", [ [ "Depository", "0" ], [ "Crypto", "0" ] ])
      sheet("groups that cancel out", [ [ "Depository", "50" ], [ "Crypto", "-50" ] ])
      sheet("a group over 100 percent", [ [ "Depository", "150" ], [ "Crypto", "-50" ] ])
      sheet("a negative total", [ [ "Depository", "-150" ], [ "Crypto", "50" ] ])
      sheet("thirds", [ [ "Depository", "1" ], [ "Crypto", "1" ], [ "Vehicle", "1" ] ])
      sheet("sevenths", [ [ "CreditCard", "1" ], [ "Loan", "2" ], [ "OtherLiability", "4" ] ])
      sheet("the smallest amount beside the largest", [ [ "Depository", "0.0001" ], [ "Crypto", "999999999999999.9999" ] ])
      sheet("nearly cancelling groups", [ [ "Depository", "999999999999999.9999" ], [ "Crypto", "-999999999999999.9998" ] ])
      sheet("an overpaid card", [ [ "CreditCard", "-25.5" ], [ "Depository", "100" ] ])
      sheet("more debt than assets", [ [ "Loan", "250000" ], [ "Depository", "1000.01" ] ])

      # Conversion.
      today = TODAY.iso8601
      foreign = [ [ "Depository", "100", eur ], [ "Investment", "7.7777" ], [ "Loan", "33.3333", eur ] ]
      sheet("no rate counts as one", foreign)
      sheet("today's rate", foreign, rates: [ [ "EUR", "USD", today, "1.08765432" ] ])
      sheet("yesterday's rate is not used", foreign, rates: [ [ "EUR", "USD", (TODAY - 1).iso8601, "2" ] ])
      sheet("tomorrow's rate is not used", foreign, rates: [ [ "EUR", "USD", (TODAY + 1).iso8601, "2" ] ])
      sheet("the opposite rate is not used", foreign, rates: [ [ "USD", "EUR", today, "0.5" ] ])
      sheet("a rate into a third currency is not used", foreign, rates: [ [ "EUR", "GBP", today, "0.5" ] ])
      sheet("a rate of zero", foreign, rates: [ [ "EUR", "USD", today, "0" ] ])
      sheet("a negative rate", foreign, rates: [ [ "EUR", "USD", today, "-2" ] ])
      sheet("a rate from a currency to itself is used", foreign, rates: [ [ "USD", "USD", today, "3" ] ])
      sheet("a rate with many places", foreign, rates: [ [ "EUR", "USD", today, "1.123456789012345678" ] ])
      sheet("a tiny rate", foreign, rates: [ [ "EUR", "USD", today, "0.0000000001" ] ])
      sheet("codes compare by letter case", [ [ "Depository", "100", { "currency" => "eur" } ], [ "Depository", "10", eur ] ], rates: [ [ "EUR", "USD", today, "2" ] ])
      sheet("a lower-case family currency", [ [ "Depository", "100", eur ], [ "Depository", "10" ] ], currency: "usd", rates: [ [ "EUR", "USD", today, "2" ], [ "USD", "usd", today, "5" ] ])
      sheet("an account currency nobody knows", [ [ "Depository", "100", { "currency" => "XXQ" } ] ], rates: [ [ "XXQ", "USD", today, "0.25" ] ])
      sheet("a family currency nobody knows", foreign, currency: "XXQ")
      sheet("four currencies into yen",
            [ [ "Depository", "10", { "currency" => "USD" } ], [ "Depository", "20", eur ], [ "Crypto", "0.1234", { "currency" => "GBP" } ], [ "Loan", "5000", { "currency" => "JPY" } ] ],
            currency: "JPY", rates: [ [ "USD", "JPY", today, "144.0725" ], [ "EUR", "JPY", today, "166.3891" ], [ "GBP", "JPY", today, "195.5" ] ])
      sheet("a leap day", foreign, today: "2024-02-29", rates: [ [ "EUR", "USD", "2024-02-29", "1.5" ], [ "EUR", "USD", "2024-02-28", "9" ] ])

      # Syncing.
      sheet("one account syncing", [ [ "Depository", "1", { "syncing" => true } ], [ "Depository", "2" ], [ "Crypto", "3" ], [ "Loan", "4" ] ])
      sheet("a syncing liability", [ [ "Depository", "1" ], [ "Loan", "4", { "syncing" => true } ] ])
      sheet("only a disabled account syncing", [ [ "Depository", "1" ], [ "Loan", "4", { "syncing" => true, "status" => "disabled" } ] ])

      # What the columns allow and the models do not.
      sheet("a balance that is null", [ [ "Depository", nil ], [ "Loan", "1" ] ])
      sheet("a currency that is null", [ [ "Depository", "10", { "currency" => nil } ] ])
      sheet("an account type nobody knows", [ [ "Spaceship", "10" ] ])
      # 34 digits: more than a 96-bit decimal holds.
      sheet("a product of 34 digits", [ [ "Depository", "999999999999999.9999", eur ] ], rates: [ [ "EUR", "USD", today, "1.12345678901234" ] ])

      80.times { |i| random_sheet(i + 1) }
    end

    def random_sheet(number)
      list = Array.new(@random.rand(1..9)) do
        options = { "currency" => %w[USD USD EUR GBP JPY eur][@random.rand(6)], "syncing" => @random.rand(8).zero? }
        options["status"] = %w[draft disabled pending_deletion][@random.rand(3)] if @random.rand(4).zero?
        [ Accountable::TYPES[@random.rand(9)], random_amount, options ]
      end
      currency = %w[USD EUR JPY][@random.rand(3)]
      rates = %w[USD EUR GBP JPY].product([ currency ], [ -1, 0, 1 ]).filter_map do |from, to, offset|
        [ from, to, (TODAY + offset).iso8601, random_rate ] if @random.rand(3).positive? && (from != to || @random.rand(10).zero?)
      end
      sheet("random #{number}", list, currency: currency, rates: rates)
    end

    def random_amount(whole = 7)
      number = BigDecimal(@random.rand(10**@random.rand(1..whole + 4))) / 10_000
      number = number.round(@random.rand(0..4)).to_d
      # PostgreSQL has no negative zero.
      (@random.rand(5).zero? && number.nonzero? ? -number : number).to_s("F")
    end

    def random_rate
      (BigDecimal(@random.rand(1..3 * 10**8)) / 10**@random.rand(6..9)).to_s("F")
    end

    # --- oracle layer: series --------------------------------------------------------------

    def row(date, factor = 1, **amounts)
      [ date, factor, *AMOUNTS.map { |name| (amounts[name] || "0").to_s } ]
    end

    def tracked(id, type, rows, currency: "USD", status: "active")
      { "id" => id, "type" => type, "status" => status, "currency" => currency, "rows" => rows }
    end

    def chart(name, accounts, from, to, target: "USD", interval: "1 day", favorable: "up", rates: [])
      oracle("chart", name, { "accounts" => accounts, "rates" => rates, "target" => target, "start_date" => from, "end_date" => to,
                              "interval" => interval, "favorable_direction" => favorable })
    end

    # Every component different, so that no two columns can be mistaken for each other.
    def full_row(date, factor = 1)
      row(date, factor, start_cash_balance: "1000.0001", start_non_cash_balance: "200.002", cash_inflows: "30.03", cash_outflows: "4.4",
                        non_cash_inflows: "0.5", non_cash_outflows: "0.06", net_market_flows: "7.007", cash_adjustments: "0.8008", non_cash_adjustments: "-0.0909")
    end

    def chart_cases
      wallet = [ tracked("a1", "Depository", [ full_row("2025-01-10") ]) ]
      chart("no accounts", [], "2025-01-09", "2025-01-12")
      chart("no accounts and a currency nobody knows", [], "2025-01-09", "2025-01-12", target: "XXQ")
      chart("a currency nobody knows", wallet, "2025-01-09", "2025-01-12", target: "XXQ")
      chart("an account with no balances", [ tracked("a1", "Depository", []) ], "2025-01-09", "2025-01-12")
      [ [ "up", 1 ], [ "down", 1 ], [ "up", -1 ], [ "down", -1 ] ].each do |favorable, factor|
        chart("every component, factor #{factor}, favorable #{favorable}", [ tracked("a1", factor == 1 ? "Investment" : "Loan", [ full_row("2025-01-10", factor) ]) ],
              "2025-01-09", "2025-01-12", favorable: favorable)
      end
      chart("a liability whose rows kept the default factor of 1", [ tracked("a1", "CreditCard", [ full_row("2025-01-10") ]) ], "2025-01-09", "2025-01-11", favorable: "down")
      chart("an account that changed its factor", [ tracked("a1", "Loan", [ full_row("2025-01-10"), full_row("2025-01-11", -1) ]) ], "2025-01-09", "2025-01-12")
      chart("an unknown favorable direction", wallet, "2025-01-09", "2025-01-11", favorable: "sideways")
      chart("one day", wallet, "2025-01-10", "2025-01-10")
      chart("one day before the balance", wallet, "2025-01-09", "2025-01-09")
      chart("a balance long before the period", wallet, "2025-06-01", "2025-06-03")
      chart("a balance after the period", wallet, "2025-01-01", "2025-01-03")
      chart("a balance on the first day", wallet, "2025-01-10", "2025-01-12")
      chart("a balance on the last day", wallet, "2025-01-08", "2025-01-10")
      chart("rows out of order", [ tracked("a1", "Depository", [ simple_row("2025-01-12", 3), simple_row("2025-01-09", 1), simple_row("2025-01-11", 2) ]) ], "2025-01-08", "2025-01-13")
      chart("a day's change repeats over a gap", [ tracked("a1", "Depository", [ row("2025-01-10", start_cash_balance: "100", cash_inflows: "50") ]) ], "2025-01-10", "2025-01-13")
      chart("lower-case target", wallet, "2025-01-10", "2025-01-11", target: "usd", rates: [ [ "USD", "USD", "2025-01-01", "2" ], [ "USD", "usd", "2025-01-01", "3" ] ])
      chart("the largest amounts", [ tracked("a1", "Depository", [ simple_row("2025-01-10", "999999999999999.9999") ]), tracked("a2", "Crypto", [ simple_row("2025-01-10", "999999999999999.9999") ]) ],
            "2025-01-10", "2025-01-11")
      chart("a product of 34 digits", [ tracked("a1", "Depository", [ simple_row("2025-01-10", "999999999999999.9999") ], currency: "EUR") ],
            "2025-01-10", "2025-01-10", rates: [ [ "EUR", "USD", "2025-01-10", "1.12345678901234" ] ])
      # The aliases end_balance, end_cash_balance and their start_ twins are columns of Balance, so
      # ActiveRecord rounds them to the column's 4 places; the holdings aliases are not.
      half = [ [ "EUR", "USD", "2025-01-01", "0.5" ] ]
      crumbs = ->(id, cash, other) { tracked(id, "Investment", [ row("2025-01-10", start_cash_balance: cash, start_non_cash_balance: other) ], currency: "EUR") }
      chart("half of a ten-thousandth", [ crumbs.("a1", "0.0001", "0.0002") ], "2025-01-10", "2025-01-10", rates: half)
      chart("half of a negative ten-thousandth", [ crumbs.("a1", "-0.0001", "0.0004") ], "2025-01-10", "2025-01-10", rates: half)
      chart("just under half", [ crumbs.("a1", "0.0001", "0.0001") ], "2025-01-10", "2025-01-10", rates: [ [ "EUR", "USD", "2025-01-01", "0.4999" ] ])
      chart("halves are added before they are rounded", [ crumbs.("a1", "0.0001", "0.0001"), crumbs.("a2", "0.0001", "0.0001") ], "2025-01-10", "2025-01-10", rates: half)
      chart("halves that round away from an even digit", [ crumbs.("a1", "0.0005", "0.0009"), crumbs.("a2", "0.0002", "0") ], "2025-01-10", "2025-01-10", rates: [ [ "EUR", "USD", "2025-01-01", "0.3" ], [ "EUR", "USD", "2025-01-02", "0.5" ] ])
      chart("the end of the year 9999", wallet, "9999-12-29", "9999-12-31")
      chart("the end of the year 9999 by week", wallet, "9999-12-20", "9999-12-31", interval: "1 week")
      chart("the end of the year 9999 by month", wallet, "9999-10-31", "9999-12-31", interval: "1 month")
      chart("disabled accounts count when they are asked for", [ tracked("a1", "Depository", [ full_row("2025-01-10") ], status: "disabled") ], "2025-01-10", "2025-01-11")

      # Rates.
      euros = [ tracked("a1", "Depository", [ full_row("2025-01-10") ], currency: "EUR") ]
      span = [ "2025-01-10", "2025-01-14" ]
      chart("no rate", euros, *span)
      chart("a rate from before the period", euros, *span, rates: [ [ "EUR", "USD", "2024-12-01", "1.1" ] ])
      chart("a rate from after the period", euros, *span, rates: [ [ "EUR", "USD", "2025-01-15", "1.1" ] ])
      chart("rates that change during the period", euros, *span, rates: [ [ "EUR", "USD", "2025-01-13", "1.3" ], [ "EUR", "USD", "2025-01-11", "1.1" ], [ "EUR", "USD", "2025-01-09", "0.9" ] ])
      chart("a rate for the last day", euros, *span, rates: [ [ "EUR", "USD", "2025-01-14", "1.4" ] ])
      chart("only the opposite rate", euros, *span, rates: [ [ "USD", "EUR", "2025-01-10", "0.9" ] ])
      chart("a rate of zero", euros, *span, rates: [ [ "EUR", "USD", "2025-01-12", "0" ] ])
      chart("a negative rate", euros, *span, rates: [ [ "EUR", "USD", "2025-01-12", "-1" ] ])
      chart("a rate from a currency to itself is used", wallet, *span, rates: [ [ "USD", "USD", "2025-01-12", "2" ] ])
      chart("a rate for another letter case", euros, *span, rates: [ [ "eur", "USD", "2025-01-10", "2" ] ])
      chart("two currencies", euros + [ tracked("a2", "Loan", [ full_row("2025-01-11", -1) ], currency: "GBP") ], *span, rates: [ [ "EUR", "USD", "2025-01-11", "1.1" ], [ "GBP", "USD", "2025-01-12", "1.25" ] ])

      # Which days are charted.
      dates = [ tracked("a1", "Depository", [ simple_row("2023-01-01", 1), simple_row("2024-02-29", 2), simple_row("2024-03-31", 3), simple_row("2025-02-28", 4) ]) ]
      {
        "1 day" => [ %w[2024-02-27 2024-03-02], %w[2024-12-30 2025-01-02], %w[2025-02-27 2025-03-01] ],
        "1 week" => [ %w[2024-02-01 2024-02-01], %w[2024-02-01 2024-02-07], %w[2024-02-01 2024-02-08], %w[2024-02-01 2024-02-09], %w[2024-02-22 2024-03-14], %w[2024-12-20 2025-01-20] ],
        "1 month" => [ %w[2024-01-31 2024-01-31], %w[2024-01-31 2024-02-28], %w[2024-01-31 2024-02-29], %w[2024-01-31 2024-03-01], %w[2024-01-31 2024-06-30], %w[2025-01-31 2025-06-30],
                       %w[2024-02-29 2025-03-31], %w[2024-01-30 2024-05-30], %w[2024-01-15 2024-06-14], %w[2024-01-15 2024-06-15], %w[2024-08-31 2025-03-31], %w[2020-02-29 2024-03-01] ]
      }.each do |interval, spans|
        spans.each { |from, to| chart("#{interval} from #{from} to #{to}", dates, from, to, interval: interval) }
      end

      160.times { |i| random_chart(i + 1) }
    end

    def random_rows(factor, from, to)
      cash, other = BigDecimal(random_amount), BigDecimal(random_amount)
      (from - 12..to + 3).filter_map do |date|
        next if @random.rand(3).positive?
        flows = Array.new(5) { @random.rand(2).zero? ? BigDecimal(0) : BigDecimal(random_amount(3)).abs }
        adjustments = Array.new(2) { @random.rand(4).zero? ? BigDecimal(random_amount(3)) : BigDecimal(0) }
        numbers = [ cash, other, *flows, *adjustments ]
        cash += (flows[0] - flows[1]) * factor + adjustments[0]
        other += (flows[2] - flows[3]) * factor + flows[4] + adjustments[1]
        [ date.iso8601, factor, *numbers.map { |n| n.zero? ? "0" : n.to_s("F") } ]
      end.shuffle(random: @random)
    end

    def random_accounts(count, from, to)
      Array.new(count) do |i|
        type = Accountable::TYPES[@random.rand(9)]
        factor = type.constantize.classification == "asset" ? 1 : -1
        factor = -factor if @random.rand(12).zero?
        status = @random.rand(4).zero? ? %w[draft disabled pending_deletion][@random.rand(3)] : "active"
        tracked("a#{i + 1}", type, random_rows(factor, from, to), currency: %w[USD USD EUR GBP eur][@random.rand(5)], status: status)
      end
    end

    def random_rates(from, to, target)
      %w[USD EUR GBP].flat_map do |currency|
        next [] if currency == target && @random.rand(8).positive?
        (from - 8..to + 2).filter_map { |date| [ currency, target, date.iso8601, random_rate ] if @random.rand(4).zero? }
      end
    end

    def random_chart(number)
      from = Date.new(2024, 1, 1) + @random.rand(500)
      interval = [ "1 day", "1 day", "1 week", "1 month" ][@random.rand(4)]
      to = from + @random.rand({ "1 day" => 9, "1 week" => 30, "1 month" => 75 }.fetch(interval))
      target = %w[USD EUR][@random.rand(2)]
      chart("random #{number}", random_accounts(@random.rand(1..4), from, to), from.iso8601, to.iso8601, target: target, interval: interval,
            favorable: %w[up down][@random.rand(2)], rates: random_rates(from, to, target))
    end

    def account_cases
      ask = lambda do |name, account, from, to, interval: nil, rates: []|
        oracle("account_series", name, { "accounts" => [ account ], "rates" => rates, "start_date" => from, "end_date" => to, "interval" => interval })
      end
      Accountable::TYPES.each do |type|
        factor = type.constantize.classification == "asset" ? 1 : -1
        ask.("one #{type}", tracked("a1", type, [ full_row("2025-01-10", factor) ]), "2025-01-09", "2025-01-11")
      end
      loan = tracked("a1", "Loan", [ simple_row("2025-01-10", 500, -1), simple_row("2025-03-01", 400, -1) ], currency: "EUR")
      ask.("the family's currency does not matter", loan, "2025-01-09", "2025-01-11", rates: [ [ "EUR", "USD", "2025-01-01", "2" ] ])
      ask.("a rate from the account's currency to itself", loan, "2025-01-09", "2025-01-11", rates: [ [ "EUR", "EUR", "2025-01-01", "2" ] ])
      ask.("an account currency nobody knows", loan.merge("currency" => "XXQ"), "2025-01-09", "2025-01-11")
      ask.("366 days are charted by day", loan, "2024-06-01", "2025-06-01")
      ask.("367 days are charted by week", loan, "2024-06-01", "2025-06-02")
      ask.("a short period by week", loan, "2025-01-01", "2025-01-31", interval: "1 week")
      ask.("a long period by month", loan, "2024-01-31", "2025-06-15", interval: "1 month")
      30.times do |i|
        from = Date.new(2024, 1, 1) + @random.rand(500)
        to = from + @random.rand(8)
        account = random_accounts(1, from, to).first
        ask.("random #{i + 1}", account, from.iso8601, to.iso8601, rates: random_rates(from, to, account["currency"]))
      end

      [ "balance", "cash_balance", "holdings_balance", "", "Balance", "cash", "net_worth" ].each do |view|
        oracle("account_view", "view #{view.inspect}", { "accounts" => [ tracked("a1", "Investment", [ full_row("2025-01-10") ]) ], "start_date" => "2025-01-09", "end_date" => "2025-01-11", "view" => view })
      end
    end

    def net_worth_cases
      ask = lambda do |name, accounts, from, to, currency: "USD", rates: []|
        oracle("net_worth_series", name, { "currency" => currency, "accounts" => accounts, "rates" => rates, "start_date" => from, "end_date" => to })
      end
      ask.("no accounts", [], "2025-01-09", "2025-01-11")
      %w[active draft disabled pending_deletion].each do |status|
        ask.("only a #{status} account", [ tracked("a1", "Depository", [ full_row("2025-01-10") ], status: status) ], "2025-01-09", "2025-01-11")
        ask.("a #{status} loan beside an active account", [ tracked("a1", "Depository", [ full_row("2025-01-10") ]), tracked("a2", "Loan", [ simple_row("2025-01-10", 300, -1) ], status: status) ], "2025-01-09", "2025-01-11")
      end
      ask.("more than a year is still charted by day", [ tracked("a1", "Depository", [ simple_row("2024-06-10", 7) ]) ], "2024-06-01", "2025-06-07")
      ask.("a lower-case family currency", [ tracked("a1", "Depository", [ full_row("2025-01-10") ]) ], "2025-01-10", "2025-01-11", currency: "usd", rates: [ [ "USD", "usd", "2025-01-10", "4" ] ])
      30.times do |i|
        from = Date.new(2024, 1, 1) + @random.rand(500)
        to = from + @random.rand(8)
        currency = %w[USD EUR][@random.rand(2)]
        ask.("random #{i + 1}", random_accounts(@random.rand(1..5), from, to), from.iso8601, to.iso8601, currency: currency, rates: random_rates(from, to, currency))
      end
    end

    # --- oracle layer: cases added by the audit ------------------------------------------------
    # They come last and have a random stream of their own, so the ids and inputs above stay put.

    def audit_cases
      @random = Random.new(20_251_223)
      audit_sheets
      audit_rounding
      audit_days
      audit_rates
      audit_currencies
      audit_accounts
      audit_net_worth
      40.times { |i| crumb_chart(i + 1) }
      25.times { |i| mixed_sheet(i + 1) }
      # 30 decimal places: more than the 28 a 96-bit decimal can have.
      sheet("a product of 30 decimal places", [ [ "Depository", "0.0001", in_currency("EUR") ] ], rates: [ [ "EUR", "USD", TODAY.iso8601, "0.00000000000000000000000001" ] ])
      # 900000000000000.0000499999999500: a 96-bit decimal keeps 13 of the places, which makes it a half.
      chart("a hair under a half, 30 digits long", [ tracked("a1", "Depository", [ simple_row("2025-01-10", "900000000000000") ], currency: "EUR") ], "2025-01-10", "2025-01-10",
            rates: [ [ "EUR", "USD", "2025-01-10", "1.0000000000000000000555555555" ] ])
    end

    def in_currency(code, **more) = { "currency" => code }.merge(more.transform_keys(&:to_s))

    def audit_sheets
      today = TODAY.iso8601
      sheet("a group that cancels out beside one that does not", [ [ "Depository", "50.5" ], [ "Depository", "-50.5" ], [ "Crypto", "10" ] ])
      sheet("both sides negative", [ [ "Depository", "-1.5" ], [ "Loan", "-2.25" ], [ "CreditCard", "-0.0001" ] ])
      sheet("net worth of exactly zero", [ [ "Depository", "77.7777" ], [ "Loan", "77.7777" ] ])
      sheet("equal totals keep the order of the types", [ [ "OtherAsset", "5" ], [ "Vehicle", "5" ], [ "Crypto", "5" ], [ "Depository", "5" ], [ "OtherLiability", "5" ], [ "CreditCard", "5" ] ])
      sheet("only liabilities", [ [ "Loan", "1" ], [ "OtherLiability", "2" ] ])
      sheet("a dozen accounts of two types, interleaved", Array.new(12) { |i| [ %w[Crypto Depository][i % 2], "#{12 - i}.#{i}" ] })
      sheet("every status of every type, all syncing", Accountable::TYPES.product(%w[pending_deletion draft active disabled]).each_with_index.map { |(t, s), i| [ t, "#{i + 1}.1", { "status" => s, "syncing" => true } ] })
      sheet("a draft account syncing", [ [ "Depository", "1", { "status" => "draft", "syncing" => true } ], [ "Loan", "2" ] ])
      sheet("an account pending deletion syncing", [ [ "Depository", "1", { "status" => "pending_deletion", "syncing" => true } ], [ "Loan", "2" ] ])
      sheet("nine of the largest amounts", Accountable::TYPES.map { |t| [ t, "999999999999999.9999" ] })
      sheet("the largest negative amount", [ [ "Depository", "-999999999999999.9999" ], [ "Loan", "999999999999999.9999" ] ])
      sheet("the smallest amount at a rate of ten decimals", [ [ "Depository", "0.0001", in_currency("EUR") ], [ "Crypto", "0.0003", in_currency("EUR") ] ], rates: [ [ "EUR", "USD", today, "0.0000000001" ] ])
      sheet("a converted total is not rounded to cents", [ [ "Depository", "0.0001", in_currency("EUR") ], [ "Depository", "0.0001" ] ], rates: [ [ "EUR", "USD", today, "0.5" ] ])
      sheet("groups that cancel out only after conversion", [ [ "Depository", "100", in_currency("EUR") ], [ "Crypto", "-125" ] ], rates: [ [ "EUR", "USD", today, "1.25" ] ])
      sheet("a rate of zero leaves a side worth nothing", [ [ "Depository", "100", in_currency("EUR") ], [ "Crypto", "5", in_currency("EUR") ] ], rates: [ [ "EUR", "USD", today, "0" ] ])
      sheet("a rate from a currency to itself on another day is not used", [ [ "Depository", "10" ] ], rates: [ [ "USD", "USD", (TODAY - 1).iso8601, "3" ], [ "USD", "USD", (TODAY + 1).iso8601, "4" ] ])
      sheet("rates of three days, listed newest first", [ [ "Depository", "10", in_currency("EUR") ] ], rates: [ [ "EUR", "USD", (TODAY + 1).iso8601, "4" ], [ "EUR", "USD", today, "3" ], [ "EUR", "USD", (TODAY - 1).iso8601, "2" ] ])
      sheet("codes with pattern characters match only themselves", [ [ "Depository", "1", in_currency("E_R") ], [ "Depository", "10", in_currency("E%") ], [ "Depository", "100", in_currency("EUR") ] ],
            rates: [ [ "EUR", "USD", today, "2" ], [ "E%", "USD", today, "3" ] ])
      sheet("codes with spaces match only themselves", [ [ "Depository", "1", in_currency("EUR ") ], [ "Depository", "10", in_currency(" EUR") ] ], rates: [ [ "EUR", "USD", today, "2" ], [ "EUR ", "USD", today, "5" ] ])
      sheet("a target in another letter case is another target", [ [ "Depository", "10", in_currency("EUR") ] ], rates: [ [ "EUR", "usd", today, "2" ] ])
      [ "Usd", "", " USD", "USD ", "US", "$" ].each { |code| sheet("family currency #{code.inspect}", [ [ "Depository", "10" ] ], currency: code, rates: [ [ "USD", "USD", today, "2" ] ]) }
      %w[2024-12-31 2025-01-01 2025-02-28 2025-03-01 2100-02-28].each do |day|
        near = Date.iso8601(day)
        sheet("the rates around #{day}", [ [ "Depository", "10", in_currency("EUR") ] ], today: day, rates: [ [ "EUR", "USD", (near - 1).iso8601, "7" ], [ "EUR", "USD", day, "1.5" ], [ "EUR", "USD", (near + 1).iso8601, "9" ] ])
      end
    end

    # One day whose cash and other balance start and end differently.
    def moving(cash, other, cash_in, other_in, factor = 1)
      row("2025-01-10", factor, start_cash_balance: cash, start_non_cash_balance: other, cash_inflows: cash_in, net_market_flows: other_in)
    end

    def audit_rounding
      crumbs = lambda do |name, rate, rows, favorable: "up", type: "Investment"|
        accounts = rows.each_with_index.map { |r, i| tracked("a#{i + 1}", type, [ r ], currency: "EUR") }
        chart(name, accounts, "2025-01-10", "2025-01-11", favorable: favorable, rates: [ [ "EUR", "USD", "2025-01-01", rate ] ])
      end
      %w[up down].each do |favorable|
        crumbs.("a negative crumb that rounds to zero, favorable #{favorable}", "0.4", [ moving("-0.0001", "0", "0", "0") ], favorable: favorable)
        crumbs.("a positive crumb that rounds to zero, favorable #{favorable}", "0.4", [ moving("0.0001", "0", "0", "0") ], favorable: favorable)
        crumbs.("a debt's crumb that rounds to zero, favorable #{favorable}", "0.4", [ moving("0.0001", "0", "0", "0", -1) ], favorable: favorable, type: "Loan")
        crumbs.("a debt's half, favorable #{favorable}", "0.5", [ moving("0.0001", "0.0002", "0.0002", "0", -1) ], favorable: favorable, type: "Loan")
        crumbs.("a day from a crumb below zero to one above, favorable #{favorable}", "0.4", [ moving("-0.0001", "0", "0.0002", "0") ], favorable: favorable)
        crumbs.("a debt of nothing, favorable #{favorable}", "2", [ moving("0", "0", "0", "0", -1) ], favorable: favorable, type: "Loan")
      end
      crumbs.("the start rounds and the end does not", "0.5", [ moving("0.0001", "0.0003", "0.0001", "0.0001") ])
      crumbs.("the end rounds and the start does not", "0.5", [ moving("0.0002", "0.0004", "0.0001", "0.0002") ])
      crumbs.("a half of cash and a half of holdings make a whole balance", "0.5", [ moving("0.0001", "0.0001", "0", "0") ])
      crumbs.("three halves", "0.5", [ moving("0.0001", "0", "0", "0"), moving("0.0001", "0", "0", "0"), moving("0.0001", "0", "0", "0") ])
      crumbs.("halves of both signs cancel out", "0.5", [ moving("0.0001", "0.0001", "0", "0"), moving("-0.0001", "-0.0001", "0", "0") ])
      crumbs.("an asset's half less a debt's", "0.5", [ moving("0.0003", "0", "0", "0"), moving("0.0002", "0", "0", "0", -1) ])
      crumbs.("a hair under a half", "0.4999999999999999", [ moving("0.0001", "0.0001", "0", "0") ])
      crumbs.("a hair over a half", "0.5000000000000001", [ moving("-0.0001", "-0.0001", "0", "0") ])
      crumbs.("holdings keep twelve places", "0.33333333", [ moving("0", "0.0001", "0", "0.0001") ])
      crumbs.("a negative rate turns a half around", "-0.5", [ moving("0.0001", "0.0001", "0", "0") ])
    end

    def audit_days
      steps = [ tracked("a1", "Depository", [ simple_row("1999-12-31", 1), simple_row("2023-02-28", 2), simple_row("2024-02-28", 3), simple_row("2024-02-29", 4), simple_row("2024-12-31", 5), simple_row("2100-02-28", 6), simple_row("2100-03-01", 7) ]) ]
      {
        "1 month" => [ %w[2023-01-29 2023-04-30], %w[2023-01-30 2023-04-28], %w[2024-01-29 2024-04-29], %w[2024-01-30 2024-04-28], %w[2023-12-31 2024-03-29], %w[2024-10-31 2025-03-01], %w[2100-01-31 2100-04-30],
                       %w[2000-01-31 2000-03-30], %w[2024-05-31 2024-06-29], %w[2024-05-31 2024-06-30], %w[2024-05-31 2024-07-01], %w[2024-12-01 2025-01-01], %w[9999-11-30 9999-12-31] ],
        "1 week" => [ %w[2024-02-22 2024-02-29], %w[2024-02-23 2024-03-01], %w[2024-12-25 2025-01-01], %w[2100-02-22 2100-03-08], %w[2025-03-29 2025-04-01], %w[2025-10-20 2025-11-03] ],
        "1 day" => [ %w[2100-02-27 2100-03-02], %w[2023-12-30 2024-01-02], %w[2025-03-29 2025-03-31], %w[2025-11-01 2025-11-03], %w[1999-12-30 2000-01-02] ]
      }.each do |interval, spans|
        spans.each { |from, to| chart("#{interval} from #{from} to #{to}, again", steps, from, to, interval: interval) }
      end
      chart("a balance between two weekly points", [ tracked("a1", "Depository", [ simple_row("2025-01-05", 5), simple_row("2025-01-09", 9), simple_row("2025-01-10", 10) ]) ], "2025-01-01", "2025-01-17", interval: "1 week")
    end

    def audit_rates
      euros = tracked("a1", "Depository", [ simple_row("2025-01-10", 100), simple_row("2025-01-12", 200) ], currency: "EUR")
      span = %w[2025-01-10 2025-01-13]
      chart("rates into other targets are newer", [ euros ], *span, rates: [ [ "EUR", "USD", "2025-01-09", "2" ], [ "EUR", "GBP", "2025-01-11", "3" ], [ "GBP", "USD", "2025-01-12", "5" ], [ "USD", "EUR", "2025-01-12", "7" ] ])
      chart("a rate that starts with the period's last day", [ euros ], *span, rates: [ [ "EUR", "USD", "2025-01-13", "2" ] ])
      chart("a rate one day after the period", [ euros ], *span, rates: [ [ "EUR", "USD", "2025-01-14", "2" ] ])
      chart("the rate moves while the balance stands still", [ tracked("a1", "Depository", [ simple_row("2025-01-01", 100) ], currency: "EUR") ], *span, rates: %w[10 11 12 13].map { |d| [ "EUR", "USD", "2025-01-#{d}", "1.#{d}" ] })
      chart("a rate that drops to zero and comes back", [ euros ], *span, rates: [ [ "EUR", "USD", "2025-01-10", "2" ], [ "EUR", "USD", "2025-01-11", "0" ], [ "EUR", "USD", "2025-01-12", "3" ] ])
      chart("one of three currencies has no rate", [ euros, tracked("a2", "Crypto", [ simple_row("2025-01-11", 10) ], currency: "GBP"), tracked("a3", "Loan", [ simple_row("2025-01-10", 7, -1) ], currency: "JPY") ], *span,
            rates: [ [ "EUR", "USD", "2025-01-01", "1.1" ], [ "JPY", "USD", "2025-01-11", "0.0069" ] ])
      chart("a balance that falls to zero stays there", [ tracked("a1", "Depository", [ simple_row("2025-01-10", 100), simple_row("2025-01-11", 0) ]) ], *span)
      chart("a debt and an asset of the same size", [ tracked("a1", "Depository", [ simple_row("2025-01-10", 100) ]), tracked("a2", "Loan", [ simple_row("2025-01-10", 100, -1) ]) ], *span)
      chart("from below zero to above", [ tracked("a1", "Depository", [ simple_row("2025-01-10", -100), simple_row("2025-01-11", 50) ]) ], "2025-01-10", "2025-01-11")
      chart("from zero down", [ tracked("a1", "Depository", [ simple_row("2025-01-11", -50) ]) ], "2025-01-10", "2025-01-11")
      chart("accounts whose balances start on different days", [ tracked("a1", "Depository", [ simple_row("2025-01-11", 1) ]), tracked("a2", "Crypto", [ simple_row("2025-01-12", 10) ]), tracked("a3", "Vehicle", [ simple_row("2025-01-20", 100) ]) ], *span)
      chart("an overpaid card and an overdrawn account", [ tracked("a1", "CreditCard", [ simple_row("2025-01-10", -30, -1) ]), tracked("a2", "Depository", [ simple_row("2025-01-10", -20) ]) ], *span)
      chart("the largest debt", [ tracked("a1", "Loan", [ simple_row("2025-01-10", "999999999999999.9999", -1) ]) ], "2025-01-10", "2025-01-10")
      chart("from the smallest amount to a large one", [ tracked("a1", "Depository", [ simple_row("2025-01-10", "0.0001"), simple_row("2025-01-11", "9000") ]) ], "2025-01-10", "2025-01-11")
      chart("codes with pattern characters match only themselves", [ tracked("a1", "Depository", [ simple_row("2025-01-10", 1) ], currency: "E_R"), tracked("a2", "Depository", [ simple_row("2025-01-10", 10) ], currency: "E%") ], *span,
            rates: [ [ "EUR", "USD", "2025-01-10", "2" ], [ "E%", "USD", "2025-01-10", "3" ] ])
    end

    def audit_currencies
      held = [ tracked("a1", "Investment", [ full_row("2025-01-10") ], currency: "EUR"), tracked("a2", "Loan", [ simple_row("2025-01-10", "2000.5", -1) ], currency: "EUR") ]
      %w[EUR GBP JPY KWD CLF INR CHF BTC AUD].each do |code|
        chart("into #{code}", held, "2025-01-10", "2025-01-11", target: code, rates: [ [ "EUR", code, "2025-01-10", "1.23456" ] ])
      end
      [ "Usd", "", " USD", "USD ", "US" ].each { |code| chart("target #{code.inspect}", held, "2025-01-10", "2025-01-10", target: code) }
    end

    def audit_accounts
      ask = lambda do |name, account, from, to, interval: nil, rates: []|
        oracle("account_series", name, { "accounts" => [ account ], "rates" => rates, "start_date" => from, "end_date" => to, "interval" => interval })
      end
      card = [ simple_row("2025-01-10", 500, -1), simple_row("2025-01-11", 0, -1), simple_row("2025-01-12", -20, -1) ]
      ask.("a card paid off and overpaid", tracked("a1", "CreditCard", card), "2025-01-10", "2025-01-12")
      ask.("a liability whose rows kept the default factor", tracked("a1", "Loan", [ simple_row("2025-01-10", 500) ]), "2025-01-09", "2025-01-10")
      ask.("an asset whose rows are those of a debt", tracked("a1", "Vehicle", [ simple_row("2025-01-10", 500, -1) ]), "2025-01-09", "2025-01-10")
      ask.("a lower-case account currency", tracked("a1", "Depository", [ simple_row("2025-01-10", 5) ], currency: "eur"), "2025-01-10", "2025-01-11", rates: [ [ "eur", "eur", "2025-01-10", "2" ], [ "EUR", "EUR", "2025-01-10", "3" ] ])
      ask.("an account in yen", tracked("a1", "Depository", [ simple_row("2025-01-10", "1234567.5") ], currency: "JPY"), "2025-01-09", "2025-01-10")
      ask.("no balances at all", tracked("a1", "OtherLiability", []), "2025-01-09", "2025-01-11")
      ask.("366 days ending on a leap day", tracked("a1", "Depository", card.map { |d, _, *n| [ d, 1, *n ] }), "2023-03-01", "2024-02-29")
      ask.("367 days ending on a leap day", tracked("a1", "Depository", []), "2023-02-28", "2024-02-29")
      %w[draft disabled pending_deletion].each { |status| ask.("a #{status} account has a chart", tracked("a1", "CreditCard", card, status: status), "2025-01-10", "2025-01-12") }
    end

    def audit_net_worth
      ask = lambda do |name, accounts, currency: "USD", rates: []|
        oracle("net_worth_series", name, { "currency" => currency, "accounts" => accounts, "rates" => rates, "start_date" => "2025-01-09", "end_date" => "2025-01-11" })
      end
      types = Accountable::TYPES.each_with_index.map { |t, i| tracked("a#{i + 1}", t, [ simple_row("2025-01-10", 2**i, i < 6 ? 1 : -1) ]) }
      ask.("one of every type", types)
      ask.("every type with statuses in turn", types.each_with_index.map { |a, i| a.merge("status" => %w[active disabled draft pending_deletion][i % 4]) })
      ask.("a currency nobody knows", types.first(1), currency: "XXQ")
      ask.("a currency nobody knows and only disabled accounts", [ types.first.merge("status" => "disabled") ], currency: "XXQ")
      ask.("only debts", types.last(3))
      ask.("into yen at a rate that starts late", types.first(2), currency: "JPY", rates: [ [ "USD", "JPY", "2025-01-11", "150.123456" ] ])
      ask.("a disabled account's currency has the only rate", [ types[0], types[1].merge("currency" => "EUR", "status" => "disabled") ], rates: [ [ "EUR", "USD", "2025-01-01", "2" ] ])
    end

    # Amounts of a few ten-thousandths at rates that leave halves: most totals need rounding.
    def crumb_chart(number)
      from = Date.new(2025, 1, 30)
      to = from + @random.rand(3)
      accounts = Array.new(@random.rand(1..3)) do |i|
        factor = @random.rand(3).zero? ? -1 : 1
        rows = (from - 1..to).filter_map do |date|
          next if @random.rand(3).zero?
          crumb = -> { (BigDecimal(@random.rand(-9..9)) / 10_000).then { |n| n.zero? ? "0" : n.to_s("F") } }
          row(date.iso8601, factor, start_cash_balance: crumb.(), start_non_cash_balance: crumb.(), cash_inflows: crumb.().delete("-"), net_market_flows: crumb.(), cash_adjustments: crumb.())
        end
        tracked("a#{i + 1}", factor == 1 ? "Investment" : "Loan", rows, currency: %w[EUR GBP][@random.rand(2)])
      end
      rates = %w[EUR GBP].product((from - 1..to).to_a).filter_map do |code, date|
        [ code, "USD", date.iso8601, %w[0.5 0.25 0.05 1.5 0.35 0.499 0.4][@random.rand(7)] ] if @random.rand(3).positive?
      end
      chart("crumbs #{number}", accounts, from.iso8601, to.iso8601, favorable: %w[up down][@random.rand(2)], rates: rates)
    end

    def mixed_sheet(number)
      codes = %w[USD EUR GBP JPY KWD usd]
      currency = codes[@random.rand(5)]
      list = Array.new(@random.rand(2..12)) do
        [ Accountable::TYPES[@random.rand(9)], random_amount(9), in_currency(codes[@random.rand(6)], syncing: @random.rand(10).zero?, status: %w[active active draft disabled pending_deletion][@random.rand(5)]) ]
      end
      rates = codes.product(codes, [ -1, 0, 1 ]).filter_map { |from, to, offset| [ from, to, (TODAY + offset).iso8601, random_rate ] if @random.rand(4).zero? }
      sheet("mixed #{number}", list, currency: currency, rates: rates)
    end

    # --- writing ------------------------------------------------------------------------------

    def write(name, layer, cases)
      document = {
        fixture: name, version: 1, layer: layer,
        generated_by: "bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/sheet.rb",
        conventions: {
          amounts: "Decimal numbers as JSON strings; compare by value.",
          rows: "[date, flows_factor, #{AMOUNTS.join(', ')}]",
          rates: "[from, to, date, rate]",
          weight: "BigDecimal's quotient of 32 significant digits, times 100.",
          accounts_in_a_group: "[id, converted balance, syncing], in the order of the input; Rails leaves the order open.",
          json: "The exact text of to_json, for series of up to #{JSON_UP_TO} points.",
          expected: "Test cases list what the Ruby test asserts, oracle cases everything observed. An error is the Ruby class and message."
        },
        case_count: cases.size, counts: cases.group_by { |c| c[:op] }.transform_values(&:size)
      }
      head = JSON.pretty_generate(document).delete_suffix("\n}")
      path = FIXTURES.join("#{name}.json")
      File.write(path, "#{head},\n  \"cases\": [\n#{cases.map { |c| "    #{JSON.generate(c)}" }.join(",\n")}\n  ]\n}\n")
      puts "#{path}: #{cases.size} cases #{document[:counts]}"
    end
end

ActiveRecord::Base.transaction do
  SheetOracle.new.run
  raise ActiveRecord::Rollback
end
