# The inputs of search.rb. No expected value of the oracle layer is written here; the ones in
# from_ruby_tests are what the Ruby tests assert, and search.rb checks them against Rails.

class SearchCases
  HOME = { "id" => "aaaaaaaa-0000-4000-8000-000000000000", "currency" => "USD" }.freeze
  CHECKING, CARD, LOAN, FAR = (1..4).map { |n| "cccccccc-0000-4000-8000-00000000000#{n}" }
  KINDS = %w[standard funds_movement cc_payment loan_payment one_time].freeze
  DAY = "2025-03-10".freeze

  # What an entry has when a fixture does not say: `compact` leaves these out. An entry also
  # counts one microsecond from CREATED for each entry before it.
  CREATED = 1_741_600_000_000_000
  DEFAULTS = { "type" => "Transaction", "notes" => nil, "date" => DAY, "currency" => "USD", "excluded" => false, "kind" => "standard", "category" => nil, "merchant" => nil, "tags" => [], "updated_at" => CREATED }.freeze

  attr_reader :cases

  # The cases as written to a file: no default values, and a world several cases share once, by name.
  def self.compact(cases)
    worlds = {}
    uses = cases.map { |c| c["input"].except("params") }.tally
    short = cases.map do |c|
      world = c["input"].except("params")
      next c unless world["entries"]
      slim = world.merge("entries" => world["entries"].each_with_index.map { |e, i| e.reject { |k, v| k == "created_at" ? v == CREATED + i : DEFAULTS.key?(k) && DEFAULTS[k] == v } })
      input = uses[world] > 1 ? { "world" => (worlds[slim] ||= "world-#{worlds.size + 1}") } : slim
      c.merge("input" => input.merge(c["input"].slice("params")))
    end
    [ worlds.invert, short ]
  end

  def initialize
    @cases = []
    no_filter
    types
    amounts
    dates
    text
    text_anywhere
    accounts
    categories
    merchants
    tags
    totals
    nulls
    ordering
    pages
    parameters
    combined
    random_worlds
    entry_search
    add("lower", "every character PostgreSQL lowercases", {})
  end

  # --- what the Ruby tests assert ------------------------------------------------

  def self.from_ruby_tests = allocate.send(:ruby_tests)

  private
    def ruby_tests
      @cases = []
      file = "test/models/transaction/search_test.rb"
      food = [ category("food", "Food & Drink"), category("income", "Income") ]
      five = [ txn("standard", 100, category: "food"), txn("transfer", 200, kind: "funds_movement"), txn("payment", -300, kind: "cc_payment", account: CARD),
               txn("loan", 400, kind: "loan_payment", account: LOAN), txn("one_time", 500, kind: "one_time") ]
      six = five + [ txn("income", -600) ]
      name = "search filters by transaction types using kind enum"
      expect(file, "#{name}: transfer", five, { "types" => %w[transfer] }, { "includes" => %w[transfer payment loan], "excludes" => %w[one_time standard] })
      expect(file, "#{name}: expense", five, { "types" => %w[expense] }, { "includes" => %w[standard one_time], "excludes" => %w[loan transfer payment] })
      expect(file, "#{name}: income", six, { "types" => %w[income] }, { "includes" => %w[income], "excludes" => %w[standard loan transfer] })
      expect(file, "#{name}: expense and income", six, { "types" => %w[expense income] }, { "includes" => %w[standard income one_time], "excludes" => %w[loan transfer payment] })
      expect(file, "search category filter handles uncategorized transactions correctly with kind filtering",
             [ txn("standard", 100), txn("transfer", 200, kind: "funds_movement"), txn("loan", 300, kind: "loan_payment", account: LOAN) ],
             { "categories" => %w[Uncategorized] }, { "includes" => %w[standard loan], "excludes" => %w[transfer] })
      expect(file, "new family-based API works correctly", [ txn("a", 100, category: "food"), txn("b", 200, kind: "funds_movement") ],
             { "types" => %w[expense] }, { "includes" => %w[a], "excludes" => %w[b], "count" => 1 })
      sums = ->(count, expense, income) { { "totals" => { "count" => count, "expense" => expense, "income" => income } } }
      expect(file, "totals computes basic expense and income totals", [ txn("a", 100, category: "food"), txn("b", -200) ], {}, sums.(2, "100", "200"))
      euro = txn("eur", 100, currency: "EUR")
      expect(file, "totals handles multi-currency transactions with exchange rates", [ euro, txn("usd", 50) ], {}, sums.(2, "160", "0"), rates: [ rate("EUR", "USD", "1.1") ])
      expect(file, "totals handles missing exchange rates gracefully", [ euro ], {}, sums.(1, "100", "0"))
      expect(file, "totals respects category filters", [ txn("a", 100, category: "food"), txn("b", 50, category: "income") ], { "categories" => [ "Food & Drink" ] }, sums.(1, "100", "0"))
      expect(file, "totals respects type filters", [ txn("a", 100), txn("b", -200) ], { "types" => %w[expense] }, sums.(1, "100", "0"))
      expect(file, "totals handles empty results", [], {}, sums.(0, "0", "0"))

      file = "test/controllers/transactions_controller_test.rb"
      three = (1..3).map { |n| txn("t#{n}", 100, name: "Transaction") }
      expect(file, "transaction count represents filtered total: all", three, {}, { "totals" => { "count" => 3 } }, params: { "per_page" => "10" })
      expect(file, "transaction count represents filtered total: by name", three + [ txn("unique", 100, name: "Unique test name") ],
             { "search" => "Unique test name" }, { "includes" => %w[unique], "returned" => 1, "totals" => { "count" => 1 } })
      many = (0...25).map { |i| txn("t#{i + 1}", 100 + i, name: "Transaction #{i + 1}", date: (Date.new(2025, 3, 10) - i).iso8601) }
      expect(file, "can paginate: page 1", many, {}, { "returned" => 10 }, params: { "page" => "1", "per_page" => "10" })
      expect(file, "can paginate: page 2", many, {}, { "returned" => 10 }, params: { "page" => "2", "per_page" => "10" })
      expect(file, "can paginate: past the end", many, {}, { "any" => true }, params: { "page" => "9999999", "per_page" => "10" })
      cleaned = ->(test, q) { add("params", test, { "family_id" => HOME["id"], "params" => { "q" => q } }, "source" => file, "expected" => { "cleaned" => q }) }
      cleaned.("calls Transaction::Search totals method with correct search parameters", {})
      cleaned.("calls Transaction::Search totals method with filtered search parameters", { "categories" => %w[Food], "types" => %w[expense] })

      file = "test/models/account/entry_test.rb"
      named = [ txn("a", 100, name: "a transaction"), txn("b", 100, name: "ignored"), txn("c", 100, name: "third transaction") ]
      { "a" => 2, "%" => 0 }.each do |search, size|
        add("entries", "can search entries: #{search}", world(named).merge("params" => { "q" => { "search" => search } }), "source" => file, "expected" => { "returned" => size })
      end
      hidden = [ account(CHECKING, "Checking"), account(CARD, "Card", status: "disabled") ]
      expect(file, "visible scope only returns entries from visible accounts", [ txn("seen", 100), txn("hidden", 100, account: CARD) ], {},
             { "includes" => %w[seen], "excludes" => %w[hidden] }, accounts: hidden)

      world = world([ txn("coffee", "5.50", name: "Test Coffee Purchase") ])
      add("text", "should search transactions", world.merge("params" => { "q" => { "search" => "Coffee" } }),
          "source" => "test/controllers/api/v1/transactions_controller_test.rb", "expected" => { "includes" => %w[coffee] })
      @cases
    end

    def expect(file, name, entries, q, expected, params: {}, accounts: three_accounts, rates: [])
      input = world(entries, accounts: accounts, rates: rates, categories: [ category("food", "Food & Drink"), category("income", "Income") ])
      add("list", name, input.merge("params" => { "q" => q }.merge(params)), "source" => file, "expected" => expected)
    end

    # --- builders ----------------------------------------------------------------

    def add(op, name, input, extra = {})
      n = @cases.count { |c| c["op"] == op } + 1
      group = caller_locations.map { |l| l.label.split("#").last }.find { |l| SearchCases.private_method_defined?(l) && !%w[add list entries].include?(l) }
      @cases << { "id" => "#{op}-#{n.to_s.rjust(3, "0")}", "name" => name, "source" => "blood-trial/tools/oracle/search_cases.rb (#{group})", "op" => op, "input" => input }.merge(extra)
    end

    def account(id, name, family: "home", status: "active") = { "id" => id, "family" => family, "name" => name, "status" => status }
    def three_accounts = [ account(CHECKING, "Checking"), account(CARD, "Card"), account(LOAN, "Loan") ]
    def category(id, name, family: "home", parent: nil) = { "id" => id, "family" => family, "name" => name, "parent" => parent }
    def merchant(id, name) = { "id" => id, "name" => name }
    def tag(id, name, family: "home") = { "id" => id, "family" => family, "name" => name }
    def rate(from, to, rate, date = DAY) = { "from" => from, "to" => to, "date" => date, "rate" => rate }

    # created_at is set by `world` from the position, unless given.
    def txn(id, amount, name: "Entry #{id}", account: CHECKING, date: DAY, currency: "USD", kind: "standard", category: nil, merchant: nil, tags: [], notes: nil, excluded: false, type: "Transaction", at: nil, touched: nil)
      { "id" => id, "type" => type, "account" => account, "name" => name, "notes" => notes, "date" => date, "amount" => amount.to_s, "currency" => currency, "excluded" => excluded,
        "created_at" => at, "updated_at" => touched, "kind" => kind, "category" => category, "merchant" => merchant, "tags" => tags }
    end

    def world(entries, accounts: three_accounts, categories: [], merchants: [], tags: [], rates: [], family: HOME)
      entries = entries.each_with_index.map { |e, i| e.merge("created_at" => e["created_at"] || CREATED + i, "updated_at" => e["updated_at"] || CREATED) }
      { "family" => family, "accounts" => accounts, "categories" => categories, "merchants" => merchants, "tags" => tags, "rates" => rates, "entries" => entries }
    end

    def list(name, world, q = {}, params = {}) = add("list", name, world.merge("params" => { "q" => q }.merge(params)))
    def entries(name, world, q = {}) = add("entries", name, world.merge("params" => { "q" => q }))

    # --- oracle cases --------------------------------------------------------------

    def no_filter
      list("nothing at all", world([]))
      list("no account", world([], accounts: []))
      list("one of each kind", every_kind)
      list("trades and valuations are not transactions", world([ txn("a", 5), txn("b", 6, type: "Trade"), txn("c", 7, type: "Valuation") ]))
      list("excluded entries are listed and counted", world([ txn("a", 5, excluded: true), txn("b", -6, excluded: true), txn("c", 1), txn("d", 1, excluded: nil) ]))
      list("another family's entries", world([ txn("a", 5), txn("b", 6, account: FAR) ], accounts: three_accounts + [ account(FAR, "Far", family: "other") ]))
      list("dates before 1970 and far ahead", world([ txn("a", 5, date: "1969-12-31"), txn("b", 6, date: "2099-12-31"), txn("c", 7, date: "1900-02-28") ]))
    end

    def every_kind
      world(KINDS.flat_map { |k| { "out" => 10, "in" => -20, "zero" => 0 }.map { |side, amount| txn("#{k}-#{side}", amount, kind: k) } })
    end

    def types
      names = %w[income expense transfer]
      (1..3).flat_map { |n| names.permutation(n).to_a }.each { |t| list("types #{t.join(", ")}", every_kind, { "types" => t }) }
      list("a type twice filters nothing", every_kind, { "types" => %w[expense expense] })
      list("an unknown type filters nothing", every_kind, { "types" => %w[refund] })
      list("a known and an unknown type filter nothing", every_kind, { "types" => %w[expense refund] })
      list("type names compare with letter case", every_kind, { "types" => %w[Expense] })
      list("an empty type filters nothing", every_kind, { "types" => [ "" ] })
      list("an empty type spoils the others", every_kind, { "types" => [ "", "income" ] })
      list("all three and one twice", every_kind, { "types" => %w[income expense transfer income] })
      list("no types", every_kind, { "types" => [] })
    end

    def priced
      amounts = %w[0 0.0001 0.0099 0.01 0.0101 0.02 1 9.9899 9.99 10 10.0099 10.01 10.0101 12.34 -10 -10.01 -10.0101 -12.34 100 1000 1234.56 100000 123456789012345.6789 -999999999999999.9999]
      world(amounts.map { |a| txn(a, a) })
    end

    def amounts
      texts = [ "10", "-10", "10.00", " 10 ", "+10", "0", "-0", "0.01", "0.02", "12.34", "12.345", "1,234.56", "$10", "10 USD", "abc", "1_000", "1__000", "_10", "10_", "1e2", "1E2", "1e+2", "1e-2", "1e",
                "1e400", "-1e400", "1e-400", "1e16", "1e15", "1e-5", "1e-12", ".01", "10.", "10.e1", "1.5.5", "0x0A", "NaN", "Infinity", "1d2", "\t10\n", "\u00a010", "- 10", "--10", "1 0",
                "123456789012345.6789", "999999999999999.9999", "999999999999999.99", "0.1e2", "00010", "1e0_1", "10._5", "1_0.0_1", "0.0101", "9.99", "10.005", "1e00000000000000000002", "\n10", "\v10", "\f10", "\r10", ".", ".e2", "._5", "1._5" ]
      texts.each { |text| %w[equal less greater].each { |op| list("amount #{op} #{text.inspect}", priced, { "amount" => text, "amount_operator" => op }) } }
      list("an amount without an operator", priced, { "amount" => "10" })
      list("an operator without an amount", priced, { "amount_operator" => "less" })
      list("an unknown operator", priced, { "amount" => "10", "amount_operator" => "between" })
      list("operators compare with letter case", priced, { "amount" => "10", "amount_operator" => "Equal" })
      list("a blank amount", priced, { "amount" => " ", "amount_operator" => "less" })
      list("a blank operator", priced, { "amount" => "10", "amount_operator" => " " })
      list("amounts are not converted", world([ txn("a", 100, currency: "EUR"), txn("b", 110) ], rates: [ rate("EUR", "USD", "1.1") ]), { "amount" => "110", "amount_operator" => "equal" })
    end

    def dated = world(%w[2024-02-28 2024-02-29 2024-03-01 2024-12-31 2025-01-01 2025-01-31 2025-02-28 2025-03-10 2025-03-11].map { |d| txn(d, 5, date: d) })

    def dates
      list("from a day", dated, { "start_date" => "2025-01-01" })
      list("until a day", dated, { "end_date" => "2025-01-01" })
      list("one day", dated, { "start_date" => "2025-03-10", "end_date" => "2025-03-10" })
      list("a month", dated, { "start_date" => "2025-01-01", "end_date" => "2025-01-31" })
      list("a leap day", dated, { "start_date" => "2024-02-29", "end_date" => "2024-02-29" })
      list("end before start", dated, { "start_date" => "2025-03-10", "end_date" => "2025-01-01" })
      list("blank dates", dated, { "start_date" => " ", "end_date" => "" })
      [ "2025-02-29", "2025-02-30", "2025-13-01", "2025-00-10", "2025-01-00", "2025-01-32", "0000-01-01", "garbage", "2025-01", "2025", "2025-01-01x", "\u00a02025-01-01",
        " 2025-01-01 ", "2025-1-1", "2025-01-1", "2025/01/01", "2025.01.01", "20250101", "20250229", "2025-01/01", "0999-01-01", "2025--01-01", "-2025-01-01", "2025-01-01-01", "2025 01 01", "2025-001-01" ]
        .each { |text| list("start date #{text.inspect}", dated, { "start_date" => text }) }
      list("a bad end date", dated, { "end_date" => "2025-02-30" })
      list("a good start and a bad end", dated, { "start_date" => "2025-01-01", "end_date" => "nope" })
      list("two bad dates report the first", dated, { "start_date" => "2025-02-30", "end_date" => "nope" })
      list("a bad date with nothing to search", world([]), { "start_date" => "nope" })
      # PostgreSQL reads these; the port does not.
      [ "today", "Jan 1, 2025", "01/01/2025", "1/31/2025", "2025-01-01 10:30", "2025-01-01T00:00:00Z", "infinity", "12025-01-01", "2025-Jan-01" ].each { |text| list("start date in another form: #{text}", dated, { "start_date" => text }) }
    end

    NAMES = [ "Coffee", "COFFEE shop", "coffee", "50% off", "500 off", "a_b", "axb", "back\\slash", "backslash", "Ünïcode", "ÜNÏCODE", "ΣΊΣΥΦΟΣ", "σίσυφος", "Straße", "STRASSE", "İstanbul", "istanbul",
              "ILGAZ", "ılgaz", "two  spaces", "two spaces", " lead", "line\nbreak", "tab\there", "日本語 カード", "e\u0301clair", "éclair", "ÉCLAIR", "👍 thumbs", "'quoted' \"name\"", "%", "_", "\\", "K", "\u212A", "Ω", "\u2126", "ẞ", "Ǆ", "ǅ", "ǆ", "Кофе", "קפה", "日x", "👍👍b" ].freeze

    def named = world(NAMES.each_with_index.map { |n, i| txn("n#{i.to_s.rjust(2, "0")}", 5, name: n) })

    SEARCHES = [ "coffee", "COFFEE", "Coffee ", " coffee", "coffee shop", "shop coffee", "%", "_", "\\", "0%", "a_b", "%%", "_%", "\\%", "\\_", "\\\\", "slash", "k\\s", "ünïcode", "Ü", "u", "σίσυφοσ", "ΣΊΣΥΦΟΣ", "ς",
                 "straße", "strasse", "ß", "ẞ", "İSTANBUL", "i", "I", "ı", "two  spaces", "  ", " ", "\u00a0", "\n", "line\nbreak", "line%break", "日本", "カ", "é", "e\u0301", "\u0301", "👍", "'", "\"", "';--", "k", "\u212A", "ω", "ǆ",
                 "o_f", "o%e", "c__fee", "%off", "o\\f", "0\\%", "a\\_b", "\\\\s", "%\\", "x\\", "zzz", "c%f%e", "%_%", "___", "f%f%f", "50% o", "к_фе", "КО_Е", "ק_ה", "_x", "👍_b", "\u{1F44D}%b", "本__カ" ].freeze

    def text
      SEARCHES.each { |s| list("search #{s.inspect}", named, { "search" => s }) }
      noted = world([ txn("name", 5, name: "Needle"), txn("notes", 5, notes: "needle"), txn("merchant", 5, merchant: "m"), txn("category", 5, category: "c"), txn("tag", 5, tags: [ "t" ]) ],
                    merchants: [ merchant("m", "Needle") ], categories: [ category("c", "Needle") ], tags: [ tag("t", "Needle") ])
      list("the web search looks at names only", noted, { "search" => "needle" })
      list("an empty name", world([ txn("a", 5, name: ""), txn("b", 5, name: "b") ]), { "search" => "b" })
    end

    def text_anywhere
      SEARCHES.each { |s| add("text", "search #{s.inspect}", named.merge("params" => { "q" => { "search" => s } })) }
      noted = world([ txn("name", 5, name: "Needle"), txn("notes", 5, notes: "a needle b"), txn("merchant", 5, merchant: "m"), txn("category", 5, category: "c"), txn("tag", 5, tags: [ "t" ]),
                      txn("null-notes", 5, name: "x", notes: nil), txn("other-merchant", 5, merchant: "n", notes: ""), txn("hidden", 5, name: "needle", account: CARD), txn("draft", 5, name: "needle", account: LOAN),
                      txn("trade", 5, name: "needle", type: "Trade") ],
                    accounts: [ account(CHECKING, "Checking"), account(CARD, "Card", status: "disabled"), account(LOAN, "Loan", status: "draft") ],
                    merchants: [ merchant("m", "NEEDLE"), merchant("n", "Thread") ], categories: [ category("c", "Needle") ], tags: [ tag("t", "Needle") ])
      [ "needle", "n%e", "n_edle", "", "thread", "%", "_", "a%b" ].each { |s| add("text", "name, notes or merchant like #{s.inspect}", noted.merge("params" => { "q" => { "search" => s } })) }
    end

    def accounts
      statuses = [ "active", "draft", "disabled", "pending_deletion", nil ]
      ids = [ CHECKING, CARD, LOAN, FAR, "cccccccc-0000-4000-8000-000000000005" ]
      all = world(ids.each_with_index.map { |id, i| txn("#{statuses[i] || "null"}", 5, account: id) }, accounts: ids.each_with_index.map { |id, i| account(id, "Account #{i}", status: statuses[i]) })
      list("only draft and active accounts by default", all)
      [ "true", "false", "1", "0", "f", "F", "FALSE", "False", "off", "OFF", "Off", "no", "n", "", " ", "t", "anything" ].each { |v| list("active accounts only #{v.inspect}", all, { "active_accounts_only" => v }) }
      list("a disabled account by name", all, { "accounts" => [ "Account 2" ] })
      list("a disabled account by name, all accounts", all, { "accounts" => [ "Account 2" ], "active_accounts_only" => "false" })

      shared = world([ txn("a", 5), txn("b", 5, account: CARD), txn("c", 5, account: LOAN), txn("d", 5, account: FAR) ],
                     accounts: [ account(CHECKING, "Savings"), account(CARD, "Savings"), account(LOAN, "savings"), account(FAR, "Savings", family: "other") ])
      by = ->(name, q) { list(name, shared, q) }
      by.("two accounts of one name", { "accounts" => %w[Savings] })
      by.("account names compare with letter case", { "accounts" => %w[savings] })
      by.("account names are not patterns", { "accounts" => %w[Sav%] })
      by.("a trailing space counts", { "accounts" => [ "Savings " ] })
      by.("two names", { "accounts" => %w[Savings savings] })
      by.("one name twice", { "accounts" => %w[Savings Savings] })
      by.("unknown name", { "accounts" => %w[Nope] })
      by.("empty name", { "accounts" => [ "" ] })
      by.("by id", { "account_ids" => [ CHECKING ] })
      by.("by two ids", { "account_ids" => [ CHECKING, LOAN ] })
      by.("by the id of another family", { "account_ids" => [ FAR ] })
      by.("id in upper case", { "account_ids" => [ CHECKING.upcase ] })
      by.("id in braces", { "account_ids" => [ "{#{CHECKING}}" ] })
      by.("id in one brace", { "account_ids" => [ "{#{CHECKING}" ] })
      by.("id without dashes", { "account_ids" => [ CHECKING.delete("-") ] })
      by.("id with dashes elsewhere", { "account_ids" => [ CHECKING.delete("-").scan(/.{4}/).join("-") ] })
      by.("id with a dash out of place", { "account_ids" => [ CHECKING.delete("-").insert(3, "-") ] })
      by.("id with a dash at the end", { "account_ids" => [ "#{CHECKING}-" ] })
      by.("id with a dash in front", { "account_ids" => [ "-#{CHECKING}" ] })
      by.("id closed by another mark", { "account_ids" => [ "{#{CHECKING}]" ] })
      by.("id with a digit too many", { "account_ids" => [ "#{CHECKING}0" ] })
      by.("id with a space", { "account_ids" => [ " #{CHECKING}" ] })
      by.("id with a line end", { "account_ids" => [ "#{CHECKING}\n" ] })
      by.("no id", { "account_ids" => %w[nope] })
      by.("no id and an id", { "account_ids" => [ "nope", LOAN ] })
      by.("empty id", { "account_ids" => [ "" ] })
      by.("name and id agree", { "accounts" => %w[Savings], "account_ids" => [ CARD ] })
      by.("id with two dashes together", { "account_ids" => [ CHECKING.sub("-", "--") ] })
      by.("name and id disagree", { "accounts" => %w[savings], "account_ids" => [ CARD ] })
    end

    def sorted_world
      list = [ category("food", "Food"), category("out", "Restaurants", parent: "food"), category("none", "Uncategorized"), category("low", "food"), category("far", "Travel", family: "other") ]
      world(KINDS.flat_map { |k| ([ nil ] + list.map { |c| c["id"] }).map { |c| txn("#{k}-#{c || "nil"}", 5, kind: k, category: c) } }, categories: list)
    end

    def categories
      [ %w[Food], %w[Restaurants], %w[Food Restaurants], %w[Uncategorized], %w[Food Uncategorized], %w[Uncategorized Uncategorized], %w[food], %w[FOOD], %w[Fo%], %w[Nope], %w[Nope Uncategorized], [ "" ], [ "", "Uncategorized" ], %w[uncategorized], %w[Travel], [ "Food " ], [] ]
        .each { |names| list("categories #{names.inspect}", sorted_world, { "categories" => names }) }
      plain = world([ txn("a", 5), txn("b", -5), txn("c", 5, kind: "cc_payment"), txn("d", 5, kind: "loan_payment", category: "f"), txn("e", 5, kind: "funds_movement", category: "f") ], categories: [ category("f", "Food") ])
      [ %w[transfer], %w[expense], %w[income], %w[income transfer], %w[expense transfer] ].each do |t|
        [ %w[Uncategorized], %w[Food], %w[Food Uncategorized] ].each { |c| list("categories #{c.join(", ")} with types #{t.join(", ")}", plain, { "categories" => c, "types" => t }) }
      end
      lost = world([ txn("a", 5, category: "gone"), txn("b", 5, category: "f"), txn("c", 5), txn("d", 5, category: "gone", kind: "cc_payment") ], categories: [ category("f", "Food") ]).merge("unchecked" => true)
      [ %w[Food], %w[Nope], %w[Uncategorized], %w[Food Uncategorized] ].each { |c| list("a category id with no category, #{c.join(", ")}", lost, { "categories" => c }) }
    end

    def merchants
      shops = [ merchant("a", "Amazon"), merchant("b", "amazon"), merchant("c", "Amazon"), merchant("d", "50%") ]
      w = world([ txn("1", 5, merchant: "a"), txn("2", -5, merchant: "b"), txn("3", 5, merchant: "c"), txn("4", 5, merchant: "d"), txn("5", 5), txn("6", 5, merchant: "a", kind: "cc_payment") ], merchants: shops)
      [ %w[Amazon], %w[amazon], %w[Amazon amazon], %w[AMAZON], %w[50%], %w[%], %w[Nope], [ "" ], %w[Amazon Amazon], [] ].each { |m| list("merchants #{m.inspect}", w, { "merchants" => m }) }
      list("a merchant id with no merchant", world([ txn("a", 5, merchant: "gone"), txn("b", 5, merchant: "a") ], merchants: shops).merge("unchecked" => true), { "merchants" => %w[Amazon] })
    end

    def tags
      all = [ tag("t", "Trip"), tag("w", "Work"), tag("l", "trip"), tag("f", "Trip", family: "other"), tag("n", nil) ]
      w = world([ txn("none", 1), txn("trip", 2, tags: %w[t]), txn("both", 4, tags: %w[t w]), txn("work", -8, tags: %w[w]), txn("lower", 16, tags: %w[l]), txn("far", 32, tags: %w[f]), txn("same", 64, tags: %w[t f]),
                  txn("twice", 128, tags: %w[t t]), txn("null", 256, tags: %w[n]), txn("all", -512, tags: %w[t w l f n]) ], tags: all)
      [ %w[Trip], %w[Work], %w[Trip Work], %w[Trip Trip], %w[trip], %w[Trip Work trip], %w[Nope], [ "" ], %w[Tr%], [] ].each do |t|
        list("tags #{t.inspect}", w, { "tags" => t })
        list("tags #{t.inspect}, three to a page", w, { "tags" => t }, { "per_page" => "3", "page" => "2" })
      end
      list("a tag id with no tag", world([ txn("a", 5, tags: %w[gone t]) ], tags: all).merge("unchecked" => true), { "tags" => %w[Trip] })
    end

    def totals
      sum = ->(name, amounts, **rest) { list("total of #{name}", world(amounts.each_with_index.map { |a, i| txn("t#{i}", a) }, **rest)) }
      sum.("0.5", %w[0.5])
      sum.("0.4999", %w[0.4999])
      sum.("1.5", %w[1.5])
      sum.("2.5", %w[2.5])
      sum.("-2.5", %w[-2.5])
      sum.("two halves", %w[0.5 0.5])
      sum.("cents that add up to a tie", %w[1.1 1.2 0.2])
      sum.("cents just under a tie", %w[1.1 1.2 0.1999])
      sum.("income and expense ties", %w[10.5 -11.5])
      sum.("zero", %w[0])
      sum.("thirty times 0.0333", [ "0.0333" ] * 30)
      sum.("the largest amounts", %w[999999999999999.9999] * 3)
      sum.("yen", %w[1500.4 -1500.5], family: HOME.merge("currency" => "JPY"))
      sum.("a family in lower case", %w[1500.4], family: HOME.merge("currency" => "usd"))
      sum.("a family in an unknown currency", %w[1500.4], family: HOME.merge("currency" => "ZZZ"))
      KINDS.each { |k| list("total of kind #{k}", world([ txn("a", "10.25", kind: k), txn("b", "-20.75", kind: k) ])) }

      fx = ->(name, amounts, rates, currency: "EUR", family: HOME) { list("converted: #{name}", world(amounts.each_with_index.map { |a, i| txn("t#{i}", a, currency: currency) }, rates: rates, family: family)) }
      fx.("a rate", %w[100 -50], [ rate("EUR", "USD", "1.1") ])
      fx.("under a tie by less than 28 places show", %w[0.3333], [ rate("EUR", "USD", "1.5001500150015001500150015001") ])
      fx.("a tie", %w[5], [ rate("EUR", "USD", "0.1") ])
      fx.("a long rate", %w[987654321.1234], [ rate("EUR", "USD", "1.23456789012345678901234567") ])
      fx.("many long products", %w[0.0001 0.3333 12.3456 999.9999 -0.7777], [ rate("EUR", "USD", "0.9172839465019283746501928374") ])
      fx.("a hair under a tie", %w[1], [ rate("EUR", "USD", "0.4999999999999999999999999999") ])
      fx.("the largest amount at a long rate", %w[999999999999999.9999], [ rate("EUR", "USD", "0.9999999999999999999999999999") ])
      fx.("a large rate", %w[1000000 -2.5], [ rate("EUR", "USD", "123456789.123") ])
      fx.("a rate of zero", %w[100 -100], [ rate("EUR", "USD", "0") ])
      fx.("a negative rate", %w[100 -40], [ rate("EUR", "USD", "-1.5") ])
      fx.("a rate the other way", %w[100], [ rate("USD", "EUR", "2") ])
      fx.("a rate of the day before", %w[100], [ rate("EUR", "USD", "2", "2025-03-09") ])
      fx.("a rate in lower case", %w[100], [ rate("eur", "usd", "2") ])
      fx.("a rate from a currency to itself is used", %w[100], [ rate("USD", "USD", "2") ], currency: "USD")
      fx.("a family in lower case finds no upper-case rate", %w[100], [ rate("EUR", "USD", "2") ], family: HOME.merge("currency" => "usd"))
      fx.("a family in lower case finds a lower-case rate", %w[100], [ rate("EUR", "usd", "2") ], family: HOME.merge("currency" => "usd"))
      list("several currencies and days", world([ txn("a", "10.10", currency: "EUR"), txn("b", "20.20", currency: "GBP"), txn("c", "-30.30", currency: "EUR", date: "2025-03-11"), txn("d", "40.40", currency: "JPY"), txn("e", "50.50") ],
                                                 rates: [ rate("EUR", "USD", "1.0815"), rate("GBP", "USD", "1.2923"), rate("EUR", "USD", "1.0917", "2025-03-11"), rate("EUR", "GBP", "0.84") ]))
    end

    def nulls
      w = world([ txn("no-date", 5, date: nil), txn("no-currency", 7, currency: nil), txn("plain", 11), txn("no-date-2", -13, date: nil, currency: "EUR"), txn("later", 17, date: "2025-04-01"), txn("no-name-account", 19, account: CARD) ],
                accounts: [ account(CHECKING, "Checking"), account(CARD, nil) ], rates: [ rate("EUR", "USD", "3") ])
      list("missing dates and currencies", w)
      list("missing dates in a date range", w, { "start_date" => "1900-01-01" })
      list("missing dates before a day", w, { "end_date" => "2100-01-01" })
      list("a missing account name", w, { "accounts" => [ "Checking", "" ] })
      entries("missing dates", w)
    end

    def ordering
      moments = [ 3, 1, 4, 5, 9, 2, 6 ]
      list("created_at orders one day", world(moments.each_with_index.map { |m, i| txn("t#{i}", 5, at: 1_700_000_000_000_000 + m) }))
      list("the date comes before created_at", world([ txn("a", 5, date: "2025-01-01", at: 9), txn("b", 5, date: "2025-01-02", at: 1), txn("c", 5, date: "2025-01-01", at: 5) ]))
      list("created before 1970", world([ txn("a", 5, at: -1), txn("b", 5, at: 1), txn("c", 5, at: -1_000_000) ]))
      mixed = world([ txn("t1", 5, at: 10), txn("v", 5, at: 1, type: "Valuation", account: CARD), txn("trade", 5, at: 11, type: "Trade"), txn("t2", 5, at: 12), txn("v-old", 5, date: "2025-03-09", at: 99, type: "Valuation"),
                      txn("t-old", 5, date: "2025-03-09", at: 100), txn("v2", 5, at: 2, type: "Valuation") ])
      entries("a valuation is the last of its day", mixed)
      list("transactions among valuations", mixed)
    end

    def pages
      many = world((1..23).map { |i| txn("t#{i.to_s.rjust(2, "0")}", i, date: (Date.new(2025, 3, 1) + i / 2).iso8601) })
      [ [ nil, nil ], [ "1", "5" ], [ "2", "5" ], [ "5", "5" ], [ "6", "5" ], [ "2", nil ], [ "3", "23" ], [ "1", "23" ], [ "1", "22" ], [ "2", "22" ], [ "1", "100" ], [ "1", "0" ], [ "1", "-5" ], [ "1", "abc" ], [ "1", "" ], [ "1", "7abc" ], [ "1", " 7" ],
        [ "1", "1_0" ], [ "1", "7.9" ], [ "0", "5" ], [ "-1", "5" ], [ "abc", "5" ], [ "", "5" ], [ "2x", "5" ], [ "+2", "5" ], [ "1.9", "5" ] ]
        .each { |page, size| list("page #{page.inspect} of #{size.inspect}", many, {}, { "page" => page, "per_page" => size }.compact) }
      list("page 4 of nothing", world([]), {}, { "page" => "4" })
      list("a page of filtered rows", many, { "amount" => "12", "amount_operator" => "greater" }, { "page" => "2", "per_page" => "4" })
    end

    def parameters
      p = ->(name, q) { add("params", name, { "family_id" => HOME["id"], "params" => { "q" => q } }) }
      everything = { "search" => "x", "amount" => "10", "amount_operator" => "less", "start_date" => "2025-01-01", "end_date" => "2025-01-31", "active_accounts_only" => "true",
                     "accounts" => %w[A], "account_ids" => [ CHECKING ], "categories" => %w[C], "merchants" => %w[M], "types" => %w[income], "tags" => %w[T] }
      p.("nothing", {})
      p.("everything", everything)
      everything.each { |key, value| p.("only #{key}", { key => value }) }
      everything.each_key { |key| p.("everything but #{key}", everything.except(key)) }
      p.("blank values are dropped", everything.transform_values { |v| v.is_a?(Array) ? [] : " " })
      p.("an array of an empty text is kept", { "types" => [ "" ], "accounts" => [ "" ] })
      p.("blank amount drops the operator", { "amount" => "\t", "amount_operator" => "less" })
      p.("spaces are kept", { "search" => " a b ", "categories" => [ " Food" ] })
      p.("the order of values changes the key", { "types" => %w[income expense] })
      p.("the order of values changes the key, reversed", { "types" => %w[expense income] })
      %w[false 0 off f no FALSE False].each { |v| p.("active accounts only #{v}", { "active_accounts_only" => v }) }
      [ "a<b>&c", "\"quoted\"", "back\\slash", "/", "tab\tnew\nline\r", "\u0001\u001f\u007f", "\b\f\v", "é日👍", "\u2028\u2029", "a\u2028b\u2029", "'", "$x ${y}", "\u00a0", "\u3000", "\u200b", "\u0085", "\u180e" ].each { |s| p.("a search for #{s.inspect}", { "search" => s }) }
      p.("special characters in lists", { "categories" => [ "Food & Drink", "<b>", "\"" ], "tags" => [ "é", "\\" ] })

      touched = ->(name, *micros) { list("cache version: #{name}", world(micros.each_with_index.map { |m, i| txn("t#{i}", 5, touched: m) })) }
      touched.("latest", 1_700_000_000_000_000, 1_700_000_005_000_000, 1_700_000_001_000_000)
      touched.("fractions are cut", 1_700_000_000_999_999)
      touched.("before 1970", -1)
      touched.("two seconds before 1970", -1_500_000)
      list("cache version counts every entry of the family", world([ txn("a", 5, touched: 1_000_000), txn("b", 5, touched: 9_000_000, type: "Valuation", account: CARD), txn("c", 5, touched: 99_000_000, account: FAR) ],
                                                                  accounts: [ account(CHECKING, "A"), account(CARD, "B", status: "disabled"), account(FAR, "C", family: "other") ]), { "search" => "a" })
    end

    def combined
      w = world([ txn("hit", "12.50", name: "Lunch", category: "f", merchant: "m", tags: %w[t], date: "2025-03-05"), txn("name", "12.50", name: "Dinner", category: "f", merchant: "m", tags: %w[t], date: "2025-03-05"),
                  txn("amount", "13.50", name: "Lunch", category: "f", merchant: "m", tags: %w[t], date: "2025-03-05"), txn("date", "12.50", name: "Lunch", category: "f", merchant: "m", tags: %w[t], date: "2025-04-05"),
                  txn("category", "12.50", name: "Lunch", merchant: "m", tags: %w[t], date: "2025-03-05"), txn("merchant", "12.50", name: "Lunch", category: "f", tags: %w[t], date: "2025-03-05"),
                  txn("tag", "12.50", name: "Lunch", category: "f", merchant: "m", date: "2025-03-05"), txn("account", "12.50", name: "Lunch", category: "f", merchant: "m", tags: %w[t], date: "2025-03-05", account: CARD),
                  txn("type", "12.50", name: "Lunch", category: "f", merchant: "m", tags: %w[t], date: "2025-03-05", kind: "loan_payment") ],
                categories: [ category("f", "Food") ], merchants: [ merchant("m", "Cafe") ], tags: [ tag("t", "Work") ])
      q = { "search" => "lunch", "amount" => "12.50", "amount_operator" => "equal", "start_date" => "2025-03-01", "end_date" => "2025-03-31", "categories" => %w[Food], "merchants" => %w[Cafe], "tags" => %w[Work],
            "accounts" => %w[Checking], "types" => %w[expense] }
      list("every filter at once", w, q)
      q.each_key { |key| list("every filter but #{key}", w, q.except(key)) }
    end

    def random_worlds
      300.times { |seed| random_case("list", seed) }
      60.times { |seed| random_case("entries", 10_000 + seed) }
      40.times { |seed| random_case("text", 20_000 + seed) }
    end

    def random_case(op, seed)
      rng = Random.new(seed)
      pick = ->(from) { from.sample(random: rng) }
      some = ->(from, most) { Array.new(1 + rng.rand(most)) { pick.(from) } }
      maybe = ->(odds, &value) { value.call if rng.rand(100) < odds }
      names = [ "Coffee", "coffee BAR", "Rent 100%", "a_b", "Öl", "ÖL & gas", "Tea" ]
      accounts = [ CHECKING, CARD, LOAN, FAR ].map { |id| account(id, pick.(%w[Cash cash Bank]), family: rng.rand(8).zero? ? "other" : "home", status: pick.([ "active", "active", "active", "draft", "disabled", nil ])) }
      categories = %w[c1 c2 c3 c4].map { |id| category(id, pick.(%w[Food food Travel Uncategorized]), family: pick.(%w[home home other])) }
      merchants = %w[m1 m2 m3].map { |id| merchant(id, pick.([ "Shop", "SHOP", "Café bar" ])) }
      tags = %w[t1 t2 t3 t4].map { |id| tag(id, pick.([ "Work", "Fun", "Fun", nil ])) }
      codes = [ "USD", "USD", "EUR", "JPY", "usd", nil ]
      day = ->(span) { (Date.new(2025, 2, 25) + rng.rand(span)).iso8601 }
      size = 5 + rng.rand(20)
      moments = (0...size).to_a.shuffle(random: rng)
      entries = Array.new(size) do |i|
        cents = pick.([ rng.rand(1..2_000_000), rng.rand(99_000..101_000), 100_000, 0, rng.rand(1..99) ])
        txn("e#{i}", (BigDecimal(rng.rand(2).zero? ? cents : -cents) / 10_000).to_s("F"), name: pick.(names), account: pick.(accounts)["id"], date: maybe.(95) { day.(12) }, currency: pick.(codes), kind: pick.(KINDS),
            category: maybe.(60) { pick.(categories)["id"] }, merchant: maybe.(60) { pick.(merchants)["id"] }, tags: maybe.(60) { some.(tags, 3).map { |t| t["id"] } } || [], notes: maybe.(50) { pick.(names) },
            excluded: pick.([ true, false, nil ]), type: op == "entries" ? pick.(%w[Transaction Transaction Trade Valuation]) : pick.(%w[Transaction] * 9 + %w[Trade]), at: 1_740_000_000_000_000 + moments[i] * 1_001, touched: 1_740_000_000_000_000 + rng.rand(10_000_000))
      end
      rates = [ "EUR", "JPY", "USD", "usd" ].flat_map { |from| (0...12).filter_map { |d| maybe.(75) { rate(from, "USD", pick.([ BigDecimal(rng.rand(1..30_000)) / 10_000, BigDecimal(rng.rand(1..10**15)) / 10**14, 1 ]).to_d.to_s("F"), (Date.new(2025, 2, 25) + d).iso8601) } } }
      w = world(entries, accounts: accounts, categories: categories, merchants: merchants, tags: tags, rates: rates)
      return add(op, "random world #{seed}", w.merge("params" => { "q" => { "search" => pick.([ "coffee", "f_e", "%b", "ö", "0%", "a_", "bar", "\\%", "É" ]) } })) if op == "text"

      heavy = seed % 3 == 0 ? 45 : 18
      q = { "search" => maybe.(heavy) { pick.([ "coffee", "a_", "%", "ö", "e", "a" ]) }, "amount" => maybe.(heavy) { pick.([ "10", "10.00", "9.99", "0", "150", "1" ]) }, "amount_operator" => maybe.(70) { pick.(%w[equal less greater other]) },
            "start_date" => maybe.(heavy) { day.(12) }, "end_date" => maybe.(heavy) { day.(12) }, "accounts" => maybe.(heavy) { some.(%w[Cash cash Bank Nope], 2) }, "account_ids" => maybe.(heavy) { some.([ CHECKING, CARD, LOAN, FAR ], 3) } }
      unless op == "entries"
        q.merge!("types" => maybe.(heavy) { some.(%w[income expense transfer], 3) }, "categories" => maybe.(heavy) { some.(%w[Food food Travel Uncategorized Nope], 3) }, "merchants" => maybe.(heavy) { some.([ "Shop", "SHOP", "Café bar" ], 2) },
                 "tags" => maybe.(heavy) { some.(%w[Work Fun], 2) }, "active_accounts_only" => maybe.(heavy) { pick.(%w[true false]) })
      end
      paging = op == "list" ? { "page" => maybe.(30) { rng.rand(1..3).to_s }, "per_page" => maybe.(30) { rng.rand(1..9).to_s } }.compact : {}
      add(op, "random world #{seed}", w.merge("params" => { "q" => q.compact }.merge(paging)))
    end

    def entry_search
      w = world([ txn("t", "10", name: "Buy", account: CHECKING), txn("trade", "10.01", name: "buy AAPL", type: "Trade", account: CARD), txn("value", "-10.02", name: "Buyout value", type: "Valuation", account: LOAN),
                  txn("other", "5", name: "Sell", date: "2025-03-01", account: CARD), txn("far", "10", name: "Buy", account: FAR) ],
                accounts: [ account(CHECKING, "Checking", status: "disabled"), account(CARD, "Card"), account(LOAN, "Loan", status: nil), account(FAR, "Far", family: "other") ])
      entries("entries of every type and account status", w)
      entries("entries by name", w, { "search" => "BUY" })
      entries("entries by amount", w, { "amount" => "10", "amount_operator" => "equal" })
      entries("entries by date", w, { "start_date" => "2025-03-02", "end_date" => "2025-03-10" })
      entries("entries by account name", w, { "accounts" => %w[Card Loan] })
      entries("entries by account id", w, { "account_ids" => [ CARD ] })
      entries("entries by types: EntrySearch takes the filter and ignores it", w, { "types" => "expense" })
      entries("entries with a bad date", w, { "start_date" => "nope" })
      entries("entries with a blank search", w, { "search" => " " })
    end
end
