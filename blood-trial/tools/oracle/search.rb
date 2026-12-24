# Reference data for the Blood `search` package, produced by running the real Rails code.
#
#   bin/dx oracle test/models/transaction/search_test.rb    # once, to load the schema
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/search.rb
#
# Writes blood-trial/fixtures/search.json (what the Ruby tests assert; the script stops if Rails
# disagrees) and blood-trial/fixtures/search_oracle.json (whatever Rails answers). Every case
# starts from emptied tables in a transaction that is rolled back.
#
# Operations, and the Rails code each one runs:
#   list     TransactionsController#index: its params cleaning, Transaction::Search and pagy, then
#            Transaction::Search#totals; oldest_first is what Assistant::Function::GetTransactions asks for
#   entries  Entry.search (EntrySearch), in both orders
#   text     Api::V1::TransactionsController#apply_search on the family's visible transactions
#   params   TransactionsController#search_params and Transaction::Search's cache key
#   lower    PostgreSQL's lower(), which ILIKE applies to both sides

require "json"
require_relative "search_cases"

class SearchOracle
  FIXTURES = Rails.root.join("blood-trial/fixtures")
  EPOCH = Time.utc(1970, 1, 1)
  FEED = [ { entry: :account }, :category, :merchant, :tags ].freeze

  def evaluate(op, input)
    result = nil
    rolled_back do
      load_world(input) if input["entries"]
      result = send("op_#{op}", input)
    end
    result
  ensure
    Current.reset
  end

  private
    def rolled_back
      ActiveRecord::Base.transaction(requires_new: true) do
        yield
        raise ActiveRecord::Rollback
      end
    end

    # The class of the error in place of the result. The savepoint keeps the transaction usable.
    def or_error
      ActiveRecord::Base.transaction(requires_new: true) { yield }
    rescue ActiveRecord::StatementInvalid => e
      { "error" => e.cause.class.name }
    rescue Pagy::VariableError, Money::Currency::UnknownCurrencyError => e
      { "error" => e.class.name }
    end

    def instant(micros) = EPOCH + Rational(micros, 1_000_000)

    # A trade or valuation is only its entry here: nothing under test reads further.
    # insert_all, not create!: the columns allow NULLs that the validations refuse today.
    def insert(model, rows)
      now = { "created_at" => EPOCH, "updated_at" => EPOCH }
      model.insert_all!(rows.map { |r| now.merge(r) }) unless rows.empty?
    end

    def ids(rows) = Array(rows).to_h { |r| [ r["id"], SecureRandom.uuid ] }

    def load_world(input)
      connection = ActiveRecord::Base.connection
      connection.execute("TRUNCATE families, entries, transactions, categories, merchants, tags, taggings, exchange_rates CASCADE")
      # Lets a case hold references the foreign keys refuse.
      connection.execute("SET LOCAL session_replication_role = replica") if input["unchecked"]

      home = input["family"]
      @families = { "home" => home["id"], "other" => "ffffffff-0000-4000-8000-000000000000" }
      insert(Family, [ { "id" => @families["home"], "name" => "home", "currency" => home["currency"] }, { "id" => @families["other"], "name" => "other", "currency" => "USD" } ])
      insert(Account, input["accounts"].map { |a| { "id" => a["id"], "family_id" => @families.fetch(a["family"]), "name" => a["name"], "status" => a["status"], "currency" => "USD", "balance" => 0, "accountable_type" => "Depository" } })
      categories, merchants, tags = %w[categories merchants tags].map { |k| ids(input[k]) }
      lookup = ->(map, name) { name && (map[name] || SecureRandom.uuid) }
      insert(Category, input["categories"].map { |c| { "id" => categories[c["id"]], "family_id" => @families.fetch(c["family"]), "name" => c["name"], "parent_id" => lookup.(categories, c["parent"]) } })
      insert(Merchant, input["merchants"].map { |m| { "id" => merchants[m["id"]], "name" => m["name"], "type" => "FamilyMerchant" } })
      insert(Tag, input["tags"].map { |t| { "id" => tags[t["id"]], "family_id" => @families.fetch(t["family"]), "name" => t["name"] } })
      insert(ExchangeRate, input["rates"].map { |r| { "from_currency" => r["from"], "to_currency" => r["to"], "date" => r["date"], "rate" => BigDecimal(r["rate"]) } })

      entryables = ids(input["entries"])
      of = ->(type) { input["entries"].select { |e| e["type"] == type } }
      insert(Transaction, of.("Transaction").map { |e| { "id" => entryables[e["id"]], "kind" => e["kind"], "category_id" => lookup.(categories, e["category"]), "merchant_id" => lookup.(merchants, e["merchant"]) } })
      insert(Tagging, of.("Transaction").flat_map { |e| e["tags"].map { |t| { "tag_id" => lookup.(tags, t), "taggable_type" => "Transaction", "taggable_id" => entryables[e["id"]] } } })
      insert(Entry, input["entries"].map do |e|
        { "account_id" => e["account"], "entryable_type" => e["type"], "entryable_id" => entryables[e["id"]], "name" => e["name"], "notes" => e["notes"],
          "date" => e["date"], "amount" => BigDecimal(e["amount"]), "currency" => e["currency"], "excluded" => e["excluded"],
          "created_at" => instant(e["created_at"]), "updated_at" => instant(e["updated_at"]) }
      end)
      connection.execute("SET LOCAL session_replication_role = DEFAULT")
      @names = entryables.invert
    end

    def family = Family.find(@families["home"])

    def controller(klass, params)
      klass.new.tap do |c|
        c.set_request!(ActionDispatch::TestRequest.create)
        c.params = params
      end
    end

    def names(transactions) = transactions.map { |t| @names.fetch(t.id) }

    def op_list(input)
      user = User.new(family: family)
      Current.session = Session.new(user: user)
      c = controller(TransactionsController, input["params"])
      search = nil
      page = or_error do
        c.index
        search = c.instance_variable_get(:@search)
        pagy = c.instance_variable_get(:@pagy)
        rows = c.instance_variable_get(:@transactions).to_a
        oldest = names(search.transactions_scope.chronological.includes(*FEED).to_a)
        { "ids" => names(rows), "count" => pagy.count, "page" => pagy.page, "pages" => pagy.pages, "oldest_first" => oldest }
      end
      return page if page["error"]
      page.merge("totals" => or_error { totals(search) }, "cache_key" => cache_key(search))
    end

    def totals(search)
      t = search.totals
      { "count" => t.count, "income" => plain(t.income_money.amount), "expense" => plain(t.expense_money.amount),
        "income_text" => t.income_money.format, "expense_text" => t.expense_money.format }
    end

    def plain(number) = BigDecimal(number.to_s).to_s("F").delete_suffix(".0")

    def cache_key(search) = "transaction_search_totals/#{search.cache_key_base}"

    def op_entries(input)
      or_error do
        found = family.entries.search(input["params"]["q"])
        label = ->(entries) { entries.map { |e| @names.fetch(e.entryable_id) } }
        { "newest_first" => label.(found.reverse_chronological), "oldest_first" => label.(found.chronological) }
      end
    end

    def op_text(input)
      search = input["params"]["q"]["search"]
      scope = family.transactions.visible
      scope = controller(Api::V1::TransactionsController, { "search" => search }).send(:apply_search, scope) if search.present?
      { "ids" => names(scope.reverse_chronological.to_a) }
    end

    def op_params(input)
      cleaned = controller(TransactionsController, input["params"]).send(:search_params)
      search = Transaction::Search.new(Family.new(id: input["family_id"]), filters: cleaned)
      { "cleaned" => cleaned.to_h, "active_accounts_only" => search.active_accounts_only, "cache_key" => cache_key(search) }
    end

    # Pairs of code points, flattened: each character that lower() changes, then what it becomes.
    def op_lower(_input)
      rows = ActiveRecord::Base.connection.select_rows(<<~SQL)
        SELECT i, ascii(lower(chr(i))) FROM generate_series(1, 1114111) i
        WHERE (i < 55296 OR i > 57343) AND lower(chr(i)) <> chr(i) ORDER BY i
      SQL
      { "pairs" => rows.flatten, "encoding" => ActiveRecord::Base.connection.select_value("SELECT datcollate FROM pg_database WHERE datname = current_database()") }
    end
