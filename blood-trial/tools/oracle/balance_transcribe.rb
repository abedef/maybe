# Transcribes the ledger cases of a Ruby calculator test into a fixture, by running the test.
#
# Every test that calls LedgerTestingHelper#create_account_with_ledger and
# #assert_calculated_ledger_balances runs as usual; this script records what it passed to the two
# helpers. Nothing is copied by hand, and no file is written unless every test passed. The test
# suite runs each test in a transaction and rolls it back.
#
#   bin/dx oracle test/models/balance/reverse_calculator_test.rb     # once: loads the schema
#   bin/dx rails env RAILS_ENV=test PLAID_CLIENT_ID=foo PLAID_SECRET=bar \
#     bundle exec ruby -Itest blood-trial/tools/oracle/balance_transcribe.rb \
#     test/models/balance/reverse_calculator_test.rb rev balance_reverse.json
require_relative "balance_fixture_format"

TEST_FILE, ID_PREFIX, OUTPUT = ARGV.shift(3)
abort "usage: balance_transcribe.rb TEST_FILE ID_PREFIX OUTPUT" unless OUTPUT
require File.expand_path(TEST_FILE)

module LedgerRecorder
  F = BalanceFixtureFormat
  RUNS = []

  def create_account_with_ledger(account:, entries: [], exchange_rates: [], security_prices: [], holdings: [])
    created = super
    raise "security_prices are not transcribed" if security_prices.any?
    @recorded = {
      "account" => F.account(created, cached_balance: account[:balance] || 0, cached_cash: account[:cash_balance] || 0),
      "entries" => entries.map { |e| recorded_entry(e, created.currency) },
      "holdings" => holdings.map { |h|
        { "date_offset" => offset(h[:date]), "ticker" => h[:ticker] }
          .merge(%i[qty price amount].to_h { |k| [ k.to_s, F.decimal(h[k]) ] })
          .merge("currency" => h[:currency] || created.currency)
      },
      "exchange_rates" => exchange_rates.map { |r|
        { "date_offset" => offset(r[:date]), "from" => r[:from], "to" => r[:to], "rate" => F.decimal(r[:rate]) }
      }
    }
    created
  end

  def assert_calculated_ledger_balances(calculated_data:, expected_data:)
    super
    rows = expected_data.map do |data|
      calculated = calculated_data.find { |b| b.date == data[:date].to_date }
      recorded_row(data, calculated)
    end
    method_name = name
    RUNS << @recorded.merge(
      "test" => method_name.delete_prefix("test_").tr("_", " "),
      "line" => method(method_name).source_location.last,
      "expected" => rows,
      "notes" => @notes,
      "newest_first" => calculated_data.map(&:date) == calculated_data.map(&:date).sort.reverse
    )
  end

  private
    def offset(date) = (date.to_date - Date.current).to_i

    def recorded_entry(e, account_currency)
      base = { "type" => e[:type], "date_offset" => offset(e[:date]) }
      case e[:type]
      when "transaction" then base["amount"] = F.decimal(e[:amount])
      when "trade"
        base["ticker"] = e[:ticker]
        base["qty"] = F.decimal(e[:qty])
        base["price"] = F.decimal(e[:price])
        base["amount"] = F.decimal(e[:qty] * e[:price])
      else base["balance"] = F.decimal(e[:balance])
      end
      base.merge("currency" => e[:currency] || account_currency)
    end

    # Only what the test asserts. A bare 0 stands for every flow or adjustment column.
    def recorded_row(data, calculated)
      row = {}
      legacy = data[:legacy_balances] || {}
      row["balance"] = legacy[:balance] if legacy.key?(:balance)
      row["cash_balance"] = legacy[:cash_balance] if legacy.key?(:cash_balance)
      { start: "start_balance", start_cash: "start_cash_balance", start_non_cash: "start_non_cash_balance",
        end_cash: "end_cash_balance", end_non_cash: "end_non_cash_balance", end: "end_balance" }.each do |key, column|
        row[column] = data[:balances][key] if data[:balances]&.key?(key)
      end
      flows = data[:flows]
      flow_columns = %w[cash_inflows cash_outflows non_cash_inflows non_cash_outflows net_market_flows]
      flows = flow_columns.to_h { |c| [ c.to_sym, 0 ] } if flows == 0
      (flows || {}).each do |key, value|
        # The tests write `market_flows:`, a key the helper never reads (it looks for
        # `net_market_flows:`), so the value is not asserted and is not an expected value. The
        # case gets a note when Rails calculated something else.
        if key == :market_flows
          got = calculated.net_market_flows
          (@notes ||= []) << "The Ruby test writes market_flows: #{value} at offset #{offset(data[:date])}, which its helper never checks; Rails calculates net_market_flows #{F.decimal(got)}." if got != value
          next
        end
        assert_includes flow_columns, key.to_s
        row[key.to_s] = value
      end
      adjustments = data[:adjustments]
      adjustments = { cash_adjustments: 0, non_cash_adjustments: 0 } if adjustments == 0
      (adjustments || {}).each { |key, value| row[key.to_s] = value }
      { "date_offset" => offset(data[:date]) }.merge(row.sort_by { |k, _| F::AMOUNTS.index(k) }.to_h { |k, v| [ k, F.decimal(v) ] })
    end
