# The JSON shape of fixtures/balance_*.json, shared by balance_transcribe.rb and
# balance_oracle.rb. The shape is that of fixtures/balance_forward.json, schema_version 1.
require "bigdecimal"
require "json"

module BalanceFixtureFormat
  FIXTURES = File.expand_path("../../fixtures", __dir__)

  AMOUNTS = %w[
    balance cash_balance start_balance start_cash_balance start_non_cash_balance
    end_cash_balance end_non_cash_balance end_balance
    cash_inflows cash_outflows non_cash_inflows non_cash_outflows
    net_market_flows cash_adjustments non_cash_adjustments
  ].freeze

  # The columns Postgres computes (db/schema.rb, "balances").
  GENERATED = %w[start_balance end_cash_balance end_non_cash_balance end_balance].freeze

  CONVENTIONS = {
    "dates" => "Every date is an integer 'date_offset' in days relative to 'today' (0 = Date.current).",
    "money" => "Decimal strings. Compare numerically, not textually.",
    "account" => "'balance' is the cached accounts.balance column, which the reverse calculator falls back to. A case has either 'account' (one run) or 'account_variants' (one run per variant).",
    "order" => "'expected' lists rows in the order the calculator returned them: newest first for the reverse calculator, oldest first for the forward one."
  }.freeze

  module_function

  # At least 4 decimal places, never an exponent, and no negative zero.
  def decimal(value)
    d = BigDecimal(value.to_s)
    return "0.0000" if d.zero?
    whole, fraction = d.to_s("F").split(".")
    "#{whole}.#{(fraction || "").sub(/0+\z/, "").ljust(4, "0")}"
  end

  def account(account, cached_balance:, cached_cash:)
    {
      "type" => account.accountable_type,
      "classification" => account.classification,
      "balance_type" => account.balance_type.to_s,
      "currency" => account.currency,
      "balance" => decimal(cached_balance),
      "cash_balance" => decimal(cached_cash),
      "expected_flows_factor" => account.classification == "asset" ? 1 : -1
    }
  end

  # One line per entry, holding, rate and row, so that a diff shows which one changed.
  def write(path, document)
    lines = JSON.pretty_generate(document).gsub(/\{\n\s+"(date_offset|type)": [^{}\[\]]*\}/) do |object|
      JSON.generate(JSON.parse(object)).gsub('":', '": ').gsub(',"', ', "')
    end
    File.write(path, lines + "\n")
    puts "wrote #{path}"
  end
end
