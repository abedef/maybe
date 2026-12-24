# Generates blood-trial/fixtures/currency_formats.json: every currency as the running Rails app sees
# it, and what it makes of a few amounts. Checks rates/currencies_data.blood.
#
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/currencies.rb
#
# Reads and writes no table.
require "json"

FIELDS = %w[name priority iso_code iso_numeric html_code symbol minor_unit minor_unit_conversion
            smallest_denomination separator delimiter default_format default_precision].freeze
AMOUNTS = %w[1234567.891 -1234.5 0.00000049].freeze

rows = Money::Currency.all.map do |key, fields|
  currency = Money::Currency.new(key)
  FIELDS.each do |f|
    next unless currency.respond_to?(f)
    raise "#{key}.#{f}: #{currency.public_send(f).inspect}" unless currency.public_send(f) == fields[f]
  end
  {
    "code" => currency.iso_code,
    "fields" => fields.slice(*FIELDS),
    "formatted" => AMOUNTS.map { |a| Money.new(BigDecimal(a), currency.iso_code).format }
  }
end

out = Rails.root.join("blood-trial/fixtures/currency_formats.json")
File.write(out, JSON.pretty_generate("source" => "tools/oracle/currencies.rb", "amounts" => AMOUNTS, "currencies" => rows) + "\n")
puts "#{rows.size} currencies"
