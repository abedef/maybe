# The inputs of rules.rb: worlds (rows to load) and cases that point at them. Nothing here says
# what the result should be.
class RulesCases
  TODAY = "2025-06-15".freeze
  NAME = "transaction_name".freeze
  AMOUNT = "transaction_amount".freeze
  MERCHANT = "transaction_merchant".freeze
  AMOUNT_OPERATORS = %w[> >= < <= =].freeze

  attr_reader :cases, :worlds

  def initialize
    @cases = []
    @worlds = {}
    make_worlds
    %i[names amounts merchants dates_and_accounts compounds unsupported random_matches
       one_action locks several_actions missing_records old_entries ai_actions odd_actions random_applications
       validations descriptions eligibility registries lowercase
       audit_names audit_amounts audit_dates audit_dropped_parts audit_locks audit_actions audit_blanks audit_inspect audit_descriptions].each do |group|
      @group = group
      send(group)
    end
  end

  # t(3), c(1)... are the ids of the third transaction, the first category and so on.
  def self.id(letter, n) = format("%s0000000-0000-4000-8000-%012x", letter, n)
  def t(n) = self.class.id("1", n)
  def c(n) = self.class.id("c", n)
  def g(n) = self.class.id("a", n)
  def m(n) = self.class.id("d", n)

  private
    def add(op, name, input)
      n = @cases.count { |x| x["op"] == op } + 1
      @cases << { "id" => format("%s-%03d", op, n), "name" => name, "source" => "blood-trial/tools/oracle/rules_cases.rb (#{@group})", "op" => op, "input" => input }
    end

    def txn(n, name: "Transaction #{n}", amount: "10", date: TODAY, family: "home", status: "active", **rest)
      { "id" => t(n), "family" => family, "status" => status, "date" => date, "amount" => amount, "name" => name }.merge(rest.transform_keys(&:to_s))
    end

    def row(id, name, family = "home") = { "id" => id, "family" => family, "name" => name }

    def cond(type, operator, value) = { "type" => type, "operator" => operator, "value" => value }
    def name_is(v) = cond(NAME, "=", v)
    def name_like(v) = cond(NAME, "like", v)
    def amount(op, v) = cond(AMOUNT, op, v)
    def merchant(v) = cond(MERCHANT, "=", v)
    def compound(operator, *subs) = { "type" => "compound", "operator" => operator, "subs" => subs }

    def act(type, value = nil) = { "type" => type, "value" => value }
    def set_category(v = c(1)) = act("set_transaction_category", v)
    def set_tags(v = g(1)) = act("set_transaction_tags", v)
    def set_merchant(v = m(1)) = act("set_transaction_merchant", v)
    def set_name(v = "Renamed") = act("set_transaction_name", v)

    def rule(conditions = [], actions = [], **rest) = { "conditions" => conditions, "actions" => actions }.merge(rest.transform_keys(&:to_s))

    def match(name, world, *conditions, **rest) = add("match", name, { "world" => world, "rule" => rule(conditions, **rest) })

    def apply(name, world, conditions, actions, ignore_locks: nil, today: nil, runs: nil, ai: nil, **rest)
      extra = { "ignore_locks" => ignore_locks, "today" => today, "runs" => runs, "ai" => ai }.compact
      add("apply", name, { "world" => world, "rule" => rule(conditions, actions, **rest) }.merge(extra))
    end

    NAMES = [
      "Starbucks", "STARBUCKS #12", "my starbucks coffee", "Star bucks", "100% Juice", "100 Juice", "100%", "snake_case", "snakeXcase", "SNAKE_CASE",
      "back\\slash", "backslash", "back\\\\slash", "Café Zoë", "CAFÉ ZOË", "Cafe\u0301 Zoe\u0308", "O'Reilly", "o''reilly", "\u0130stanbul", "istanbul", "\u0131stanbul", "ISTANBUL",
      "ΣΊΣΥΦΟΣ", "σίσυφος", "σίσυφοσ", "Straße", "STRASSE", "STRA\u1E9EE", "\u212A-Mart", "K-mart", "\u212Bngström", "ångström", " padded ", "padded", "", " ",
      "日本語ストア", "ｆｕｌｌ ＷＩＤＴＨ", "two\nlines", "tab\there", "what?", ":name :id", "😀 emoji", "\u01C5ungla", "ЖУК", "жук", "\u1C90ani", "\u10D0ani", "a", "ab", "aab", "aaab"
    ].freeze

    def make_worlds
      @worlds["names"] = { "transactions" => NAMES.each_with_index.map { |n, i| txn(i + 1, name: n) } }

      amounts = %w[0 0.0001 -0.0001 0.5 1 -1 1.5 -1.5 2 5 5.0001 -4.9999 49.9999 50 -50 50.0001 -50.0001 100 -200 1000 1234.56 -1234.56 100000 999999999999999.9999 -999999999999999.9999 999999999999999 123456789012.3456]
      @worlds["amounts"] = { "transactions" => amounts.each_with_index.map { |a, i| txn(i + 1, amount: a) } }

      owners = [ row(m(1), "Whole Foods"), row(m(2), "Shell"), { "id" => m(3), "family" => nil, "name" => "Amazon" }, row(m(4), "Unused"), row(m(5), "Theirs", "away") ]
      @worlds["merchants"] = {
        "merchants" => owners,
        "transactions" => [
          txn(1, merchant: m(1)), txn(2, merchant: m(1), amount: "-3"), txn(3, merchant: m(2)), txn(4, merchant: m(3)), txn(5),
          txn(6, merchant: m(1), family: "away"), txn(7, merchant: m(5), family: "away"), txn(8, merchant: m(1), status: "disabled"), txn(9, merchant: m(3), amount: "250")
        ]
      }

      dates = %w[1969-12-31 1970-01-01 1995-06-14 1995-06-15 1995-06-16 1999-12-31 2000-01-01 2000-02-29 2024-02-28 2024-02-29 2024-03-01 2024-12-31 2025-01-01 2025-05-31 2025-06-01 2025-06-14 2025-06-15 2025-06-16 2030-01-01]
      @worlds["dates"] = { "transactions" => dates.each_with_index.map { |d, i| txn(i + 1, date: d) } }

      statuses = %w[active draft disabled pending_deletion]
      @worlds["accounts"] = {
        "transactions" => %w[home away].each_with_index.flat_map { |f, i| statuses.each_with_index.map { |s, j| txn(i * 4 + j + 1, family: f, status: s) } }
      }

      @worlds["empty"] = { "transactions" => [], "categories" => [ row(c(1), "Groceries") ], "merchants" => owners }

      # Not listed in the order of their ids.
      @worlds["ledger"] = {
        "categories" => [ row(c(1), "Groceries"), row(c(2), "Travel"), row(c(3), "Theirs", "away") ],
        "tags" => [ row(g(1), "Work"), row(g(2), "Shared"), row(g(3), "Theirs", "away") ],
        "merchants" => owners,
        "transactions" => [
          txn(5, name: "Whole Foods 5", amount: "62.10", merchant: m(1), date: "2025-06-10"),
          txn(1, name: "whole foods 1", amount: "12.5", date: "2025-06-01", tags: [ g(2) ]),
          txn(9, name: "Shell", amount: "-40", merchant: m(2), category: c(2), tags: [ g(1), g(2) ]),
          txn(2, name: "Amazon", amount: "200", merchant: m(3), category: c(1)),
          txn(7, name: "Locked category", amount: "75", category: c(2), locked: %w[category_id]),
          txn(3, name: "Locked tags", amount: "75", tags: [ g(2) ], locked: %w[tag_ids]),
          txn(8, name: "Locked merchant", amount: "75", merchant: m(2), locked: %w[merchant_id]),
          txn(4, name: "Locked name", amount: "75", entry_locked: %w[name amount]),
          txn(6, name: "Locked all", amount: "75", merchant: m(1), category: c(2), tags: [ g(2) ], locked: %w[category_id merchant_id tag_ids kind], entry_locked: %w[name date]),
          txn(10, name: "Odd lock", amount: "75", locked: %w[name]),
          txn(11, name: "Entry lock on others", amount: "75", entry_locked: %w[category_id merchant_id tag_ids]),
          txn(12, name: "Whole Foods hidden", status: "disabled"),
          txn(13, name: "Whole Foods away", family: "away", category: c(3), tags: [ g(3) ]),
          txn(14, name: "Renamed", amount: "0.01", merchant: m(1), category: c(1), tags: [ g(1) ], status: "draft")
        ]
      }
    end

    # --- matching ---------------------------------------------------------------

    def names
      match("no conditions", "names")
      NAMES.uniq.each do |n|
        match("name equal to #{n.inspect}", "names", name_is(n))
        match("name contains #{n.inspect}", "names", name_like(n))
      end
      [ "%", "_", "\\", "%%", "\\%", "\\_", "_a", "a_", "%a%", "starBUCKS", "bucks c", "?", "'", "\"", "--", "%s", "ß", "SS", "ı", "I", "i", "Σ", "ς", "é", "É", "e\u0301", "\u0301", "語", "\n", "\t", "  ", "ＦＵＬＬ", "\u01C4", "\u01C6", "aa", "AAA", "aaaa", "\u{1F600}" ].each do |v|
        match("name contains #{v.inspect}", "names", name_like(v))
      end
    end

    # Values with an exponent of many digits are left out: Rails writes them out in full and
    # `1e9999999999` runs the process out of memory.
    VALUES = [
      "50", "50.0", "50.00000", "050", "+50", "-50", "-0.0001", "0", "-0", "0.0", "", " ", "0.0001", "0.00005", "0.00015", "49.99995", "49.99999999999999999999999999999", "50.00000000000000000000000000001",
      "50.00001", "1.5", ".5", "5.", "1_000", "1__0", "1,234.56", "1.234,56", "$50", "50 USD", "abc", " 50", "\t50 ", "\u00a050", "5e1", "5E1", "5d1", "5e", "5e+1", "500e-1", "1e3.5", "- 5", "--5", "0x32", "1.5.5", "٥٠",
      "999999999999999.9999", "999999999999999.99995", "1000000000000000", "123456789012.3456", "123456789012345678901234567890", "1e30", "-1e30", "1e-30", "-1e-30", "1e-300", "1e131071", "1e-16383",
      "1e131072", "1e-16384", "-1e131072", "1e99999999999999999999", "-1e99999999999999999999", "1e-99999999999999999999", "0e99999999999999999999", "NaN", "Infinity", "-Infinity", "nan"
    ].freeze

    # One of these two answers tells any two numbers apart that matter here.
    SPELLINGS = [
      "5.e1", ".5e2", ".e2", "1.5__0", "5e_1", "5e1__0", "5e0_1", "1_e1", "\v50", "50\n", "+-5", "+ 5", "5 0", "5e1d1", "0050e0", "50.00_01",
      " NaN ", "NaN5", "NaN USD", "+NaN", "-NaN", "+Infinity", "Infinityx", " -Infinity\n", "infinity", "Inf", "\u00a0NaN", "５０", "1e28", "79228162514264337593543950335", "0.00000000000000000000000000001e30"
    ].freeze

    def amounts
      SPELLINGS.each { |v| %w[< =].each { |op| match("amount #{op} #{v.inspect}", "amounts", amount(op, v)) } }
      VALUES.each { |v| AMOUNT_OPERATORS.each { |op| match("amount #{op} #{v.inspect}", "amounts", amount(op, v)) } }
    end

    def merchants
      [ m(1), m(2), m(3), m(4), m(5), m(9), m(1).upcase, m(1).delete("-"), "{#{m(1)}}", "{#{m(1)}", "#{m(1)}}", "{#{m(1)}0", "{", "{}", "{}#{m(1)}", m(1)[0..-2], m(1) + "0", m(1) + "-", " " + m(1), m(1) + " ", m(1).sub("d", "g"),
        "d000-0000-0000-4000-8000-0000-0000-0001", "d0-000000-0000-4000-8000-000000000001", "d00000000000-4000-8000-000000000001", "--" + m(1), m(1).sub("-", "--"), "", "Whole Foods", "null" ].each do |v|
        match("merchant #{v.inspect}", "merchants", merchant(v))
      end
      match("a bad merchant fails with no rows too", "empty", merchant("nope"))
      match("a bad merchant fails inside or", "merchants", compound("or", amount(">", "0"), merchant("nope")))
      match("a bad amount fails inside and", "merchants", compound("and", merchant(m(4)), amount(">", "1e131072")))
      match("merchant or a transaction without one", "merchants", compound("or", merchant(m(1)), amount("=", "10")))
      match("two merchants at once", "merchants", merchant(m(1)), merchant(m(2)))
      match("either of two merchants", "merchants", compound("or", merchant(m(1)), merchant(m(2))))
    end

    def dates_and_accounts
      ([ nil ] + @worlds["dates"]["transactions"].map { |x| x["date"] } + %w[1900-01-01 2025-06-17 2100-01-01 2023-02-28]).each do |d|
        match("effective #{d || "always"}", "dates", effective_date: d)
      end
      match("effective date and a condition", "dates", name_like("1"), effective_date: "2024-02-29")
      match("only active and draft accounts of the family", "accounts")
      match("accounts with an effective date", "accounts", effective_date: TODAY)
      match("no transactions", "empty", name_is("x"), amount(">", "1"), merchant(m(1)), effective_date: TODAY)
    end

    def compounds
      foods, big, small = name_like("whole"), amount(">", "60"), amount("<", "50")
      match("and", "ledger", compound("and", foods, big))
      match("or", "ledger", compound("or", foods, big))
      match("two conditions mean and", "ledger", foods, big)
      match("or next to a condition", "ledger", compound("or", foods, big), small)
      match("condition next to or", "ledger", small, compound("or", foods, big))
      match("two ors", "ledger", compound("or", foods, big), compound("or", small, merchant(m(1))))
      match("and next to or", "ledger", compound("and", foods, small), compound("or", big, small))
      match("or of one", "ledger", compound("or", foods))
      match("and of one", "ledger", compound("and", foods))
      match("or of the same twice", "ledger", compound("or", foods, foods))
      match("or of a condition also outside", "ledger", foods, compound("or", foods, big))
      match("or of nothing", "ledger", compound("or"))
      match("and of nothing", "ledger", compound("and"))
      match("or of nothing next to a condition", "ledger", compound("or"), foods)
      match("contradiction", "ledger", compound("and", big, small))
      match("an unknown compound operator is and", "ledger", compound("xor", foods, big))
      match("OR in capitals is and", "ledger", compound("OR", foods, big))
      match("an empty compound operator is and", "ledger", compound("", foods, big))
      # Rails refuses to save these, but runs them.
      match("or inside and", "ledger", compound("and", compound("or", foods, big), small))
      match("and inside or", "ledger", compound("or", compound("and", foods, big), small))
      match("three levels", "ledger", compound("or", compound("and", big, compound("or", merchant(m(1)), merchant(m(2)))), name_is("Shell")))
      match("empty compounds inside or", "ledger", compound("or", compound("and"), foods))
      match("empty or inside and", "ledger", compound("and", compound("or"), foods))
    end

    def unsupported
      match("an operator of numbers on a name", "ledger", cond(NAME, ">", "a"))
      match("an operator of text on an amount", "ledger", cond(AMOUNT, "like", "5"))
      match("an operator of text on a merchant", "ledger", cond(MERCHANT, "like", m(1)))
      match("like in capitals", "ledger", cond(NAME, "LIKE", "a"))
      match("an empty operator", "ledger", cond(NAME, "", "a"))
      match("not equal", "ledger", cond(AMOUNT, "!=", "5"))
      match("an unknown condition", "ledger", cond("transaction_date", "=", "5"))
      match("an empty condition type", "ledger", cond("", "=", "5"))
      match("an unknown condition is found before a bad operator", "ledger", cond(NAME, ">", "a"), cond("nope", "=", "5"))
      match("the first bad operator is reported", "ledger", cond(NAME, ">", "a"), cond(AMOUNT, "like", "5"))
      match("an unknown condition inside a compound", "ledger", cond(NAME, ">", "a"), compound("or", name_is("a"), cond("nope", "=", "5")))
      match("a bad operator inside a compound", "ledger", compound("or", name_is("a"), cond(MERCHANT, ">", "5")))
      match("a bad operator is found before a bad merchant", "ledger", merchant("nope"), cond(NAME, ">", "a"))
      match("a bad operator with no rows", "empty", cond(NAME, ">", "a"))
      match("an unknown resource", "ledger", cond("nope", ">", "a"), resource_type: "account")
      match("a resource in capitals", "ledger", resource_type: "Transaction")
      match("a resource with quotes", "ledger", resource_type: "a \"b\"")
    end

    def sample_condition(rng)
      case rng.rand(3)
      when 0 then rng.rand(3).zero? ? name_is(@worlds["ledger"]["transactions"].sample(random: rng)["name"]) : name_like(%w[whole WHOLE lock o a 1 all e%d _ ed Shell\\ name].sample(random: rng))
      when 1 then amount(AMOUNT_OPERATORS.sample(random: rng), %w[75 62.1 62.10 12.5 40 -40 200 0.01 0 50 74.99999 75.00001 1e2].sample(random: rng))
      else merchant(m(1 + rng.rand(5)))
      end
    end

    def sample_conditions(rng)
      Array.new(rng.rand(4)) do
        rng.rand(2).zero? ? sample_condition(rng) : compound(%w[and or or].sample(random: rng), *Array.new(1 + rng.rand(3)) { sample_condition(rng) })
      end
    end

    def random_matches
      rng = Random.new(20_250_615)
      150.times { |i| match("random #{i}", "ledger", *sample_conditions(rng), effective_date: [ nil, nil, "2025-06-10", TODAY ].sample(random: rng)) }
    end

    # --- applying ---------------------------------------------------------------

    def one_action
      { "category" => set_category, "tags" => set_tags, "merchant" => set_merchant, "name" => set_name }.each do |what, action|
        apply("set #{what} on everything", "ledger", [], [ action ])
        apply("set #{what} on some", "ledger", [ name_like("whole") ], [ action ])
        apply("set #{what} on nothing", "ledger", [ name_is("nope") ], [ action ])
        apply("set #{what} with an effective date", "ledger", [], [ action ], effective_date: "2025-06-10")
        apply("set #{what} twice", "ledger", [], [ action ], runs: 2)
        apply("set #{what} in an empty family", "empty", [], [ action ]) unless what == "tags"
      end
      apply("set name with spaces around", "ledger", [ amount("=", "200") ], [ set_name("  New name ") ])
      apply("set name to other letter case", "ledger", [ name_is("Amazon") ], [ set_name("AMAZON") ])
      apply("set name to the same", "ledger", [ name_is("Amazon") ], [ set_name("Amazon") ])
      apply("set name with quotes and wildcards", "ledger", [ name_is("Amazon") ], [ set_name("O'Neil \"100%\" \\ _ é 😀") ])
      apply("no actions", "ledger", [], [])
    end

    def locks
      [ set_category, set_tags, set_merchant, set_name ].each do |action|
        [ true, false ].each { |flag| apply("#{action["type"]} with ignore_attribute_locks #{flag}", "ledger", [ amount("=", "75") ], [ action ], ignore_locks: flag) }
      end
      apply("everything, ignoring locks", "ledger", [], [ set_category(c(2)), set_tags(g(2)), set_merchant(m(2)), set_name("N") ], ignore_locks: true)
    end

    def several_actions
      apply("four actions", "ledger", [ amount(">=", "0") ], [ set_category, set_tags, set_merchant, set_name ])
      apply("a new name hides a transaction from later actions", "ledger", [ name_like("whole") ], [ set_name("Groceries"), set_category(c(2)) ])
      apply("the same in the other order", "ledger", [ name_like("whole") ], [ set_category(c(2)), set_name("Groceries") ])
      apply("a new name that still matches", "ledger", [ name_like("whole") ], [ set_name("Whole Foods"), set_category(c(2)) ])
      apply("a new merchant hides a transaction from later actions", "ledger", [ merchant(m(2)) ], [ set_merchant(m(1)), set_tags(g(2)) ])
      apply("a locked name still matches", "ledger", [ name_like("lock") ], [ set_name("X"), set_category(c(1)) ])
      apply("a new name, run twice", "ledger", [ name_like("whole") ], [ set_name("Groceries"), set_category(c(2)) ], runs: 2)
      apply("two names", "ledger", [ merchant(m(1)) ], [ set_name("First"), set_name("Second") ])
      apply("two names, the second no longer matches", "ledger", [ name_like("whole") ], [ set_name("First"), set_name("Second") ])
      apply("two categories", "ledger", [], [ set_category(c(1)), set_category(c(2)) ])
      apply("two tags", "ledger", [], [ set_tags(g(1)), set_tags(g(2)) ])
      apply("or with a changed name", "ledger", [ compound("or", name_is("Amazon"), amount("=", "12.5")) ], [ set_name("Z"), set_tags ])
    end

    def missing_records
      { "category" => method(:set_category), "tags" => method(:set_tags), "merchant" => method(:set_merchant) }.each do |what, action|
        apply("#{what} that does not exist", "ledger", [], [ action.(self.class.id("e", 1)) ])
        apply("#{what} that does not exist, nothing matches", "ledger", [ name_is("nope") ], [ action.(self.class.id("e", 1)) ])
        apply("#{what} that does not exist, only a locked transaction", "ledger", [ name_is("Locked all") ], [ action.(self.class.id("e", 1)) ])
        apply("#{what} that does not exist, only a locked transaction, ignoring locks", "ledger", [ name_is("Locked all") ], [ action.(self.class.id("e", 1)) ], ignore_locks: true)
        apply("#{what} that does not exist, only locked tags", "ledger", [ name_is("Locked tags") ], [ action.(self.class.id("e", 1)) ])
        apply("#{what} that does not exist, only a locked category", "ledger", [ name_is("Locked category") ], [ action.(self.class.id("e", 1)) ])
        apply("#{what} that is not an id", "ledger", [], [ action.("Groceries") ])
        apply("#{what} without a value", "ledger", [], [ action.(nil) ])
        apply("#{what} with an empty value", "ledger", [], [ action.("") ])
        apply("#{what} missing, after an action that worked", "ledger", [ amount("=", "200") ], [ set_name("Kept"), action.("") ])
        apply("#{what} missing, before another action", "ledger", [ amount("=", "200") ], [ action.(""), set_name("Not reached unless ignored") ])
      end
      apply("another family's category", "ledger", [], [ set_category(c(3)) ])
      apply("another family's tag", "ledger", [], [ set_tags(g(3)) ])
      apply("another family's merchant", "ledger", [], [ set_merchant(m(5)) ])
      apply("a merchant from a provider", "ledger", [], [ set_merchant(m(3)) ])
      apply("ids of another kind", "ledger", [], [ set_category(g(1)) ])
      [ c(2).upcase, c(2).delete("-"), "{#{c(2)}}", "#{c(2)}-", "{#{c(2)}", " #{c(2)}", c(2) + "\n", "{#{c(2)}-}" ].each { |v| apply("category id #{v.inspect}", "ledger", [ amount("=", "200") ], [ set_category(v) ]) }
      [ nil, "", " ", "\u00a0", "\u3000\t", "\u200b" ].each { |v| apply("name #{v.inspect}", "ledger", [ amount("=", "200") ], [ set_name(v) ]) }
    end

    # A name is saved with the entry's validations, which refuse a date of 30 or more years ago.
    def old_entries
      apply("names of old entries", "dates", [], [ set_name("X") ])
      apply("names of old entries, twice", "dates", [], [ set_name("X") ], runs: 2)
      apply("names of old entries, then the old name again", "dates", [ name_like("Transaction") ], [ set_name("X"), set_name("Y") ])
      apply("30 years before 1 March", "dates", [], [ set_name("X") ], today: "2030-03-01")
      apply("30 years before 29 February", "dates", [], [ set_name("X") ], today: "2028-02-29")
      apply("30 years before 29 February, on the day", { "transactions" => %w[1998-02-27 1998-02-28 1998-03-01].each_with_index.map { |d, i| txn(i + 1, date: d) } }, [], [ set_name("X") ], today: "2028-02-29")
      apply("30 years after 29 February", "dates", [], [ set_name("X") ], today: "2030-02-28")
      apply("before 1970", "dates", [], [ set_name("X") ], today: "1999-12-31")
      apply("the category of old entries", "dates", [], [ act("set_transaction_merchant", m(1)) ])
    end

    def ai_actions
      categorize, detect = act("auto_categorize"), act("auto_detect_merchants")
      apply("auto-categorize", "ledger", [], [ categorize ], ai: true)
      apply("auto-detect merchants", "ledger", [], [ detect ], ai: true)
      apply("auto-categorize ignores ignore_attribute_locks", "ledger", [], [ categorize ], ai: true, ignore_locks: true)
      apply("auto-detect ignores ignore_attribute_locks", "ledger", [], [ detect ], ai: true, ignore_locks: true)
      apply("both, and a name", "ledger", [ name_like("whole") ], [ categorize, set_name("Y"), detect ], ai: true)
      apply("nothing to categorize", "ledger", [ name_is("Locked all") ], [ categorize, detect ], ai: true)
      apply("without a provider", "ledger", [], [ set_category, categorize ])
      apply("without a provider, nothing matches", "ledger", [ name_is("nope") ], [ detect ])
      [ 19, 20, 21, 40, 45 ].each do |n|
        world = { "transactions" => (1..n).map { |i| txn((i * 7919) % 9973, locked: i % 9 == 0 ? %w[category_id] : []) } }
        apply("#{n} transactions in batches", world, [], [ categorize, detect ], ai: true)
      end
    end

    def odd_actions
      apply("an unknown action", "ledger", [], [ act("delete_transaction", "x") ])
      apply("an empty action type", "ledger", [], [ act("", "x") ])
      apply("an unknown action after one that worked", "ledger", [ amount("=", "200") ], [ set_name("Kept"), act("nope") ])
      apply("a bad condition is found before a bad action", "ledger", [ cond("nope", "=", "1") ], [ act("nope") ])
      apply("a bad operator is found before a bad action", "ledger", [ cond(NAME, ">", "1") ], [ act("nope") ])
      apply("a bad action is found before a bad merchant", "ledger", [ merchant("nope") ], [ act("nope") ])
      apply("a bad merchant condition", "ledger", [ merchant("nope") ], [ set_name ])
      apply("a bad amount condition", "ledger", [ amount("=", "1e131072") ], [ set_category ])
      apply("a bad merchant condition is not reached by an action that does nothing", "ledger", [ merchant("nope") ], [ set_name(""), set_merchant("") ])
      apply("a bad merchant condition is found before a missing category", "ledger", [ merchant("nope") ], [ set_category("") ])
      apply("a bad condition without actions", "ledger", [ cond("nope", "=", "1") ], [])
      apply("an unknown resource", "ledger", [], [ set_name ], resource_type: "account")
      apply("an unknown resource without actions", "ledger", [], [], resource_type: "account")
    end

    def random_applications
      rng = Random.new(615)
      120.times do |i|
        actions = [ set_category(c(1 + rng.rand(2))), set_tags(g(1 + rng.rand(2))), set_merchant(m([ 1, 2, 4 ].sample(random: rng))), set_name([ "Renamed", "Whole Foods", "Shell", "New" ].sample(random: rng)), act("auto_categorize"), act("auto_detect_merchants") ]
        apply("random #{i}", "ledger", sample_conditions(rng), actions.sample(1 + rng.rand(4), random: rng), ai: true, ignore_locks: rng.rand(3).zero?, effective_date: [ nil, nil, "2025-06-10" ].sample(random: rng))
      end
    end

    # --- the rest ---------------------------------------------------------------

    def validations
      ok = name_is("a")
      check = ->(name, conditions, actions, **rest) { add("validate", name, { "rule" => rule(conditions, actions, **rest) }) }
      blank = { "type" => "", "operator" => "", "value" => "" }
      check.("valid", [ ok ], [ set_name ])
      check.("no conditions", [], [ set_name ])
      check.("no actions", [ ok ], [])
      check.("nothing at all", [], [])
      check.("four actions", [], [ set_name, set_tags, set_category, set_merchant ])
      check.("two actions of a type", [], [ set_name("a"), set_name("b") ])
      check.("two pairs", [], [ set_name("a"), set_tags, set_name("b"), set_tags ])
      check.("three of a type", [], [ set_name, set_name, set_name ])
      check.("two empty action types", [], [ act(""), act("") ])
      check.("two missing action types", [], [ act(nil), act(nil) ])
      [ "a \"b\" \\ c", "\#{x} \#$y \#@z # \#a", "é 😀\u00a0", "\t\n\r\e\a\b\v\f", "\u0001\u001f\u007f\u0085\u2028" ].each { |v| check.("duplicate types #{v.inspect}", [], [ act(v), act(v) ]) }
      check.("an unknown action is valid", [], [ act("nope") ])
      check.("an action without a value is valid", [], [ act("set_transaction_name", nil) ])
      check.("an empty action type", [], [ act("") ])
      check.("a missing action type", [], [ act(nil, "x") ])
      check.("a blank action type", [], [ act(" \u00a0") ])
      check.("empty and unknown", [], [ act(""), act("nope"), act("") ])
      check.("an empty condition", [ blank ], [ set_name ])
      check.("a condition of nils", [ { "type" => nil, "operator" => nil, "value" => nil } ], [ set_name ])
      check.("two empty conditions", [ blank, blank ], [ set_name ])
      check.("no operator, then no type", [ cond(NAME, "", "a"), cond("", "=", "a"), cond(NAME, "=", "") ], [ set_name ])
      check.("blank value", [ name_is(" ") ], [ set_name ])
      check.("no-break space as a value", [ name_is("\u00a0") ], [ set_name ])
      check.("zero-width space as a value", [ name_is("\u200b") ], [ set_name ])
      check.("an unknown condition is valid", [ cond("nope", "=", "a") ], [ set_name ])
      check.("an operator of another type is valid", [ cond(NAME, ">", "a"), cond(AMOUNT, "like", "a") ], [ set_name ])
      check.("an amount that is no number is valid", [ amount(">", "abc") ], [ set_name ])
      check.("a compound without a value", [ compound("and", ok) ], [ set_name ])
      check.("a compound with a value", [ compound("and", ok).merge("value" => "x") ], [ set_name ])
      check.("an empty compound", [ compound("or") ], [ set_name ])
      check.("a compound without an operator", [ compound("", ok) ], [ set_name ])
      check.("a compound with any operator", [ compound("xor", ok) ], [ set_name ])
      check.("empty conditions in a compound", [ compound("and", blank, blank) ], [ set_name ])
      check.("a compound without an operator and with an empty condition", [ compound("", blank) ], [ set_name ])
      check.("the same fault inside and outside", [ name_is(""), compound("and", name_is("")) ], [ set_name ])
      check.("nested compounds", [ compound("and", compound("or", ok)) ], [ set_name ])
      check.("two nested in one", [ compound("and", compound("or", ok), compound("or", ok)) ], [ set_name ])
      check.("nested in two", [ compound("and", compound("or", ok)), compound("or", compound("or", ok)) ], [ set_name ])
      check.("three levels", [ compound("and", compound("or", compound("and", blank))) ], [ set_name ])
      check.("conditions inside one that is not a compound", [ ok.merge("subs" => [ blank ]) ], [ set_name ])
      check.("a compound inside one that is not a compound", [ ok.merge("subs" => [ compound("and", ok) ]) ], [ set_name ])
      check.("everything wrong", [ blank, compound("", blank, compound("")) ], [ act(""), act("") ], resource_type: "")
      check.("no resource type", [], [ set_name ], resource_type: "")
      check.("a missing resource type", [], [ set_name ], resource_type: nil)
      check.("a blank resource type", [], [ set_name ], resource_type: "  ")
      check.("an unknown resource type is valid", [], [ set_name ], resource_type: "account")
      [ nil, "", " ", "\n\t\v\f\r ", "\0", " \0 ", "\u00a0", "\u3000", "x", " x ", "Groceries" ].each { |v| check.("rule name #{v.inspect}", [], [ set_name ], name: v) }
    end

    def descriptions
      show = ->(name, conditions, actions = [ set_name ], world: "ledger", ai: nil) { add("describe", name, { "world" => world, "rule" => rule(conditions, actions), "ai" => ai }.compact) }
      show.("no conditions", [])
      show.("a name", [ name_is("Shell") ])
      show.("a name like", [ name_like("100% \"x\"") ])
      show.("an amount", [ amount(">=", "5e1 USD") ])
      show.("a merchant", [ merchant(m(1)) ])
      show.("a merchant no transaction has", [ merchant(m(4)) ])
      show.("a merchant from a provider", [ merchant(m(3)) ])
      show.("a merchant id in capitals", [ merchant(m(1).upcase) ])
      show.("a merchant only another family's transactions have", [ merchant(m(5)) ], world: "merchants")
      show.("an empty value", [ name_is("") ])
      show.("a blank value", [ name_is("  ") ])
      show.("the first of two", [ amount("<", "5"), name_is("a") ])
      show.("a compound shows its first", [ compound("or", amount("<", "5"), name_is("a")), name_is("b") ])
      show.("a compound with a merchant", [ compound("and", merchant(m(2)), name_is("a")) ])
      show.("an empty compound", [ compound("and") ])
      show.("a compound in a compound", [ compound("and", compound("or", name_is("a"))) ])
      show.("an unknown condition", [ cond("nope", "=", "a") ])
      show.("an unknown operator", [ cond(NAME, "<>", "a") ])
      show.("all actions", [], [ set_category, set_tags(g(2)), set_merchant, set_name ])
      show.("AI actions", [], [ act("auto_categorize"), act("auto_detect_merchants", "x") ], ai: true)
      show.("actions with records that do not exist", [], [ set_category(c(9)), set_tags(g(3)), set_merchant(m(3)) ])
      show.("actions without values", [], [ set_category(nil), set_tags(""), set_merchant(" ") ])
      show.("an id in capitals", [], [ set_category(c(1).upcase) ])
      show.("an unknown action", [], [ act("nope") ])
    end

    def eligibility
      ask = ->(name, actions, transaction = t(9)) { add("eligible", name, { "world" => "ledger", "transaction" => transaction, "rule" => rule([], actions) }) }
      ask.("no actions", [])
      ask.("a rule for this category", [ set_category(c(2)) ])
      ask.("a rule for another category", [ set_category(c(1)) ])
      ask.("this category as a tag", [ set_tags(c(2)) ])
      ask.("this category second", [ set_name, set_category(c(2)) ])
      ask.("this category in capitals", [ set_category(c(2).upcase) ])
      ask.("a rule without a category", [ set_category("") ])
      ask.("a transaction of another family", [ set_category(c(3)) ], t(13))
    end

    def registries
      add("registry", "without a provider", { "world" => "ledger" })
      add("registry", "with a provider", { "world" => "ledger", "ai" => true })
      add("registry", "with a provider, self-hosted", { "world" => "ledger", "ai" => true, "self_hosted" => true })
    end

    def lowercase
      add("lower", "every character PostgreSQL lower-cases", {})
    end

    # --- edges added by an audit ------------------------------------------------

    AUDIT_NAMES = [
      "50%_off\\", "50%_OFF\\", "50x_off", "\\", "%", "_", "\\%", "%%", "'; DROP TABLE rules; --", "a?b", "$1 $2", "E'\\n'", "\u13A0\u13A1", "\uAB70\uAB71", "\u{10400}desert", "\u{10428}desert",
      "\uFB01nance", "FINANCE", "\u0149", "\u01F0", "\u1E9E", "\u00DF", "\u03A3", "\u03C3", "\u03C2", "\u0130", "i\u0307", "\u0131", "I", "i", "\u212A", "K", "\u2126", "\u03C9", "\u00C5", "A\u030A", "a\u030A", "\u00E5",
      "\u200Ba", "a", "\uFEFFbom", "\u05E9\u05DC\u05D5\u05DD", "e\u0301", "\u00E9", "trailing ", "trailing", "trailing\n", "x" * 300, "\u2160", "\u2170", "\u24B6", "\u24D0"
    ].freeze

    def audit_names
      @worlds["audit names"] = { "transactions" => AUDIT_NAMES.each_with_index.map { |n, i| txn(i + 1, name: n) } }
      AUDIT_NAMES.each do |n|
        label = n.size > 60 ? "a name of #{n.size} characters" : n.inspect
        match("audit: name equal to #{label}", "audit names", name_is(n))
        match("audit: name contains #{label}", "audit names", name_like(n))
      end
      [ "\\%_", "%_off", "_OFF\\", "ff\\", "X" * 299, "X" * 301, "trailing\n", "g\n", "drop table", "fi", "\u030A", "\u0307", "?B", "$1" ].each { |v| match("audit: name contains #{v.size > 60 ? "#{v.size} characters" : v.inspect}", "audit names", name_like(v)) }
    end

    AUDIT_NUMBERS = [
      "1_.5", "1._5", "1.5_", "1.5_e1", "1e5_", "1e", "1e-", "1e+", "1ee1", "1e1.5", "_1", "+_1", "+.5", "-.5", "+-.5", ".", "-", "+", "e", "e5", "1.", "1.e", "-1.", "-e1", "\n1", "\v\f\r1", "\u20031", "1\u2003", "1\u00a0000",
      "-0.0", "-0e5", "-1e-99999999999999999999", "0.00004999", "0.0001000", "0.00010000000000000000000000001", "0.00009999999999999999999999999", "1.49995", "1.50005", "1.99999999999999999999999999999999", "49.9999", "49.99985", "49.99990000000000000000000000000000001",
      "00000000000000000000000000000000000000050", "50.#{"0" * 40}", "50.#{"0" * 40}1", "#{"0" * 40}.5", "999999999999999.99990", "999999999999999.99991", "999999999999999.99989", "-999999999999999.9999", "1D1", "1d+1", "1d-1", "500E-0001", "5e00000000000000000000000000001",
      "9223372036854775807", "9223372036854775808", "18446744073709551616", "1e18", "1e19", "1e-4", "1e-5", "10e-5", "1e27", "1e28", "1e29", "123456789012.34560000000000000000001", "\uFF11", "\u0661", "1/2", "50%", "(50)", "\u221250", "\u20AC50", "1 000", "1'000", "0b1", "0o7", "1e0", "NAN", "INFINITY", "-NaN", "Infinity5", "- Infinity", "Infinity Infinity"
    ].freeze

    def audit_amounts
      AUDIT_NUMBERS.each { |v| %w[< =].each { |op| match("audit: amount #{op} #{v.inspect}", "amounts", amount(op, v)) } }
      %w[0 -0.00001 0.0001 -999999999999999.9999 999999999999999.9999].each { |v| %w[> >= <=].each { |op| match("audit: amount #{op} #{v}", "amounts", amount(op, v)) } }
      # The currency of the entry and of its account plays no part.
      @worlds["currencies"] = { "transactions" => %w[USD EUR JPY KWD BTC].each_with_index.flat_map { |c, i| [ txn(2 * i + 1, amount: "60", currency: c), txn(2 * i + 2, amount: "-60.0001", currency: c) ] } }
      AMOUNT_OPERATORS.each { |op| match("audit: amount #{op} 60 in several currencies", "currencies", amount(op, "60")) }
      match("audit: opposite bounds meet", "amounts", amount(">=", "50"), amount("<=", "50"))
      match("audit: opposite strict bounds", "amounts", amount(">", "50"), amount("<", "50.0001"))
    end

    def audit_dates
      days = %w[0001-01-01 0004-02-29 1582-10-04 1582-10-15 1900-02-28 1900-03-01 1999-12-31 2000-02-29 2000-03-01 2100-02-28 2100-03-01 2400-02-29 9999-12-30 9999-12-31]
      @worlds["audit dates"] = { "transactions" => days.each_with_index.map { |d, i| txn(i + 1, date: d) } }
      days.each { |d| match("audit: effective #{d}", "audit dates", effective_date: d) }
      apply("audit: a name from an effective date on", "audit dates", [], [ set_name("X") ], effective_date: "1999-12-31", today: "2030-02-28")
      { "2024-02-29" => %w[1994-02-27 1994-02-28 1994-03-01], "2025-03-31" => %w[1995-03-30 1995-03-31 1995-04-01], "2030-02-28" => %w[2000-02-27 2000-02-28 2000-02-29], "2030-03-01" => %w[2000-02-29 2000-03-01 2000-03-02],
        "2026-01-01" => %w[1995-12-31 1996-01-01 1996-01-02], "2026-12-31" => %w[1996-12-30 1996-12-31 1997-01-01], "2026-02-28" => %w[1996-02-28 1996-02-29 1996-03-01], "2000-02-29" => %w[1970-02-27 1970-02-28 1970-03-01] }.each do |today, around|
        apply("audit: 30 years before #{today}", { "transactions" => around.each_with_index.map { |d, i| txn(i + 1, date: d) } }, [], [ set_name("X") ], today: today)
      end
    end

    # Rails leaves the other parts of an `or` out of the query when one part is also a condition
    # outside of it, so the database never sees a value it would refuse.
    def audit_dropped_parts
      whole, bad, large = name_like("whole"), merchant("nope"), amount("=", "1e131072")
      match("audit: or repeats a condition outside, next to a bad merchant", "ledger", whole, compound("or", whole, bad))
      match("audit: or repeats a condition outside, after a bad merchant", "ledger", whole, compound("or", bad, whole))
      match("audit: or repeats a condition outside, next to a bad amount", "ledger", whole, compound("or", large, whole))
      match("audit: the condition outside comes last", "ledger", compound("or", whole, bad), whole)
      match("audit: or repeats a condition of an and", "ledger", compound("and", whole, amount(">", "1")), compound("or", bad, amount(">", "1.0")))
      match("audit: the bad merchant is also outside", "ledger", bad, compound("or", whole, bad))
      match("audit: or repeats a condition outside, all good", "ledger", whole, compound("or", whole, merchant(m(2))))
      match("audit: the same bad merchant twice in or", "ledger", compound("or", bad, bad))
      match("audit: a bad amount before a bad merchant", "ledger", large, bad)
      match("audit: a bad merchant before a bad amount", "ledger", bad, large)
      match("audit: a bad amount before a bad merchant in or", "ledger", compound("or", large, bad))
      match("audit: a bad merchant before a bad amount in or", "ledger", compound("or", bad, large))
    end

    # Every lock alone, for every action, with and without the flag.
    def audit_locks
      names = %w[category_id tag_ids merchant_id name]
      rows = names.each_with_index.map { |n, i| txn(i + 1, name: "own #{n}", locked: [ n ]) } + names.each_with_index.map { |n, i| txn(i + 5, name: "entry #{n}", entry_locked: [ n ]) } + [ txn(9, name: "none"), txn(10, name: "case", locked: %w[Category_id CATEGORY_ID tags merchant category]) ]
      @worlds["single locks"] = @worlds["ledger"].slice("categories", "tags", "merchants").merge("transactions" => rows)
      gone = self.class.id("e", 1)
      [ set_category, set_tags, set_merchant, set_name ].each { |a| [ nil, true ].each { |flag| apply("audit: single locks, #{a["type"]}#{", ignoring locks" if flag}", "single locks", [], [ a ], ignore_locks: flag) } }
      [ act("auto_categorize"), act("auto_detect_merchants") ].each { |a| apply("audit: single locks, #{a["type"]}", "single locks", [], [ a ], ai: true) }
      { "category_id" => set_category(gone), "tag_ids" => set_tags(gone) }.each do |lock, a|
        names.each { |n| [ nil, true ].each { |flag| apply("audit: a missing record for #{lock} with only #{n} locked#{", ignoring locks" if flag}", "single locks", [ name_is("own #{n}") ], [ a ], ignore_locks: flag) } }
      end
    end

    def audit_actions
      cat, tag, shop, name = set_category(c(2)), set_tags(g(2)), set_merchant(m(2)), set_name("shell")
      apply("audit: a merchant that starts to match", "ledger", [ compound("or", merchant(m(2)), amount("=", "200")) ], [ shop, cat, name ])
      apply("audit: a merchant that starts to match, run twice", "ledger", [ compound("or", merchant(m(2)), amount("=", "200")) ], [ shop, cat, name ], runs: 2)
      apply("audit: values that are set already", "ledger", [], [ cat, tag, shop, name ], runs: 3)
      apply("audit: AI after the rule's own category", "ledger", [], [ cat, act("auto_categorize"), shop, act("auto_detect_merchants") ], ai: true, runs: 2)
      apply("audit: AI, then a missing category", "ledger", [], [ act("auto_categorize"), set_category("") ], ai: true)
      apply("audit: a fault on the second run too", "ledger", [ name_like("whole") ], [ set_name("Whole Foods"), set_tags("") ], runs: 2)
      apply("audit: a missing category once nothing matches any more", "ledger", [ name_like("whole") ], [ set_name("Gone"), set_category("") ])
      apply("audit: AI with a value", "ledger", [ name_like("whole") ], [ act("auto_categorize", "x") ], ai: true)
      apply("audit: AI with a bad merchant condition", "ledger", [ merchant("nope") ], [ act("auto_detect_merchants") ], ai: true)
      apply("audit: a merchant and a tag with each other's ids", "ledger", [], [ set_merchant(g(1)), set_tags(m(1)) ])
      apply("audit: a name of 300 characters", "ledger", [ name_is("Amazon") ], [ set_name("x" * 300) ])
      apply("audit: a name with a line end", "ledger", [ name_is("Amazon") ], [ set_name("\n a \n") ])
      apply("audit: a name in another normal form", "ledger", [], [ set_name("Cafe\u0301") ])
      apply("audit: a disabled account's transaction by name", "ledger", [ name_is("Whole Foods hidden") ], [ set_name("X"), cat ])
      [ "#{c(2)}--", "{#{c(2)}--}", "-#{c(2)}", "{-#{c(2)}}", "#{c(2)}-}", "{#{c(2)}-", "}", "{", "{}", "-", "-}", "{-}", "--", c(2) + "0", c(2)[0..-2], "c000-0000-0000-4000-8000-0000-0000-0002-", "{C0000000000040008000000000000002-}", "c0000000_0000_4000_8000_000000000002", "\t#{c(2)}" ].each do |v|
        apply("audit: category id #{v.inspect}", "ledger", [ amount("=", "200") ], [ set_category(v) ])
      end
      [ 1, 39, 41, 60 ].each do |n|
        rows = (1..n).map { |i| txn((i * 7919) % 9973, amount: i.to_s, locked: i % 7 == 0 ? %w[merchant_id] : (i % 5 == 0 ? %w[category_id] : [])) }
        apply("audit: #{n} transactions in batches", { "transactions" => rows }, [ amount(">", "1") ], [ act("auto_detect_merchants"), act("auto_categorize") ], ai: true)
      end
    end

    # Every character that is a space somewhere, and some that look like one.
    SPACES = [ *(9..13), 0x1c, 0x1f, 0x20, 0x85, 0xa0, 0x1680, 0x180e, *(0x2000..0x200d), 0x2028, 0x2029, 0x202f, 0x205f, 0x2060, 0x3000, 0xfeff ].freeze

    def audit_blanks
      SPACES.each do |code|
        s = [ code ].pack("U")
        label = format("U+%04X", code)
        apply("audit: a new name of #{label}", "ledger", [ amount("=", "200") ], [ set_name(s) ])
        add("validate", "audit: #{label} everywhere", { "rule" => rule([ cond(s, s, s), compound(s, name_is("a")) ], [ act(s) ], resource_type: s, name: s) })
      end
      [ "\0a", "a\0", " a\0 ", "\0\t\0", "\u0085", "\u200b" ].each { |v| add("validate", "audit: rule name #{v.inspect}", { "rule" => rule([], [ set_name ], name: v) }) }
    end

    def audit_inspect
      { "NUL" => "\u0000", "a control character before a digit" => "\u00011", "a soft hyphen" => "\u00ad", "a zero-width space" => "\u200b", "a byte order mark" => "\ufeff", "a direction mark" => "\u202e", "private use" => "\ue000", "the last control characters" => "\u009f\u00a0", "a combining accent first" => "\u0301", "a family" => "\u{1F468}\u200D\u{1F469}", "# last" => "a#", "# and an escaped quote" => "\#\"{", "two #" => "\#\#{", "a line and paragraph end" => "\u2028\u2029" }.each do |what, v|
        add("validate", "audit: duplicate types with #{what}", { "rule" => rule([], [ act(v), act(v) ]) })
      end
      add("validate", "audit: three kinds, one twice", { "rule" => rule([], [ act("a"), act("b"), act("a") ]) })
      add("validate", "audit: types that differ in letter case", { "rule" => rule([], [ act("a"), act("A") ]) })
    end

    def audit_descriptions
      show = ->(name, conditions, actions = [ set_name ], ai: nil, **rest) { add("describe", "audit: #{name}", { "world" => "ledger", "rule" => rule(conditions, actions, **rest), "ai" => ai }.compact) }
      # Without an action, whose label would fail in the same way.
      show.("an unknown resource", [ name_is("a") ], [], resource_type: "account")
      show.("an unknown resource and an unknown condition", [ cond("nope", "=", "a") ], [], resource_type: "account")
      show.("an unknown resource without conditions", [], [], resource_type: "account")
      show.("an unknown resource with an empty compound", [ compound("or") ], [], resource_type: "account")
      show.("parts of a condition that is no compound", [ amount("<", "5").merge("subs" => [ name_is("a") ]) ])
      show.("a merchant id in braces", [ merchant("{#{m(1)}}") ])
      show.("a merchant that is no id", [ merchant("nope") ])
      show.("a merchant of a disabled account", [ merchant(m(1)) ])
      show.("a no-break space as a value", [ name_is("\u00a0") ])
      show.("a value with spaces around", [ name_like(" a ") ])
      show.("a compound of a compound and a condition", [ compound("and", compound("and"), name_is("a")) ])
      show.("an amount with an empty operator", [ amount("", "5") ])
      show.("an AI action without a provider", [], [ act("auto_categorize") ])

      ask = ->(name, action, ai: nil, **rest) { add("value", "audit: #{name}", { "world" => "ledger", "rule" => rule([], [ action ], **rest), "ai" => ai }.compact) }
      ask.("a category", set_category)
      ask.("a category that does not exist", set_category(c(9)))
      ask.("a new name", set_name)
      ask.("an unknown action", act("nope", "x"))
      ask.("an unknown action without a value", act("nope"))
      ask.("an unknown action with a blank value", act("nope", " \u00a0"))
      ask.("an AI action without a provider", act("auto_categorize", "x"))
      ask.("an AI action without a provider or a value", act("auto_categorize"))
      ask.("an AI action with a value", act("auto_categorize", "x"), ai: true)
    end
end