end

def write_fixture(name, header, cases)
  worlds, short = SearchCases.compact(cases)
  named = worlds.map { |key, world| "    #{key.to_json}: #{JSON.generate(world)}" }.join(",\n")
  lines = short.map { |c| "    " + JSON.generate(c) }.join(",\n")
  File.write(SearchOracle::FIXTURES.join(name), JSON.pretty_generate(header).delete_suffix("\n}") + ",\n  \"worlds\": {\n#{named}\n  },\n  \"cases\": [\n#{lines}\n  ]\n}\n")
  puts "#{name}: #{cases.size} cases, #{cases.map { |c| c["op"] }.tally}"
end

oracle = SearchOracle.new
counts = -> { [ Family, Account, Entry, Transaction, Category, Merchant, Tag, Tagging, ExchangeRate ].map(&:count) }
before = counts.()

tests = SearchCases.from_ruby_tests
tests.each do |c|
  actual = oracle.evaluate(c["op"], c["input"])
  found = actual["ids"] || actual["newest_first"]
  c["expected"].each do |key, want|
    agrees = case key
    when "includes" then (want - found).empty?
    when "excludes" then (want & found).empty?
    when "totals" then actual["totals"].slice(*want.keys) == want
    when "returned" then found.size == want
    when "any" then found.any? == want
    else actual[key] == want
    end
    abort "#{c["id"]} #{key}: the Ruby test says #{want.inspect}, Rails says #{actual.inspect}" unless agrees
  end
end
header = {
  "fixture" => "search", "version" => 1, "layer" => "test",
  "generated_by" => "bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/search.rb",
  "conventions" => "Expected values are the ones the Ruby tests assert, no more. Amounts are decimal text. created_at and updated_at are microseconds since 1970-01-01 UTC. " \
                   "An entry leaves out what is as usual: type Transaction, date 2025-03-10, currency USD, kind standard, no notes, category, merchant or tags, not excluded, " \
                   "updated_at 1741600000000000, created_at the same plus its position. `world` names an entry of `worlds`. Entries are named by their id; accounts have UUIDs because a filter names them by it."
}
write_fixture("search.json", header.merge("case_count" => tests.size), tests)

cases = SearchCases.new.cases.map { |c| c.merge("expected" => oracle.evaluate(c["op"], c["input"])) }
abort "the database changed" unless counts.() == before
write_fixture("search_oracle.json", header.merge("fixture" => "search_oracle", "layer" => "oracle",
  "conventions" => "Expected values are whatever Rails answered. Inputs are as in search.json. An error is the name of the Ruby exception, or of the PostgreSQL one behind it.",
  "case_count" => cases.size), cases)
