# Reference values for the CSV import port, produced by running the app's own import models.
#
#   bin/dx rails sh -c 'RAILS_ENV=test bin/rails runner blood-trial/tools/oracle/import.rb'
#
# (The test database must have its schema: `bin/dx oracle test/models/account_import_test.rb`
# creates it.) It does two things:
#
# 1. Runs every case of fixtures/import_tests.json, whose expected values were transcribed from
#    the Ruby tests, and stops if the app disagrees with one of them. That file is only read.
# 2. Rewrites fixtures/import.json from the inputs in import_cases.rb. Expected values are never
#    written by hand: change an input there and run this again.
#
# Every case runs in a transaction that is rolled back, so the database is left as it was. Time
# is stopped at the case's `today`, UTC. The one thing replaced is Security::Resolver#resolve,
# which would call a price provider over the network; the replacement finds or creates the
# security by ticker and exchange.

require "json"
require "active_support/testing/time_helpers"
require_relative "import_cases"

abort "run with RAILS_ENV=test" unless Rails.env.test?

class Security::Resolver
  def resolve
    Security.find_or_create_by!(ticker: @symbol, exchange_operating_mic: @exchange_operating_mic)
  end
end

# Ids of the accounts and entries saved one by one, in order: neither has a column that tells.
SAVED = []
[ Account, Entry ].each { |model| model.after_create { SAVED << id } }