end

classes = ActiveSupport::TestCase.descendants.select { |c| c.include?(LedgerTestingHelper) }
abort "no ledger tests in #{TEST_FILE}" if classes.empty?
classes.each { |c| c.prepend(LedgerRecorder) }
test_count = classes.sum { |c| c.methods_matching(/\Atest_/).size }
calculator = classes.first.name.delete_suffix("Test")

class PassGate < Minitest::AbstractReporter
  attr_reader :failed, :count
  def record(result) = (@count = (@count || 0) + 1; @failed ||= !result.passed?)
  def passed? = !@failed
end
GATE = PassGate.new
module Minitest
  def self.plugin_ledger_gate_init(_options) = reporter << GATE
end
Minitest.extensions << "ledger_gate"

Minitest.after_run do
  abort "tests failed: nothing written" unless GATE.passed? && GATE.count == test_count
  cases = LedgerRecorder::RUNS.group_by { |r| r["line"] }.sort.each_with_index.map do |(line, runs), i|
    first = runs.first
    same = runs.all? { |r| r.values_at("entries", "holdings", "exchange_rates", "expected") == first.values_at("entries", "holdings", "exchange_rates", "expected") }
    abort "line #{line}: runs of one test differ in more than the account" unless same
    accounts = if runs.one?
      { "account" => first["account"] }
    else
      { "account_variants" => runs.map { |r| { "variant_id" => r["account"]["type"] }.merge(r["account"]) } }
    end
    {
      "id" => format("%s-%02d", ID_PREFIX, i + 1),
      "name" => first["test"],
      "source" => "#{TEST_FILE}:#{line}",
      **accounts,
      "entries" => first["entries"],
      "holdings" => first["holdings"],
      "security_prices" => [],
      "exchange_rates" => first["exchange_rates"],
      "assert_dates" => "exact_set",
      "expected" => first["expected"],
      "notes" => first["notes"]
    }.compact
  end
  BalanceFixtureFormat.write(File.join(BalanceFixtureFormat::FIXTURES, OUTPUT), {
    "schema_version" => 1,
    "target" => "#{calculator}#calculate",
    "layer" => "test",
    "generated_by" => "blood-trial/tools/oracle/balance_transcribe.rb",
    "conventions" => BalanceFixtureFormat::CONVENTIONS.merge(
      "expected" => "Rows hold only the fields the Ruby test asserts for that date. start_balance and the end_* fields are recomputed by the Ruby helper with the generated-column formulas.",
      "assert_dates" => "exact_set: the calculated rows must cover exactly the expected dates."
    ),
    "row_invariants" => [
      "cash_balance == start_cash_balance + (cash_inflows - cash_outflows) * flows_factor + cash_adjustments",
      "balance == cash_balance + start_non_cash_balance + (non_cash_inflows - non_cash_outflows) * flows_factor + net_market_flows + non_cash_adjustments"
    ],
    "row_invariants_source" => "test/support/ledger_testing_helper.rb:277",
    "cases" => cases
  })
  puts "#{cases.size} cases, #{LedgerRecorder::RUNS.size} runs, newest first: #{LedgerRecorder::RUNS.all? { |r| r["newest_first"] }}"
end
