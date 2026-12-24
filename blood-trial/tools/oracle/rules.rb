# Reference data for the Blood `rules` package, produced by running the real Rails code.
#
#   bin/dx oracle test/models/rule_test.rb        # once per database, to load the schema
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/rules.rb
#
# Writes blood-trial/fixtures/rules_oracle.json. First replays the inputs of
# blood-trial/fixtures/rules.json (transcribed from the Ruby tests) and stops if Rails disagrees
# with an expected value there. Cases run in transactions that empty the tables first
# and are rolled back at the end. Every case adds its own rows in a savepoint that is rolled back too,
# so no case sees another's and the database is left as it was found. No Rails code is changed or replaced; the
# clock is stopped with Rails' own `travel_to`, and jobs go to Rails' own test queue.

require "json"
require "active_support/testing/time_helpers"
require_relative "rules_cases"

class RulesOracle
  include ActiveSupport::Testing::TimeHelpers

  FIXTURES = Rails.root.join("blood-trial/fixtures")

  def initialize
    ActiveJob::Base.queue_adapter = :test
    # RuleJob runs outside a transaction, where a job is queued at once. Every case here runs
    # inside one that never commits, so say so explicitly.
    ActiveJob::Base.enqueue_after_transaction_commit = :never
  end

  def evaluate(op, input, worlds)
    result = nil
    ENV["OPENAI_ACCESS_TOKEN"] = "not-a-real-token" if input["ai"]
    travel_to(Time.utc(*(input["today"] || RulesCases::TODAY).split("-").map(&:to_i), 12)) do
      ActiveRecord::Base.transaction(requires_new: true) do
        world = input["world"]
        load_world(world.is_a?(Hash) ? world : worlds.fetch(world)) if world
        result = send("op_#{op}", input)
        raise ActiveRecord::Rollback
      end
    end
    result
  ensure
    ENV.delete("OPENAI_ACCESS_TOKEN")
  end

  private
    def load_world(world)
      @families = Hash.new { |h, k| h[k] = Family.create!(name: k) }
      @families["home"]
      %w[categories tags].each do |kind|
        Array(world[kind]).each { |r| @families[r["family"]].send(kind).create!(id: r["id"], name: r["name"]) }
      end
      Array(world["merchants"]).each do |m|
        if m["family"]
          @families[m["family"]].merchants.create!(id: m["id"], name: m["name"])
        else
          ProviderMerchant.create!(id: m["id"], name: m["name"], source: "plaid")
        end
      end
      accounts = Hash.new do |h, (family, status)|
        h[[ family, status ]] = @families[family].accounts.create!(name: "#{family} #{status}", balance: 0, currency: "USD", status: status, accountable: Depository.new)
      end
      locks = ->(names) { Array(names).to_h { |n| [ n, "2025-01-01T00:00:00Z" ] } }
      @transactions = Array(world["transactions"]).map do |t|
        transaction = Transaction.new(id: t["id"], category_id: t["category"], merchant_id: t["merchant"], locked_attributes: locks.(t["locked"]))
        # Without validation, because imports store entries (a blank name, an old date) that the
        # model would refuse.
        Entry.new(account: accounts[[ t["family"], t["status"] ]], name: t["name"], date: t["date"], amount: BigDecimal(t["amount"]),
                  currency: t.fetch("currency", "USD"), entryable: transaction, locked_attributes: locks.(t["entry_locked"])).save!(validate: false)
        Array(t["tags"]).each { |tag| Tagging.create!(tag_id: tag, taggable: transaction) }
        t["id"]
      end
    end

    def condition(c)
      Rule::Condition.new(condition_type: c["type"], operator: c["operator"], value: c["value"], sub_conditions: Array(c["subs"]).map { |s| condition(s) })
    end

    def build(rule)
      Rule.new(
        family: @families["home"], resource_type: rule.fetch("resource_type", "transaction"), name: rule["name"], effective_date: rule["effective_date"],
        conditions: Array(rule["conditions"]).map { |c| condition(c) },
        actions: Array(rule["actions"]).map { |a| Rule::Action.new(action_type: a["type"], value: a["value"]) }
      )
    end

    # Rows are saved without validation: Rails applies whatever is stored.
    def saved(rule) = build(rule).tap { |r| r.save!(validate: false) }

    # The savepoint keeps the outer transaction usable after a failed query. Only that error rolls
    # it back: what earlier actions wrote before any other error stays, as it does in RuleJob.
    def guarded
      raised = nil
      ActiveRecord::Base.transaction(requires_new: true) do
        yield
      rescue StandardError => e
        raise if e.is_a?(ActiveRecord::StatementInvalid)
        raised = e
      end
      raise raised if raised
      {}
    rescue ActiveRecord::StatementInvalid => e
      { "error" => e.cause.class.name }
    rescue Rule::UnsupportedResourceTypeError, Rule::Registry::UnsupportedConditionError, Rule::Registry::UnsupportedActionError,
           Rule::ConditionFilter::UnsupportedOperatorError => e
      { "error" => e.class.name, "message" => e.message }
    rescue NoMethodError => e
      # `like` on an amount reaches BigDecimal#include?; a missing category or tag is nil.id.
      raise unless [ "undefined method 'include?' for an instance of BigDecimal", "undefined method 'id' for nil" ].include?(e.message)
      { "error" => "NoMethodError", "message" => e.message }
    end

    def op_match(input)
      rule = saved(input["rule"])
      count = ids = nil
      failure = guarded do
        count = rule.affected_resource_count
        ids = rule.send(:matching_resources_scope).pluck(:id)
      end
      return failure if failure.any?
      raise "a transaction matched twice" unless ids.uniq.size == ids.size && ids.size == count
      { "count" => count, "matched" => @transactions.select { |id| ids.include?(id) } }
    end

    def snapshot
      Transaction.where(id: @transactions).includes(:entry, :taggings).to_h do |t|
        [ t.id, { "name" => t.entry.name, "category" => t.category_id, "merchant" => t.merchant_id, "tags" => t.taggings.map(&:tag_id).sort } ]
      end
    end

    def op_apply(input)
      rule = saved(input["rule"])
      before = snapshot
      jobs = ActiveJob::Base.queue_adapter.enqueued_jobs
      jobs.clear
      failure = {}
      # The outcome of the last run.
      input.fetch("runs", 1).times do
        failure = guarded { rule.apply(**(input.key?("ignore_locks") ? { ignore_attribute_locks: input["ignore_locks"] } : {})) }
      end
      after = snapshot
      {
        "after" => @transactions.filter_map { |id| { "id" => id }.merge(after[id]) if after[id] != before[id] },
        "enrichments" => enrichments,
        "jobs" => jobs.map { |j| { "job" => j["job_class"], "transactions" => j["arguments"].last["transaction_ids"].sort } }
      }.merge(failure)
    end

    def enrichments
      rows = DataEnrichment.all.map do |d|
        raise "unexpected enrichment" unless d.source == "rule" && d.metadata == {}
        transaction = d.enrichable_type == "Entry" ? d.enrichable.entryable_id : d.enrichable_id
        { "record" => d.enrichable_type, "transaction" => transaction, "attribute" => d.attribute_name, "value" => d.value }
      end
      rows.sort_by { |r| [ @transactions.index(r["transaction"]), r["attribute"] ] }
    end

    def op_validate(input)
      @families = { "home" => Family.create!(name: "home") }
      rule = build(input["rule"])
      valid = rule.valid?
      { "valid" => valid, "messages" => rule.errors.full_messages, "name" => rule.name }
    end

    # What the list of rules shows about one.
    def op_describe(input)
      rule = saved(input["rule"])
      title = actions = nil
      failure = guarded do
        title = rule.primary_condition_title
        actions = rule.actions.map { |a| { "label" => a.executor.label, "value" => a.value_display } }
      end
      return failure if failure.any?
      { "title" => title, "actions" => actions }
    end

    # What it shows for one action, without asking for the action's label first.
    def op_value(input)
      rule = saved(input["rule"])
      value = nil
      failure = guarded { value = rule.actions.first.value_display }
      failure.any? ? failure : { "value" => value }
    end

    def op_eligible(input)
      saved(input["rule"])
      { "eligible" => Transaction.find(input["transaction"]).eligible_for_category_rule? }
    end

    def op_registry(input)
      mode = Rails.configuration.app_mode
      Rails.configuration.app_mode = "self_hosted".inquiry if input["self_hosted"]
      json = build({}).registry.as_json
      # Records are listed in no defined order.
      sorted = ->(list) { list.map { |x| x.slice(:type, :key, :label, :operators).merge(options: x[:options]&.sort).compact.deep_stringify_keys } }
      { "filters" => sorted.(json[:filters]), "executors" => sorted.(json[:executors]) }
    ensure
      Rails.configuration.app_mode = mode
    end

    # Every character lower() changes, as PostgreSQL does it for ILIKE.
    def op_lower(_input)
      rows = ActiveRecord::Base.connection.select_rows(<<~SQL)
        SELECT c, ascii(lower(chr(c))) FROM generate_series(1, 1114111) c
        WHERE c NOT BETWEEN 55296 AND 57343 AND lower(chr(c)) <> chr(c) ORDER BY c
      SQL
      { "pairs" => rows }
    end