module ImportOracle
  extend ActiveSupport::Testing::TimeHelpers

  FIXTURES = Rails.root.join("blood-trial/fixtures")
  ROW_FIELDS = %w[account date qty ticker exchange_operating_mic price amount currency name category tags entity_type notes]
  LABELS = %w[date amount name category tags account qty ticker exchange_operating_mic price entity_type notes currency]
  STEPS = {
    "category" => Import::CategoryMapping, "tag" => Import::TagMapping,
    "account" => Import::AccountMapping, "account_type" => Import::AccountTypeMapping
  }

  module_function

  def run(op, input)
    result = nil
    travel_to(Time.utc(*(input["today"] || "2025-06-15").split("-").map(&:to_i), 12)) do
      ActiveRecord::Base.transaction(requires_new: true) do
        result = send("op_#{op}", input)
        raise ActiveRecord::Rollback
      end
    end
    result
  end

  # --- operations ---

  def op_parse(input)
    table = Import.parse_csv_str(input["csv"], col_sep: input["col_sep"])
    { "headers" => table.headers, "rows" => table.map(&:fields) }
  rescue CSV::MalformedCSVError
    { "error" => "malformed_csv" }
  end

  def op_sanitize(input)
    { "text" => TransactionImport.new(number_format: input["number_format"]).send(:sanitize_number, input["value"]) }
  end

  def op_amount_text(input)
    row = build_import({}).rows.build(date: "01/01/2024", currency: "USD", amount: input["text"])
    row.valid?
    { "is_number" => row.errors[:amount].exclude?("is not a number"), "to_d" => input["text"].to_d.to_s }
  end

  def op_date(input)
    row = build_import("date_format" => input["date_format"]).rows.build(date: input["text"], currency: "USD", amount: "1")
    row.valid?
    { "errors" => row.errors[:date], "iso" => iso(row) }
  end

  def op_row(input)
    import = build_import(input)
    describe_row(import.rows.build(input["row"]))
  end

  def op_columns(input)
    import = build_import(input)
    {
      "column_keys" => import.column_keys.map(&:to_s),
      "required_column_keys" => import.required_column_keys.map(&:to_s),
      "mapping_steps" => import.mapping_steps.map { |s| STEPS.key(s) },
      "max_row_count" => import.max_row_count
    }
  end

  def op_import(input)
    import = build_import(input)
    out = {}
    begin
      out["headers"] = import.csv_headers
      out["upload_ok"] = !(import.csv_headers.empty? || import.csv_rows.count.zero?)
      out["amount_type_values"] = import.selectable_amount_type_values if import.is_a?(TransactionImport)
    rescue CSV::MalformedCSVError
      return { "error" => "malformed_csv" }
    end
    file_order = import.generate_rows_from_csv.map { |inserted| inserted["id"] }
    import = in_file_order(import, file_order)
    (input["row_edits"] || []).each { |e| row = import.rows[e["row"]]; row.assign_attributes(e["set"]); row.save!(validate: false) }
    in_file_order(import, file_order).sync_mappings
    apply_choices(import, input["choices"] || [])
    import = in_file_order(import, file_order)

    out["rows"] = import.rows.map { |r| describe_row(r) }
    out["mappings"] = import.mapping_steps.to_h { |step| [ STEPS.key(step), describe_mappings(import, step) ] }
    out["dry_run"] = import.dry_run.transform_keys(&:to_s)
    out["cleaned"] = import.cleaned?
    out["publishable"] = import.publishable?
    out["has_unassigned_account"] = import.has_unassigned_account?
    out["requires_account"] = import.requires_account?
    out["publish"] = publish(import) if input["publish"]
    out
  end

  # --- helpers ---

  def build_import(input)
    @family = Family.create!(name: "Oracle", currency: input["family_currency"] || "USD")
    catalog = input["catalog"] || {}
    (catalog["accounts"] || []).each { |n| create_account(n) }
    (catalog["categories"] || []).each { |n| @family.categories.create!(name: n, color: "#4da568", lucide_icon: "shapes") }
    (catalog["tags"] || []).each { |n| @family.tags.create!(name: n) }
    account = input["account"] && @family.accounts.find_by!(name: input["account"])

    import = @family.imports.create!(type: input["type"] || "TransactionImport", account: account)
    attrs = input.slice("date_format", "number_format", "signage_convention", "amount_type_strategy", "amount_type_inflow_value", "col_sep")
    (input["columns"] || {}).each do |key, label|
      raise "unknown column #{key}" unless LABELS.include?(key)
      attrs["#{key}_col_label"] = label
    end
    attrs["raw_file_str"] = input["csv"] if input.key?("csv")
    import.update!(attrs)
    import
  end

  def create_account(name)
    @family.accounts.create!(name: name, balance: 0, currency: @family.currency, accountable: Depository.new)
  end

  # The import read again, with its rows loaded in the order the file has them. The rows have
  # random uuid keys and one shared created_at, and the app reads them with no ORDER BY: Postgres
  # may give them in any order, and moves an edited row. The ids the insert returned are the one
  # sure trace of file order.
  def in_file_order(import, file_order)
    import = Import.find(import.id)
    rows = import.rows.to_a.sort_by { |r| file_order.index(r.id) }
    import.association(:rows).target = rows
    import
  end

  def iso(row)
    row.date_iso
  rescue Date::Error, TypeError
    nil
  end

  def describe_row(row)
    row.valid?
    row.attributes.slice(*ROW_FIELDS).merge(
      "errors" => row.errors.map { |e| { "attribute" => e.attribute.to_s, "message" => e.message, "full_message" => e.full_message } },
      "date_iso" => iso(row),
      "signed_amount" => row.signed_amount.to_s,
      "tags_list" => row.tags_list
    )
  end

  def describe_mappings(import, step)
    keys = step.mappables_by_key(import).keys
    by_key = import.mappings.where(type: step.name).index_by(&:key)
    raise "a value has no mapping" if (keys - by_key.keys).any?
    # A choice may name a value the rows do not hold, as the Ruby tests do; those come last.
    (keys | by_key.keys.sort).map do |key|
      m = by_key.fetch(key)
      {
        "key" => key, "resource" => m.mappable&.name, "value" => m.value,
        "create" => m.create_when_empty, "valid" => m.valid?, "uses" => m.values_count
      }
    end
  end

  def apply_choices(import, choices)
    choices.each do |c|
      mapping = import.mappings.find_or_initialize_by(type: STEPS.fetch(c["step"]).name, key: c["key"])
      mapping.create_when_empty = c["create"] || false
      mapping.value = c["value"]
      mapping.mappable = c["resource"] && find_resource(c["step"], c["resource"])
      mapping.save!(validate: false)
    end
  end

  def find_resource(step, name)
    { "category" => @family.categories, "tag" => @family.tags, "account" => @family.accounts }.fetch(step).find_by!(name: name)
  end

  def names
    { "accounts" => @family.accounts.pluck(:name), "categories" => @family.categories.pluck(:name), "tags" => @family.tags.pluck(:name) }
  end

  # What Import#publish does around import!, without the family sync it enqueues.
  def publish(import)
    return { "error" => "too_many_rows" } if import.send(:row_count_exceeded?)
    return { "error" => "not_publishable" } unless import.publishable?
    before = names
    SAVED.clear
    result = nil
    begin
      ActiveRecord::Base.transaction(requires_new: true) { result = import.send(:import!) }
    rescue => e
      return { "error" => "import_failed", "message" => e.message }
    end
    @family.reload
    out = { "created" => names.to_h { |k, v| [ k, (v - before[k]).sort ] } }
    if import.is_a?(AccountImport)
      out["created"]["accounts"] = []
      out["accounts"] = import.accounts.sort_by { |a| SAVED.index(a.id) }.map do |a|
        { "name" => a.name, "balance" => a.balance.to_s, "currency" => a.currency, "type" => a.accountable_type }
      end
    else
      entries = Entry.where(import_id: import.id).to_a
      # A bulk insert returns the ids of the transactions or trades; Mint saves entries one by one.
      entries.sort_by! { |e| result.respond_to?(:ids) ? result.ids.index(e.entryable_id) : SAVED.index(e.id) }
      out[import.is_a?(TradeImport) ? "trades" : "transactions"] = entries.map { |e| describe_entry(e) }
    end
    out
  end

  def describe_entry(entry)
    base = {
      "account" => entry.account.name, "date" => entry.date.iso8601, "amount" => entry.amount.to_s,
      "currency" => entry.currency, "name" => entry.name
    }
    if entry.entryable.is_a?(Trade)
      t = entry.entryable
      base.merge("qty" => t.qty.to_s, "price" => t.price.to_s, "ticker" => t.security.ticker, "exchange_operating_mic" => t.security.exchange_operating_mic)
    else
      base.merge("notes" => entry.notes, "category" => entry.entryable.category&.name, "tags" => entry.entryable.tags.map(&:name).sort)
    end
  end

  # Whether `got` has everything `want` states. A hash in `want` may leave members out.
  def differences(want, got, path = "")
    case want
    when Hash
      return [ "#{path}: want an object, got #{got.inspect}" ] unless got.is_a?(Hash)
      want.flat_map { |k, v| differences(v, got[k], "#{path}/#{k}") }
    when Array
      return [ "#{path}: want #{want.size} items, got #{got.inspect}" ] unless got.is_a?(Array) && got.size == want.size
      want.each_with_index.flat_map { |v, i| differences(v, got[i], "#{path}/#{i}") }
    else
      want == got ? [] : [ "#{path}: want #{want.inspect}, got #{got.inspect}" ]
    end
  end

  def check_test_layer
    cases = JSON.parse(FIXTURES.join("import_tests.json").read)["cases"]
    bad = cases.flat_map { |c| differences(c["expected"], run(c["op"], c["input"]), c["id"]) }
    abort "the app disagrees with import_tests.json:\n#{bad.join("\n")}" if bad.any?
    puts "import_tests.json: #{cases.size} cases agree with the app"
  end

  def write_oracle_layer
    cases = ImportOracleCases.all.map do |c|
      c.merge("expected" => run(c["op"], c["input"]))
    end
    ids = cases.map { |c| c["id"] }
    abort "duplicate ids: #{ids.tally.select { |_, n| n > 1 }.keys}" if ids.uniq.size != ids.size
    head = {
      "fixture" => "import", "version" => 1,
      "generated_by" => "blood-trial/tools/oracle/import.rb",
      "conventions" => {
        "decimals" => "Decimal numbers are JSON strings; compare numerically.",
        "origin" => "Every expected value was produced by running the Rails models; see spec/import.md.",
        "today" => "The day the case runs on (UTC). 2025-06-15 when the input does not say.",
        "columns" => "Import row field to CSV header label; a field left out has a nil label."
      },
      "case_count" => cases.size
    }
    body = cases.map { |c| "    #{JSON.generate(c)}" }.join(",\n")
    File.write(FIXTURES.join("import.json"), "#{JSON.pretty_generate(head).delete_suffix("\n}")},\n  \"cases\": [\n#{body}\n  ]\n}\n")
    puts "import.json: #{cases.size} cases (#{cases.map { |c| c["op"] }.tally})"
  end
end

ActiveRecord::Base.logger = nil
counts = -> { [ Family, Import, Import::Row, Import::Mapping, Account, Entry, Category, Tag, Security ].map(&:count) }
before = counts.call
ImportOracle.check_test_layer
ImportOracle.write_oracle_layer
abort "the database changed" unless counts.call == before
