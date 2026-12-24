# Generates blood-trial/fixtures/budget.json by running the real Budget and BudgetCategory.
#
#   bin/dx oracle test/models/budget_test.rb      # once per database, loads the schema
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/budget.rb
#
# Two layers. `origin: "test"` cases are transcribed from test/models/budget_test.rb: the
# expectation is written here as the test asserts it, and this script stops if Rails disagrees.
# `origin: "oracle"` cases state only an input; everything expected is what Rails answered.
#
# Every case starts from emptied tables (TRUNCATE, which PostgreSQL can roll back, and which also
# makes an unordered SELECT return rows in insertion order) in a savepoint that is rolled back.
# The `expense`, `income` and `history` members of a budget case are the answers of the real
# IncomeStatement for transactions this script creates; the port takes them as plain inputs.
require "json"
require "active_support/testing/time_helpers"

class BudgetOracle
  include ActiveSupport::Testing::TimeHelpers

  OUT = Rails.root.join("blood-trial/fixtures/budget.json")
  TODAY = Date.new(2026, 12, 23) # what the transcribed tests call Date.current
  GROUPS = %w[param month window sync budget].freeze
  FAILED = { "error" => "NoMethodError" }.freeze

  def initialize
    @cases = GROUPS.index_with { [] }
    @random = Random.new(20_261_224)
  end

  def run
    test_cases
    param_cases
    month_cases
    window_cases
    sync_cases
    budget_cases
    edge_cases
    write
  end

  private
    # --- recording -----------------------------------------------------------------

    def oracle(group, name, given)
      input, expected = answer(group, given)
      record(group, name, "app/models/budget.rb", "oracle", input, expected)
    end

    def transcribed(name, given, wanted)
      input, actual = answer("window", given)
      wanted.each { |k, v| raise "#{name}: Rails says #{actual[k].inspect}" unless v == :present ? actual[k] : actual[k] == v }
      # assert_not_nil says only that there is a value.
      expected = wanted.to_h { |k, v| v == :present ? [ "#{k}_present", true ] : [ k, v ] }
      record("window", name, "test/models/budget_test.rb: #{name}", "test", input, expected)
    end

    def record(group, name, source, origin, input, expected)
      list = @cases.fetch(group)
      list << { id: format("budget-%s-%03d", group, list.size + 1), name: name, source: source, origin: origin, input: input, expected: expected }
    end

    def answer(group, given)
      result = nil
      ActiveRecord::Base.transaction(requires_new: true) do
        ActiveRecord::Base.connection.execute("TRUNCATE families, exchange_rates CASCADE")
        result = send("answer_#{group}", given)
        raise ActiveRecord::Rollback
      end
      result
    end

    def dec(number) = number.nil? ? nil : BigDecimal(number.to_s).to_s("F")
    def cash(money) = money.nil? ? nil : [ dec(money.amount), money.currency.iso_code ]
    def big(text) = text && BigDecimal(text)

    # The value, or a marker for the nil arithmetic Ruby raises on.
    def tried
      yield
    rescue NoMethodError
      FAILED
    end

    # --- running the Ruby code -----------------------------------------------------

    def answer_param(text)
      expected = begin
        date = Budget.param_to_date(text)
        { "start" => date.iso8601, "param" => Budget.date_to_param(date) }
      rescue Date::Error => e
        { "error" => e.class.name, "message" => e.message }
      end
      [ { "text" => text }, expected ]
    end

    def answer_month(day)
      date = Date.iso8601(day)
      budget = Budget.find_or_create_by!(
        family: Family.create!(name: "F"), start_date: date.beginning_of_month, end_date: date.end_of_month
      ) { |b| b.currency = "USD" }
      expected = {
        "start" => budget.period.start_date.iso8601, "end" => budget.period.end_date.iso8601,
        "days" => budget.period.days, "param" => budget.to_param, "name" => budget.name
      }
      [ { "day" => day }, expected ]
    end

    def answer_window(given)
      family = Family.create!(name: "F", currency: "USD")
      Array(given[:entries]).each { |day| spend(family, day, "100", "USD", nil) }
      travel_to(Time.iso8601(given[:now])) do
        Time.use_zone(given[:zone] || "UTC") do
          start = Date.iso8601(given[:month])
          budget = Budget.new(family: family, start_date: start, end_date: start.end_of_month, currency: "USD")
          input = {
            "now" => given[:now], "zone" => Time.zone.name, "today" => Date.current.iso8601, "host_today" => Date.today.iso8601,
            "west_of_utc" => 2.years.ago.beginning_of_month.utc_offset.negative?,
            "oldest_entry" => family.entries.order(:date).first&.date&.iso8601, "month" => given[:month]
          }
          [ input, {
            "valid" => Budget.budget_date_valid?(start, family: family), "previous" => budget.previous_budget_param,
            "next" => budget.next_budget_param, "current" => budget.current?
          } ]
        end
      end
    end

    def answer_sync(given)
      family = Family.create!(name: "F", currency: given[:family_currency])
      names = {}
      given[:categories].each { |c| names[c[:id]] = category(family, c, names) }
      month = Date.iso8601(given[:existing_month] || "2026-12-01")
      if given[:existing]
        before = family.budgets.create!(start_date: month, end_date: month.end_of_month, currency: given[:currency], budgeted_spending: 1000)
        given[:existing].each do |id, amount|
          before.budget_categories.create!(category: names.fetch(id), budgeted_spending: big(amount), currency: given[:currency])
        end
      end
      Array(given[:reclassified]).each { |id, classification| names.fetch(id).update_columns(classification: classification) }
      ids = names.to_h { |name, c| [ c.id, name ] }
      old = before ? before.budget_categories.reload.map { |bc| [ bc.id, ids.fetch(bc.category_id), dec(bc.budgeted_spending), bc.currency ] } : []
      listed = family.categories.reload.map { |c| describe_category(c, ids) }
      budget = travel_to(Time.utc(2026, 12, 23, 12)) { Budget.find_or_bootstrap(family, start_date: Date.iso8601(given[:month] || "2026-12-15")) }
      input = {
        "today" => "2026-12-23", "month" => given[:month] || "2026-12-15", "family_currency" => given[:family_currency], "categories" => listed,
        "existing" => before && { "currency" => before.currency, "budgeted_spending" => dec(before.budgeted_spending), "budget_categories" => old.map { |o| o.drop(1) } }
      }
      return [ input, { "budget" => nil } ] if budget.nil?

      raise "made a second budget" if before && budget.id != before.id
      now = budget.budget_categories.reload.to_a
      kept = old.map(&:first)
      listed_ids = listed.map { |c| c["id"] }
      expected = {
        "budget" => { "start" => budget.start_date.iso8601, "end" => budget.end_date.iso8601, "currency" => budget.currency, "budgeted_spending" => dec(budget.budgeted_spending), "expected_income" => dec(budget.expected_income) },
        # Rails creates these in the order of an unordered SELECT, so the order is pinned here.
        "added" => now.reject { |bc| kept.include?(bc.id) }.map { |bc| [ ids.fetch(bc.category_id), dec(bc.budgeted_spending), bc.currency ] }.sort_by { |a| listed_ids.index(a[0]) },
        "removed" => old.reject { |o| now.map(&:id).include?(o.first) }.map { |o| o[1] }
      }
      budget.sync_budget_categories
      raise "sync is not idempotent" unless budget.budget_categories.reload.pluck(:id).sort == now.map(&:id).sort
      [ input, expected ]
    end

    def answer_budget(given)
      family = Family.create!(name: "F", currency: given[:family_currency])
      names = {}
      given[:categories].each { |c| names[c[:id]] = category(family, c, names) }
      given[:rates].each { |day, from, to, rate| ExchangeRate.create!(date: day, from_currency: from, to_currency: to, rate: big(rate)) }
      given[:spending].each { |day, amount, currency, id| spend(family, day, amount, currency, id && names.fetch(id)) }
      month = Date.new(2026, 12, 1)
      made = family.budgets.create!(start_date: month, end_date: month.end_of_month, currency: given[:currency],
                                    budgeted_spending: big(given[:budgeted]), expected_income: big(given[:expected]))
      given[:allocations].each do |id, amount, currency|
        made.budget_categories.create!(category: names.fetch(id), budgeted_spending: big(amount), currency: currency || given[:currency])
      end
      Array(given[:reclassified]).each { |id, classification| names.fetch(id).update_columns(classification: classification) }

      budget = Budget.find(made.id)
      @ids = names.to_h { |name, c| [ c.id, name ] }
      @rows = {}
      budget.budget_categories.each { |bc| @rows[bc.id] = "b-#{@ids.fetch(bc.category_id)}" }
      raise "rows are not in insertion order" unless @rows.values == given[:allocations].map { |a| "b-#{a[0]}" }
      statement = family.income_statement
      input = {
        "month" => "2026-12-01", "currency" => budget.currency, "family_currency" => family.currency,
        "budgeted_spending" => dec(budget.budgeted_spending), "expected_income" => dec(budget.expected_income),
        "categories" => family.categories.map { |c| describe_category(c, @ids) },
        "budget_categories" => budget.budget_categories.map { |bc| { "id" => @rows[bc.id], "category" => @ids.fetch(bc.category_id), "budgeted_spending" => dec(bc.budgeted_spending), "currency" => bc.currency } },
        "expense" => describe_totals(statement.expense_totals(period: budget.period)),
        "income" => describe_totals(statement.income_totals(period: budget.period)),
        "history" => describe_history(statement)
      }
      [ input, describe_budget(budget) ]
    end

    def category(family, c, names)
      family.categories.create!(name: c[:name], color: c[:color] || "#6172F3", lucide_icon: "shapes",
                                classification: c[:classification] || "expense", parent: c[:parent] && names.fetch(c[:parent]))
    end

    def spend(family, day, amount, currency, category)
      account = family.accounts.first || family.accounts.create!(name: "Checking", balance: 0, currency: "USD", accountable: Depository.new)
      Entry.create!(account: account, name: "t", date: day, amount: big(amount), currency: currency, entryable: Transaction.new(category: category))
    end

    def describe_category(c, ids)
      { "id" => ids.fetch(c.id), "name" => c.name, "color" => c.color, "parent" => c.parent_id && ids.fetch(c.parent_id), "classification" => c.classification }
    end

    def describe_totals(totals)
      { "total" => dec(totals.total), "categories" => totals.category_totals.map { |ct| describe_total(ct) } }
    end

    def describe_total(ct) = [ ct.category.id && @ids.fetch(ct.category.id), dec(ct.total), dec(ct.weight) ]

    # Row order comes from a GROUP BY on random ids, so it is pinned here. Medians are doubles.
    def describe_history(statement)
      rows = statement.send(:category_stats).select { |s| s.classification == "expense" }
      order = [ nil, *@ids.keys ]
      whole = statement.send(:family_stats)
      {
        "median_expense" => dec(whole.find { |s| s.classification == "expense" }&.median),
        "median_income" => dec(whole.find { |s| s.classification == "income" }&.median),
        "categories" => rows.sort_by { |s| order.index(s.category_id) }.map { |s| [ s.category_id && @ids.fetch(s.category_id), dec(s.median), dec(s.avg) ] }
      }
    end

    def percent(value) = value.to_f.infinite? ? "Infinity" : dec(value)

    def segments(list) = list.map { |s| [ @rows.fetch(s[:id], s[:id]), s[:color], dec(s[:amount]) ] }

    def describe_budget(b)
      {
        "initialized" => b.initialized?, "allocations_valid" => b.allocations_valid?,
        "budgeted_spending" => cash(b.budgeted_spending_money), "expected_income" => cash(b.expected_income_money),
        "allocated_spending" => cash(b.allocated_spending_money), "available_to_allocate" => cash(b.available_to_allocate_money),
        "allocated_percent" => percent(b.allocated_percent),
        "actual_spending" => cash(b.actual_spending_money), "available_to_spend" => cash(b.available_to_spend_money),
        "percent_of_budget_spent" => tried { percent(b.percent_of_budget_spent) }, "overage_percent" => percent(b.overage_percent),
        "actual_income" => cash(b.actual_income_money), "actual_income_percent" => tried { percent(b.actual_income_percent) },
        "remaining_expected_income" => tried { cash(b.remaining_expected_income_money) }, "surplus_percent" => tried { percent(b.surplus_percent) },
        "estimated_spending" => cash(b.estimated_spending_money), "estimated_income" => cash(b.estimated_income_money),
        "income_categories" => b.income_category_totals.map { |ct| describe_total(ct) },
        "expense_categories" => b.expense_category_totals.map { |ct| describe_total(ct) },
        "donut" => segments(b.to_donut_segments_json),
        "groups" => BudgetCategory::Group.for(b.budget_categories).map { |g| [ g.name, g.color, @rows.fetch(g.budget_category.id), g.budget_subcategories.map { |s| @rows.fetch(s.id) } ] },
        "budget_categories" => b.budget_categories.map { |bc| describe_budget_category(bc) },
        "uncategorized" => describe_budget_category(b.uncategorized_budget_category)
      }
    end

    def describe_budget_category(bc)
      {
        "id" => @rows.fetch(bc.id, bc.id), "name" => bc.name, "color" => bc.category.color, "initialized" => bc.initialized?, "subcategory" => bc.subcategory?,
        "budgeted_spending" => cash(bc.budgeted_spending_money), "actual_spending" => cash(bc.actual_spending_money),
        "available_to_spend" => cash(bc.available_to_spend_money), "percent_of_budget_spent" => percent(bc.percent_of_budget_spent),
        "avg_monthly_expense" => cash(bc.avg_monthly_expense_money), "median_monthly_expense" => cash(bc.median_monthly_expense_money),
        "siblings" => bc.siblings.map { |s| @rows.fetch(s.id) },
        "subcategories" => bc.subcategories.map { |s| @rows.fetch(s.id) }.sort_by { |id| @rows.values.index(id) },
        "max_allocation" => tried { dec(bc.max_allocation) },
        "donut" => segments(bc.to_donut_segments_json)
      }
    end

    # --- inputs --------------------------------------------------------------------

    def test_cases
      now = "#{TODAY.iso8601}T12:00:00Z"
      two_years = 24.months.before(TODAY).beginning_of_month.iso8601
      three_years = 36.months.before(TODAY).beginning_of_month.iso8601
      this_month = TODAY.beginning_of_month.iso8601
      transcribed("budget_date_valid? allows going back 2 years even without entries", { now: now, month: two_years }, { "valid" => true })
      transcribed("budget_date_valid? allows going back to earliest entry date if more than 2 years ago",
                  { now: now, month: three_years, entries: [ 36.months.before(TODAY).iso8601 ] }, { "valid" => true })
      transcribed("budget_date_valid? does not allow dates before earliest entry or 2 years ago",
                  { now: now, month: three_years, entries: [ 12.months.before(TODAY).iso8601 ] }, { "valid" => false })
      transcribed("budget_date_valid? does not allow future dates beyond current month",
                  { now: now, month: 2.months.after(TODAY).beginning_of_month.iso8601 }, { "valid" => false })
      transcribed("previous_budget_param returns nil when date is too old", { now: now, month: two_years }, { "previous" => nil })
      transcribed("previous_budget_param returns param when date is valid", { now: now, month: this_month }, { "previous" => :present })
    end

    def param_cases
      Date::ABBR_MONTHNAMES.compact.each { |m| oracle("param", "month #{m}", "#{m.downcase}-2026") }
      Date::MONTHNAMES.compact.each { |m| oracle("param", "full name #{m}", "#{m}-2025") }
      [
        "DEC-2026", "dEc-2026", "dec-26", "dec-0", "dec-0000", "dec-7", "dec-999", "dec-02026", "dec-12026", "dec-999999", "dec-+7", "dec--5", "dec--0", "dec-+-5",
        "dec-2026 ", "dec-2026\n", "dec-2026-01", "dec-2026.json", "dec-20_26", "dec-2026dec", " dec-2026", "dec -2026", "dec- 2026", "dec-", "dec", "", "-2026", "-",
        "decem-2026", "decemberx-2026", "sept-2026", "juneau-2026", "mayor-2026", "12-2026", "dec 2026", "dec/2026", "2026-12", "2026-dec", "mai-2026", "d\u00e9c-2026",
        "dec\u20132026", "dec-\u0662\u0660\u0662\u0666", "dec-x", "dec-+", "jan-1583", "oct-1582", "jan-0001",
        "dec-1000000", "dec--1000000", "dec-99999999999", "dec-123456789012345678901234567890"
      ].each { |text| oracle("param", "text #{text.inspect}", text) }
    end

    def month_cases
      (1..12).each { |m| oracle("month", "a day in month #{m}", format("2026-%02d-%02d", m, m * 2)) }
      %w[2024-02-29 2024-02-01 2023-02-28 2100-02-28 2000-02-29 1900-02-01 2026-01-31 2026-12-31 2027-01-01 1970-01-01 1969-12-31 0999-05-05 9999-12-31 1583-01-01]
        .each { |day| oracle("month", "the month of #{day}", day) }
    end

    def window_cases
      noon = ->(day) { "#{day}T12:00:00Z" }
      # Every month around both ends of the window, for ordinary and awkward days.
      %w[2026-12-23 2026-01-01 2026-01-31 2024-02-29 2026-03-31 2026-02-28].each do |today|
        first = Date.iso8601(today).beginning_of_month
        [ -26, -25, -24, -23, -12, -1, 0, 1, 2 ].each do |n|
          oracle("window", "#{n} months from #{today}, no entries", { now: noon[today], month: (first >> n).iso8601 })
        end
        [ [ -40, 14 ], [ -40, 0 ], [ -24, 9 ], [ -23, 0 ], [ -25, 27 ], [ -3, 3 ], [ 2, 0 ] ].each do |back, days|
          entry = (first >> back) + days
          [ back - 1, back, -25, -24 ].uniq.each do |n|
            oracle("window", "#{n} months from #{today}, oldest entry #{entry}", { now: noon[today], month: (first >> n).iso8601, entries: [ entry.iso8601, today ].uniq })
          end
        end
      end
      # Zones: two years ago starts at midnight there, a Date at midnight UTC.
      %w[America/New_York America/Los_Angeles Europe/London Europe/Paris Asia/Tokyo Pacific/Auckland Atlantic/Azores Pacific/Honolulu Asia/Kolkata].each do |zone|
        %w[2026-12-23T12:00:00Z 2026-07-15T12:00:00Z].each do |now|
          first = Date.iso8601(now[0, 10]).beginning_of_month
          [ -25, -24, -23 ].each { |n| oracle("window", "#{n} months, #{zone}, #{now}", { now: now, zone: zone, month: (first >> n).iso8601 }) }
          oracle("window", "-24 months, #{zone}, #{now}, entry in that month", { now: now, zone: zone, month: (first >> -24).iso8601, entries: [ ((first >> -24) + 20).iso8601 ] })
        end
        # The month turns at different times here and on the server.
        %w[2027-01-01T03:00:00Z 2026-12-31T23:30:00Z 2026-12-31T12:00:00Z].each do |now|
          %w[2026-11-01 2026-12-01 2027-01-01 2027-02-01].each do |month|
            oracle("window", "#{month} in #{zone} at #{now}", { now: now, zone: zone, month: month })
          end
        end
      end
    end

    def sync_cases
      plain = [ { id: "food", name: "Food" }, { id: "rent", name: "Rent" }, { id: "pay", name: "Pay", classification: "income" }, { id: "cafe", name: "Cafe", parent: "food" } ]
      base = { family_currency: "USD", currency: "USD", categories: plain }
      oracle("sync", "a first budget", base)
      oracle("sync", "a first budget without categories", base.merge(categories: []))
      oracle("sync", "only income categories", base.merge(categories: [ plain[2] ]))
      oracle("sync", "a first budget in euros", base.merge(family_currency: "EUR"))
      oracle("sync", "nothing to change", base.merge(existing: { "food" => "100", "rent" => "200.5", "cafe" => "0" }))
      oracle("sync", "one category is new", base.merge(existing: { "food" => "100", "rent" => "200.5" }))
      oracle("sync", "every category is new", base.merge(existing: {}))
      oracle("sync", "a budgeted category became income", base.merge(existing: { "food" => "100", "rent" => "200.5", "cafe" => "3" }, reclassified: { "rent" => "income" }))
      oracle("sync", "all became income", base.merge(existing: { "rent" => "1", "food" => "2", "cafe" => "3" }, reclassified: { "rent" => "income", "food" => "income", "cafe" => "income" }))
      oracle("sync", "one leaves and one joins", base.merge(existing: { "rent" => "1", "food" => "2", "cafe" => "3" }, reclassified: { "rent" => "income", "pay" => "expense" }))
      oracle("sync", "the family changed currency", base.merge(family_currency: "EUR", existing: { "food" => "100" }))
      oracle("sync", "next month", base.merge(month: "2027-01-01"))
      oracle("sync", "the last day of this month", base.merge(month: "2026-12-31"))
      oracle("sync", "two years ago", base.merge(month: "2024-12-31"))
      oracle("sync", "25 months ago", base.merge(month: "2024-11-30"))
      25.times do |i|
        list = Array.new(@random.rand(1..9)) { |n| { id: "c#{n}", name: "C#{n}", classification: %w[expense expense income][@random.rand(3)] } }
        existing = list.select { @random.rand(2).zero? }.shuffle(random: @random).to_h { |c| [ c[:id], amount(3) ] }
        flipped = list.select { @random.rand(4).zero? }.to_h { |c| [ c[:id], %w[expense income][@random.rand(2)] ] }
        oracle("sync", "random #{i + 1}", base.merge(categories: list, existing: existing, reclassified: flipped))
      end
    end

    TREE = [
      { id: "home", name: "Home", color: "#db5a54" }, { id: "food", name: "Food", color: "#eb5429" }, { id: "eat", name: "Eating out", parent: "food" },
      { id: "shop", name: "Groceries", parent: "food" }, { id: "pay", name: "Salary", color: "#4da568", classification: "income" }
    ].freeze

    def budget(name, **given)
      defaults = { family_currency: "USD", currency: "USD", categories: TREE, rates: [], spending: [], budgeted: "1000", expected: "3000",
                   allocations: [ [ "home", "500" ], [ "food", "300" ], [ "eat", "100" ], [ "shop", "150" ] ] }
      oracle("budget", name, defaults.merge(given))
    end

    def budget_cases
      day = "2026-12-10"
      spent = [ [ day, "450.25", "USD", "home" ], [ day, "120.10", "USD", "eat" ], [ "2026-12-31", "80.0001", "USD", "shop" ], [ "2026-12-01", "33.33", "USD", "food" ],
                [ day, "12.5", "USD", nil ], [ day, "-2500", "USD", "pay" ], [ day, "-20", "USD", nil ] ]
      budget("an ordinary month", spending: spent)
      budget("nothing spent")
      budget("not set up yet", budgeted: nil, expected: nil, spending: spent, allocations: %w[home food eat shop].map { |c| [ c, "0" ] })
      budget("not set up, with allocations", budgeted: nil, expected: nil, spending: spent)
      budget("only spending is set", expected: nil, spending: spent)
      budget("only income is set", budgeted: nil, spending: spent)
      budget("no categories at all", categories: [], allocations: [], spending: [ [ day, "40", "USD", nil ], [ day, "-90", "USD", nil ] ])
      budget("no categories and nothing spent", categories: [], allocations: [])
      budget("categories but none budgeted", allocations: [], spending: spent)
      budget("nothing allocated", allocations: %w[home food eat shop].map { |c| [ c, "0" ] }, spending: spent)

      budget("a budget of zero", budgeted: "0", expected: "0", spending: spent)
      budget("a budget of zero and nothing spent", budgeted: "0", expected: "0")
      budget("a budget of zero, nothing allocated", budgeted: "0", expected: "0", allocations: [ [ "home", "0" ] ])
      budget("a negative budget and nothing spent", budgeted: "-10", expected: "-10")
      budget("a negative budget with spending", budgeted: "-10", expected: "-10", spending: spent)
      budget("negative allocations", allocations: [ [ "home", "-50" ], [ "food", "20" ], [ "eat", "-5" ] ], spending: spent)

      # The edges of allocated, available and spent, one ten-thousandth to each side.
      %w[799.9999 800 800.0001].each { |total| budget("allocated 800 of #{total}", budgeted: total, spending: spent) }
      %w[99.9999 100 100.0001].each do |amount|
        budget("spent #{amount} of 100", budgeted: "100", allocations: [ [ "home", "100" ] ], spending: [ [ day, amount, "USD", "home" ] ])
        budget("earned #{amount} of 100", expected: "100", spending: [ [ day, "-#{amount}", "USD", "pay" ] ])
      end
      budget("subcategories exactly fill the parent", allocations: [ [ "food", "300" ], [ "eat", "100" ], [ "shop", "200" ] ])
      budget("subcategories exceed the parent", allocations: [ [ "food", "300" ], [ "eat", "250" ], [ "shop", "200" ] ])
      budget("a subcategory whose parent is not budgeted", allocations: [ [ "home", "10" ], [ "eat", "250" ] ], spending: spent)
      budget("a parent that became income", allocations: [ [ "home", "10" ], [ "eat", "250" ], [ "shop", "1" ] ], reclassified: { "food" => "income" }, spending: spent)
      budget("budget categories in another order", allocations: [ [ "shop", "1" ], [ "eat", "2" ], [ "food", "3" ], [ "home", "4" ] ], spending: spent)

      names = [ [ "a", "apple" ], [ "b", "Banana" ], [ "c", "\u00c9clair" ], [ "d", "Zoo" ], [ "e", "zebra" ], [ "f", "Z" ], [ "g", "10" ], [ "h", "9" ] ]
      budget("groups are in byte order", categories: names.map { |id, name| { id: id, name: name } }, allocations: names.map { |id, _| [ id, "1" ] })
      budget("subcategories are in byte order", categories: [ { id: "p", name: "P", color: "#111111" }, *names.map { |id, name| { id: id, name: name, parent: "p" } } ],
             allocations: [ [ "p", "9" ], *names.map { |id, _| [ id, "1" ] } ], spending: names.each_with_index.map { |(id, _), i| [ day, (i + 1).to_s, "USD", id ] })
      budget("equal totals", categories: %w[x y z].map { |n| { id: n, name: n } }, allocations: %w[x y z].map { |n| [ n, "5" ] }, spending: %w[x y z].map { |n| [ day, "7", "USD", n ] })
      budget("a refund in a spending category", spending: [ [ day, "100", "USD", "home" ], [ day, "-30", "USD", "home" ] ])
      budget("a zero transaction", spending: [ [ day, "0", "USD", "home" ] ])

      budget("widest amounts", budgeted: "999999999999999.9999", expected: "999999999999999.9999", allocations: [ [ "home", "999999999999999.9999" ], [ "food", "999999999999999.9999" ] ],
             spending: [ [ day, "999999999999999.9999", "USD", "home" ], [ day, "999999999999999.9999", "USD", nil ], [ day, "-999999999999999.9999", "USD", "pay" ] ])
      budget("smallest amounts", budgeted: "0.0001", expected: "0.0001", allocations: [ [ "home", "0.0001" ] ], spending: [ [ day, "0.0001", "USD", "home" ], [ day, "0.0002", "USD", nil ], [ day, "-0.0002", "USD", "pay" ] ])
      budget("a large part of a small budget", budgeted: "0.0003", expected: "0.0007", allocations: [ [ "home", "0.0003" ] ], spending: [ [ day, "999999999999999.9999", "USD", "home" ], [ day, "-999999999999999.9999", "USD", "pay" ] ])

      budget("a euro family", family_currency: "EUR", currency: "EUR", spending: spent.map { |d, a, _, c| [ d, a, "EUR", c ] })
      budget("converted spending", family_currency: "EUR", currency: "EUR", spending: spent, rates: [ [ day, "USD", "EUR", "0.923456" ], [ "2026-12-31", "USD", "EUR", "0.91" ] ])
      budget("no rate counts one for one", family_currency: "JPY", currency: "JPY", spending: spent)
      budget("the family changed currency after the budget", family_currency: "EUR", currency: "USD", spending: spent, allocations: [ [ "home", "500", "USD" ], [ "food", "300", "EUR" ] ])
      budget("currencies of the parts differ", currency: "GBP", allocations: [ [ "home", "500", "USD" ], [ "food", "300", "EUR" ], [ "eat", "7", "JPY" ] ], spending: spent)

      history = [ 1, 2, 3, 4 ].flat_map { |m| [ [ "2026-0#{m}-05", (m * 100).to_s, "USD", "home" ], [ "2026-0#{m}-06", (m * 33.35).round(2).to_s, "USD", "eat" ], [ "2026-0#{m}-07", "-#{m * 1000}", "USD", "pay" ], [ "2026-0#{m}-08", m.to_s, "USD", nil ] ] }
      budget("medians of an even number of months", spending: history)
      budget("medians of an odd number of months", spending: history + spent)
      budget("medians only of other months, not set up", budgeted: nil, expected: nil, spending: history)
      budget("averages that do not end", spending: [ [ "2026-01-01", "1", "USD", "home" ], [ "2026-02-01", "1", "USD", "home" ], [ "2026-03-01", "2", "USD", "home" ] ])

      240.times { |i| budget("random #{i + 1}", **random_world) }
    end

    # Up to `digits` whole digits and up to four places; never negative.
    def amount(digits)
      places = @random.rand(0..4)
      (BigDecimal(@random.rand(10**(@random.rand(1..digits) + places))) / 10**places).to_s("F")
    end

    def random_world
      currencies = %w[USD EUR JPY]
      family_currency = currencies[@random.rand(3)]
      roots = Array.new(@random.rand(1..5)) { |n| { id: "r#{n}", name: "#{%w[a B c D e][n]}#{@random.rand(100)}", color: format("#%06x", @random.rand(0x1000000)), classification: @random.rand(4).zero? ? "income" : "expense" } }
      children = Array.new(@random.rand(0..6)) do |n|
        parent = roots[@random.rand(roots.size)]
        { id: "s#{n}", name: "s#{@random.rand(100)}-#{n}", parent: parent[:id], classification: parent[:classification] }
      end
      list = roots + children
      digits = @random.rand(1..9)
      budgeted_ones = list.select { |c| c[:classification] == "expense" }.reject { |c| c[:parent] && @random.rand(8).zero? }.shuffle(random: @random)
      budgeted_ones = budgeted_ones.map { |c| [ c[:id], @random.rand(5).zero? ? "0" : amount(digits) ] }
      whole = budgeted_ones.select { |id, _| id.start_with?("r") }.sum(BigDecimal("0")) { |_, a| BigDecimal(a) }
      budgeted = [ nil, amount(digits + 1), whole.to_s("F"), (whole * 2).to_s("F"), (whole + BigDecimal("0.0001")).to_s("F") ][@random.rand(5)]
      spending = Array.new(@random.rand(0..14)) do
        date = @random.rand(3).zero? ? Date.new(2026, 1, 1) + @random.rand(330) : Date.new(2026, 12, 1) + @random.rand(31)
        value = amount(digits)
        [ date.iso8601, @random.rand(3).zero? && value.to_d.nonzero? ? "-#{value}" : value, @random.rand(4).zero? ? currencies[@random.rand(3)] : family_currency, @random.rand(6).zero? ? nil : list[@random.rand(list.size)][:id] ]
      end
      foreign = spending.reject { |s| s[2] == family_currency || @random.rand(4).zero? }.map { |s| [ s[0], s[2] ] }.uniq
      {
        family_currency: family_currency, currency: @random.rand(10).zero? ? currencies[@random.rand(3)] : family_currency, categories: list,
        rates: foreign.map { |date, from| [ date, from, family_currency, (BigDecimal(@random.rand(1..3_000_000)) / 1_000_000).to_s("F") ] },
        spending: spending, budgeted: budgeted, expected: [ nil, "0", amount(digits + 1), amount(digits) ][@random.rand(4)], allocations: budgeted_ones
      }
    end

    # --- edges added by the audit ----------------------------------------------------
    # Recorded last, so that the cases above keep their ids and their random numbers.

    def edge_cases
      edge_params
      edge_months
      edge_windows
      edge_syncs
      edge_budgets
      edge_random
    end

    def edge_params
      [
        "MAY-2026", "may--1", "may-2026may", "mayy-2026", "ma-2026", "june2026", "june-+2026", "june- +2026", "\tdec-2026", "dec\t-2026", "\ufeffdec-2026", "dec-2026\u0000", "dec\u0000-2026",
        "dec-\uff12\uff10\uff12\uff16", "dec-_2026", "dec-1,000", "dec-1e3", "dec-0x10", "dec-00000000002026", "dec-+00000000000", "dec--00000000001", "\u017fep-2026", "dec\u22122026", "dec-\u22125",
        "dec--999999", "jan--999999", "feb-1500", "feb-0000", "sep-1752", "december-26", "december", "december-", "DECEMBER--0001", "%-2026", "%b-%Y", "_ec-2026", "de%-2026", "marc-2026", "march -2026", "0dec-2026"
      ].each { |text| oracle("param", "edge #{text.inspect}", text) }
    end

    def edge_months
      %w[1500-02-10 1582-09-30 1582-10-01 1582-11-01 1700-02-28 1900-02-28 2000-02-01 2400-02-29 2026-04-30 2026-05-01 2026-06-30 0001-01-01 9999-02-28]
        .each { |day| oracle("month", "edge, the month of #{day}", day) }
    end

    def edge_windows
      at = ->(name, now, month, zone: "UTC", entries: nil) { oracle("window", "edge, #{name}", { now: now, zone: zone, month: month, entries: entries }) }
      # The month two years ago in zones at the far ends, at an odd offset, or that changed theirs.
      %w[Pacific/Kiritimati Pacific/Pago_Pago America/St_Johns Asia/Kathmandu America/Sao_Paulo Africa/Casablanca America/Scoresbysund Africa/Abidjan].each do |zone|
        at.call("two years ago in #{zone}", "2026-04-15T12:00:00Z", "2024-04-01", zone: zone)
        at.call("two years ago in #{zone}, entry on the last day before", "2026-04-15T12:00:00Z", "2024-04-01", zone: zone, entries: %w[2024-03-31])
        at.call("25 months ago in #{zone}, entry on the last day of it", "2026-04-15T12:00:00Z", "2024-03-01", zone: zone, entries: %w[2024-03-31 2026-04-01])
      end
      # The last instant of a month and the first of the next, there and here.
      %w[2026-12-31T23:59:59Z 2027-01-01T00:00:00Z 2024-02-29T23:59:59Z 2024-03-01T00:00:00Z].each do |now|
        this_month = Date.iso8601(now[0, 10]).beginning_of_month
        %w[UTC Pacific/Kiritimati Pacific/Pago_Pago].each do |zone|
          [ -24, 0, 1 ].each { |n| at.call("#{n} months at #{now} in #{zone}", now, (this_month >> n).iso8601, zone: zone) }
        end
      end
      noon = "2026-12-23T12:00:00Z"
      at.call("an entry 25 years ago", noon, "2001-01-01", entries: %w[2001-01-31])
      at.call("before an entry 25 years ago", noon, "2000-12-01", entries: %w[2001-01-01])
      at.call("the month after an entry 25 years ago", noon, "2001-02-01", entries: %w[2001-01-31])
      at.call("only a future entry", noon, "2027-03-01", entries: %w[2027-03-05])
      at.call("a future entry and two years ago", noon, "2024-12-01", entries: %w[2027-03-05])
      at.call("a hundred years ahead", noon, "2126-12-01")
      at.call("the oldest of several entries, listed last", noon, "2020-06-01", entries: %w[2026-01-01 2023-05-05 2020-06-30])
      at.call("February 29 two years on", "2028-02-29T12:00:00Z", "2026-02-01")
      at.call("before February 29 two years on", "2028-02-29T12:00:00Z", "2026-01-01")
    end

    def edge_syncs
      names = [ { id: "a", name: "Food" }, { id: "b", name: "food" }, { id: "c", name: "%" }, { id: "d", name: "_" }, { id: "e", name: "Pay", classification: "income" }, { id: "f", name: "F", parent: "a" }, { id: "g", name: "G", parent: "e", classification: "income" } ]
      base = { family_currency: "USD", currency: "USD", categories: names }
      oracle("sync", "edge, names that differ in case, and wildcards", base)
      oracle("sync", "edge, some of them on record", base.merge(existing: { "b" => "1", "d" => "2" }))
      oracle("sync", "edge, only a subcategory on record", base.merge(existing: { "f" => "9.9999" }))
      oracle("sync", "edge, only the parent became income", base.merge(existing: { "a" => "5", "f" => "4" }, reclassified: { "a" => "income" }))
      oracle("sync", "edge, only the child became income", base.merge(existing: { "a" => "5", "f" => "4" }, reclassified: { "f" => "income" }))
      oracle("sync", "edge, all kinds swapped", base.merge(existing: { "f" => "4", "a" => "5", "b" => "6" }, reclassified: { "a" => "income", "b" => "income", "c" => "income", "d" => "income", "e" => "expense", "f" => "income", "g" => "expense" }))
      oracle("sync", "edge, negative and widest amounts stay", base.merge(existing: { "a" => "-1.0001", "b" => "999999999999999.9999", "c" => "-999999999999999.9999" }))
      oracle("sync", "edge, a budget in yen for a family in dinars", base.merge(family_currency: "KWD", currency: "JPY", existing: { "c" => "100" }, reclassified: { "a" => "income" }))
      oracle("sync", "edge, on record but too old", base.merge(existing: { "a" => "1" }, existing_month: "2024-11-01", month: "2024-11-30"))
      oracle("sync", "edge, on record and just young enough", base.merge(existing: { "a" => "1" }, existing_month: "2024-12-01", month: "2024-12-31"))
      oracle("sync", "edge, on record but in the future", base.merge(existing: { "a" => "1" }, existing_month: "2027-01-01", month: "2027-01-31"))
      oracle("sync", "edge, on record last month", base.merge(existing: { "e" => "1", "a" => "2" }, existing_month: "2026-11-01", month: "2026-11-30"))
    end

    def edge_budgets
      day = "2026-12-10"
      flat = ->(*ids) { ids.map { |id| { id: id, name: id.upcase } } }
      each_one = ->(*ids, amount) { ids.map { |id| [ id, amount ] } }

      # Percentages that end in a tie, or never end.
      [ %w[3 1], %w[3 2], %w[7 5], %w[6 1], %w[800 0.0001], %w[0.0003 0.0002], %w[64 0.0001], %w[1000000 0.0005], %w[99999999.9999 33333333.3333], %w[999999999999999.9999 0.0001] ].each do |whole, part|
        budget("edge, #{part} of #{whole}", budgeted: whole, expected: whole, allocations: [ [ "home", whole ] ], spending: [ [ day, part, "USD", "home" ], [ day, "-#{part}", "USD", "pay" ] ])
        budget("edge, #{whole} against #{part}", budgeted: part, expected: part, allocations: [ [ "home", part ] ], spending: [ [ day, whole, "USD", "home" ], [ day, "-#{whole}", "USD", "pay" ] ])
      end

      # Signs: plans, rows and limits below zero.
      budget("edge, negative plans and earnings", budgeted: "-0.0001", expected: "-0.0001", spending: [ [ day, "-5", "USD", "pay" ] ])
      budget("edge, a negative plan spent and earned beyond", budgeted: "-100", expected: "-100", spending: [ [ day, "50", "USD", "home" ], [ day, "-50", "USD", "pay" ] ])
      budget("edge, an unset plan and an overage", budgeted: nil, expected: "0", spending: [ [ day, "50", "USD", "home" ] ])
      budget("edge, negative siblings raise the limit", allocations: [ [ "food", "10" ], [ "eat", "-5" ], [ "shop", "-7.5" ] ])
      budget("edge, a negative parent", allocations: [ [ "food", "-10" ], [ "eat", "-20" ], [ "shop", "3" ] ], spending: [ [ day, "4", "USD", "eat" ] ])
      budget("edge, allocations that cancel out", budgeted: "0", allocations: [ [ "home", "50" ], [ "food", "-50" ] ])
      budget("edge, allocations below nothing", budgeted: "10", allocations: [ [ "home", "50" ], [ "food", "-50.0001" ] ])
      budget("edge, spending on a row of zero", allocations: [ [ "home", "0" ], [ "food", "5" ] ], spending: [ [ day, "0.0001", "USD", "home" ] ])
      budget("edge, a row spent to the last cent", budgeted: "5", allocations: [ [ "home", "5" ] ], spending: [ [ day, "5", "USD", "home" ] ])
      budget("edge, a refund larger than the spending", spending: [ [ day, "10", "USD", "home" ], [ day, "-30", "USD", "home" ], [ day, "-1", "USD", "eat" ] ])

      # Who is a child of whom.
      budget("edge, only a subcategory spent", spending: [ [ day, "10", "USD", "eat" ] ])
      budget("edge, only a subcategory is budgeted", allocations: [ [ "eat", "10" ] ], spending: [ [ day, "10", "USD", "food" ] ])
      budget("edge, a subcategory became income", reclassified: { "eat" => "income" }, spending: [ [ day, "10", "USD", "eat" ] ])
      budget("edge, an income category is budgeted", allocations: [ [ "pay", "70" ], [ "home", "10" ] ], spending: [ [ day, "-90", "USD", "pay" ], [ day, "4", "USD", "pay" ] ])
      budget("edge, two parents with children in turn", categories: [ *flat.call("p", "q"), { id: "p1", name: "2", parent: "p" }, { id: "q1", name: "1", parent: "q" }, { id: "p2", name: "1b", parent: "p" }, { id: "q2", name: "0", parent: "q" } ],
             allocations: [ [ "q2", "1" ], [ "p1", "2" ], [ "q", "30" ], [ "p2", "4" ], [ "p", "50" ], [ "q1", "6" ] ], spending: %w[p q p1 q1 p2 q2].each_with_index.map { |id, i| [ day, (2**i).to_s, "USD", id ] })
      budget("edge, one child", allocations: [ [ "food", "12.3456" ], [ "eat", "1" ] ])

      # Names and shares that tie, or nearly do.
      budget("edge, names in either case and with wildcards", categories: [ %w[a food], %w[b Food], %w[c FOOD], %w[d %], %w[e _], [ "f", "O'Brien" ], [ "g", " food" ], [ "h", "fo\"od\\" ], [ "i", "\u{1f355}" ], [ "j", "e\u0301" ], [ "k", "\u00e9" ] ].map { |id, name| { id: id, name: name } },
             allocations: each_one.call(*%w[a b c d e f g h i j k], "1"), spending: %w[a b c d e f g h i j k].each_with_index.map { |id, i| [ day, (11 - i).to_s, "USD", id ] })
      budget("edge, a share equal to the uncategorized one", spending: [ [ day, "7", "USD", "home" ], [ day, "7", "USD", nil ], [ day, "-3", "USD", "pay" ], [ day, "-3", "USD", nil ] ])
      budget("edge, shares a double cannot tell apart", categories: flat.call("x", "y"), allocations: each_one.call("x", "y", "1"),
             spending: [ [ day, "999999999999999.9998", "USD", "x" ], [ day, "999999999999999.9999", "USD", "y" ] ])
      budget("edge, shares one ten-thousandth apart", categories: flat.call("x", "y", "z"), allocations: each_one.call("x", "y", "z", "1"), spending: [ [ day, "5", "USD", "x" ], [ day, "5.0001", "USD", "y" ], [ day, "4.9999", "USD", "z" ] ])

      # Days just inside and outside the month.
      budget("edge, the days around the month", spending: [ [ "2026-11-30", "1", "USD", "home" ], [ "2026-12-01", "2", "USD", "home" ], [ "2026-12-31", "4", "USD", "home" ], [ "2027-01-01", "8", "USD", "home" ], [ "2026-11-30", "-1", "USD", "pay" ], [ "2026-12-31", "-4", "USD", "pay" ] ])

      # Rates: long, tiny, large, for the wrong day, for the other direction.
      money_abroad = [ [ day, "10.01", "EUR", "home" ], [ day, "0.0001", "JPY", "food" ], [ day, "-77.7", "EUR", "pay" ] ]
      budget("edge, a long and a tiny rate", spending: money_abroad, rates: [ [ day, "EUR", "USD", "1.0123456789" ], [ day, "JPY", "USD", "0.00000001" ] ])
      budget("edge, a large rate", family_currency: "IDR", currency: "IDR", spending: money_abroad, rates: [ [ day, "EUR", "IDR", "17654.321" ] ])
      budget("edge, a rate for the day before", spending: money_abroad, rates: [ [ "2026-12-09", "EUR", "USD", "2" ] ])
      budget("edge, only the opposite rate", spending: money_abroad, rates: [ [ day, "USD", "EUR", "2" ] ])
      budget("edge, a rate of zero", spending: money_abroad, rates: [ [ day, "EUR", "USD", "0" ] ])
      budget("edge, currencies without and with three decimal places", family_currency: "KWD", currency: "JPY", budgeted: "10.5555", allocations: [ [ "home", "1.2345", "KWD" ] ], spending: [ [ day, "1.2345", "KWD", "home" ], [ day, "3", "JPY", "home" ] ])

      # A PostgreSQL median is a double.
      budget("edge, a median that is not exact", spending: [ [ "2026-01-05", "0.1", "USD", "home" ], [ "2026-02-05", "0.2", "USD", "home" ], [ "2026-01-05", "-0.1", "USD", "pay" ], [ "2026-02-05", "-0.7", "USD", "pay" ] ])
      budget("edge, medians of a single month", spending: [ [ "2026-01-31", "1234.5678", "USD", "eat" ], [ "2026-01-01", "0.0001", "USD", nil ] ])
      budget("edge, a history of income only", spending: [ [ "2026-01-31", "-12", "USD", "home" ], [ "2026-03-01", "-13", "USD", "home" ] ])
    end

    # Random budgets with what `random_world` never draws: plans and rows below zero, equal amounts,
    # rows in other currencies, and wide amounts beside tiny ones.
    def edge_random
      random = Random.new(1_582)
      pick = ->(list) { list[random.rand(list.size)] }
      number = -> { pick.call([ "0", "1", "1", "5", "0.0001", "0.3333", "2.5", "99.995", "1234567.8901", "99999999999.9999" ]) }
      signed = -> { n = number.call; random.rand(4).zero? && n != "0" ? "-#{n}" : n }
      60.times do |i|
        roots = Array.new(random.rand(1..4)) { |n| { id: "r#{n}", name: "#{pick.call(%w[a A _ %])}#{n}", classification: pick.call(%w[expense expense expense income]) } }
        children = Array.new(random.rand(0..5)) { |n| pick.call(roots).then { |r| { id: "s#{n}", name: "#{pick.call(%w[z Z 0])}#{n}", parent: r[:id], classification: r[:classification] } } }
        list = roots + children
        rows = list.reject { random.rand(6).zero? }.shuffle(random: random).map { |c| [ c[:id], signed.call, pick.call([ nil, nil, nil, "EUR", "JPY" ]) ] }
        spending = Array.new(random.rand(0..10)) { [ format("2026-%02d-%02d", pick.call([ 10, 11, 12, 12, 12 ]), random.rand(1..30)), signed.call, pick.call(%w[USD USD EUR]), pick.call([ nil, *list.pluck(:id) ]) ] }
        rates = spending.select { |s| s[2] == "EUR" }.map(&:first).uniq.reject { random.rand(3).zero? }.map { |date| [ date, "EUR", "USD", pick.call(%w[1.07 0.5 1.123456789]) ] }
        budget("edge, random #{i + 1}", categories: list, allocations: rows, spending: spending, rates: rates, budgeted: pick.call([ nil, signed.call, signed.call, "10" ]), expected: pick.call([ nil, signed.call, signed.call ]))
      end
    end

    # --- writing -------------------------------------------------------------------

    def write
      all = @cases.values.flatten
      document = {
        fixture: "budget", version: 1,
        generated_by: "bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/budget.rb",
        conventions: {
          amounts: "Decimal numbers as JSON strings; money is [amount, currency].",
          percents: "Decimal text of up to 32 digits, or \"Infinity\". Ruby divides by a double, so a divisor of more than 15 digits makes the percentage inexact.",
          category_totals: "[category id or null for uncategorized, total, weight in percent]; a parent's total includes its children's.",
          history: "Expense rows only: [category id or null, median, average]. A null median means the family has no such transactions.",
          error: "NoMethodError marks arithmetic on an amount that is not set.",
          groups: "[name, color, budget category, budget subcategories].",
          segments: "[id, color, amount].",
          expected: "test cases list only what the Ruby test asserts; oracle cases list everything observed."
        },
        case_count: all.size, test_count: all.count { |c| c[:origin] == "test" }, oracle_count: all.count { |c| c[:origin] == "oracle" },
        groups: @cases.map { |operation, cases| { operation: operation, cases: cases } }
      }
      File.write(OUT, compact(document))
      puts "#{OUT}: #{all.size} cases (#{document[:test_count]} test, #{document[:oracle_count]} oracle)"
      @cases.each { |operation, cases| puts "  #{operation}: #{cases.size}" }
    end

    # One case per line, so that a regenerated file diffs by case.
    def compact(document)
      head = JSON.pretty_generate(document.except(:groups)).delete_suffix("\n}")
      groups = document[:groups].map do |group|
        lines = group[:cases].map { |c| "      #{JSON.generate(c)}" }.join(",\n")
        "    {\"operation\": #{JSON.generate(group[:operation])}, \"cases\": [\n#{lines}\n    ]}"
      end
      "#{head},\n  \"groups\": [\n#{groups.join(",\n")}\n  ]\n}\n"
    end
end

ActiveRecord::Base.transaction do
  BudgetOracle.new.run
  raise ActiveRecord::Rollback
end