end

oracle = RulesOracle.new
made = RulesCases.new
cases = []
counts = -> { [ Family, Account, Entry, Transaction, Rule, Rule::Condition, Rule::Action, Merchant, Tag, Tagging, Category, DataEnrichment, Sync ].map(&:count) }
before = counts.()
in_empty_tables = lambda do |&work|
  ActiveRecord::Base.transaction do
    ActiveRecord::Base.connection.execute("TRUNCATE families, merchants, data_enrichments, entries, transactions, taggings, syncs CASCADE")
    abort "the tables are not empty: #{counts.()}" unless counts.().all?(&:zero?)
    work.call
    raise ActiveRecord::Rollback
  end
end

test_layer = RulesOracle::FIXTURES.join("rules.json")
if test_layer.exist?
  fixture = JSON.parse(test_layer.read)
  in_empty_tables.() do
    fixture["cases"].each do |c|
      actual = oracle.evaluate(c["op"], c["input"], fixture["worlds"])
      c["expected"].each do |key, want|
        got = actual[key]
        if key == "after"
          rows = got.to_h { |r| [ r["id"], r ] }
          abort "#{c["id"]}: other transactions changed" unless rows.keys == want.map { |w| w["id"] }
          got = want.map { |w| rows[w["id"]].slice(*w.keys) }
        end
        abort "#{c["id"]} #{key}: the Ruby test says #{want.inspect}, Rails says #{got.inspect}" unless got == want
      end
    end
  end
  puts "replayed #{fixture["cases"].size} cases of rules.json: Rails agrees"
end

# In parts, because PostgreSQL slows down when one transaction leaves many dead rows behind.
made.cases.each_slice(100) do |part|
  in_empty_tables.() do
    cases += part.map { |c| c.merge("expected" => oracle.evaluate(c["op"], c["input"], made.worlds)) }
  end
end
abort "the database changed" unless counts.() == before

header = {
  "fixture" => "rules_oracle", "version" => 1, "layer" => "oracle",
  "generated_by" => "bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/rules.rb",
  "conventions" => "The same as rules.json. matched and after are in the order of the world's transactions; after lists every transaction that changed, in full. " \
                   "enrichments are the rows of data_enrichments, by transaction and attribute. The ids of a job are sorted, the jobs are in the order Rails queued them. " \
                   "lower lists every code point PostgreSQL's lower() changes, with what it becomes.",
  "today" => RulesCases::TODAY,
  "case_count" => cases.size, "counts" => cases.map { |c| c["op"] }.tally
}
block = ->(list) { list.map { |x| "    " + x }.join(",\n") }
body = [
  JSON.pretty_generate(header).delete_suffix("\n}"),
  "  \"worlds\": {\n#{block.(made.worlds.map { |name, w| "#{JSON.generate(name)}: #{JSON.generate(w)}" })}\n  }",
  "  \"cases\": [\n#{block.(cases.map { |c| JSON.generate(c) })}\n  ]\n}\n"
].join(",\n")
File.write(RulesOracle::FIXTURES.join("rules_oracle.json"), body)
puts "wrote #{cases.size} cases: #{cases.map { |c| c["op"] }.tally}"
