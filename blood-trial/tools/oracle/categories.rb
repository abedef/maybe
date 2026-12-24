# Reference data for the Blood `categories` package, produced by running the real Rails models.
#
#   bin/dx oracle test/models/category_test.rb        # once per database, to load the schema
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/categories.rb
#
# Writes blood-trial/fixtures/categories_oracle.json: the constants, the default categories, generated
# sessions (every step with whether Rails accepted it and what was there after it), and the cases in
# which the Blood package differs on purpose, with what Rails does. Everything runs in transactions
# that are rolled back.

require "json"

class CategoriesOracle
  NAMES = %w[Food Rent Pay Pets food Travel].freeze
  TAGS = %w[Trip Gift Work trip].freeze
  ICONS = %w[bus house pill].freeze
  SESSIONS = 150
  STEPS = 14
  ENTRIES = 4

  def run
    data = {
      "colors" => Category::COLORS, "tag_colors" => Tag::COLORS, "icons" => Category.icon_codes,
      "uncategorized_color" => Category::UNCATEGORIZED_COLOR,
      "defaults" => defaults,
      "sessions" => (0...SESSIONS).map { |seed| session(seed) },
      "divergences" => divergences
    }
    File.write(Rails.root.join("blood-trial/fixtures/categories_oracle.json"), JSON.generate(data) + "\n")
    steps = data["sessions"].flat_map { |s| s["steps"] }
    puts "#{data["sessions"].size} sessions, #{steps.size} steps, #{steps.count { |s| !s["ok"] }} refused"
    puts JSON.pretty_generate(data["divergences"])
  end

  private

  def world
    out = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      @family = Family.create!(name: "Oracle", currency: "USD")
      account = @family.accounts.create!(name: "A", balance: 0, currency: "USD", accountable: Depository.new)
      @entries = (1..ENTRIES).map do |i|
        account.entries.create!(name: "e#{i}", date: Date.new(2026, 1, i), amount: 10, currency: "USD", entryable: Transaction.new)
      end
      out = yield
      raise ActiveRecord::Rollback
    end
    out
  end

  def category(name) = name && @family.categories.find_by!(name: name)
  def tag(name) = name && @family.tags.find_by!(name: name)
  def transactions = @entries.map { |e| Transaction.find(e.entryable_id) }

  def snapshot
    {
      "categories" => @family.categories.reload.map { |c|
        { "name" => c.name, "color" => c.color, "icon" => c.lucide_icon, "side" => c.classification, "parent" => c.parent&.name }
      }.sort_by { |c| c["name"] },
      "tags" => @family.tags.reload.map { |t| { "name" => t.name, "color" => t.color } }.sort_by { |t| t["name"] },
      "entries" => transactions.map { |t| { "category" => t.category&.name, "tags" => t.tags.map(&:name).sort } }
    }
  end

  # The whole step is undone when a validation refuses it.
  def attempt
    ActiveRecord::Base.transaction(requires_new: true) { yield }
    true
  rescue ActiveRecord::RecordInvalid
    false
  end

  def attributes(step)
    { name: step["name"], color: step["color"], lucide_icon: step["icon"], classification: step["side"], parent: category(step["parent"]) }
  end

  def perform(step)
    case step["op"]
    when "create" then attempt { @family.categories.create!(attributes(step)) }
    when "edit" then attempt { category(step["who"]).update!(attributes(step)) }
    when "delete" then attempt { category(step["who"]).replace_and_destroy!(category(step["to"])) }
    when "defaults" then attempt { @family.categories.bootstrap! }
    when "categorize" then attempt { transactions[step["entry"]].update!(category: category(step["to"])) }
    when "create_tag" then attempt { @family.tags.create!(name: step["name"], color: step["color"]) }
    when "edit_tag" then attempt { tag(step["who"]).update!(name: step["name"], color: step["color"]) }
    when "delete_tag" then attempt { tag(step["who"]).replace_and_destroy!(tag(step["to"])) }
    when "tag" then attempt { transactions[step["entry"]].update!(tags: step["tags"].map { |t| tag(t) }) }
    end
  end

  def defaults
    world do
      @family.categories.bootstrap!
      @family.categories.order(:created_at, :id).map { |c| [ c.name, c.color, c.lucide_icon, c.classification ] }.sort
    end
  end

  def draft(r, names)
    {
      "name" => r.rand(12).zero? ? " " : NAMES.sample(random: r), "color" => Category::COLORS.sample(random: r),
      "icon" => ICONS.sample(random: r), "side" => r.rand(4).zero? ? "income" : "expense",
      "parent" => r.rand(2).zero? ? names.sample(random: r) : nil
    }
  end

  # Leaves out what the Blood package does differently: see `divergences`.
  def draw(r)
    names = @family.categories.reload.map(&:name).sort
    tags = @family.tags.reload.map(&:name).sort
    kind = r.rand(20)
    who = names.sample(random: r)
    if kind < 6 || (kind < 13 && who.nil?)
      { "op" => "create", **draft(r, names) }
    elsif kind < 9
      step = { "op" => "edit", "who" => who, **draft(r, names - [ who ]) }
      if category(who).subcategories.any?
        step["color"] = category(who).color
        step["side"] = category(who).classification
      end
      step
    elsif kind < 11
      { "op" => "delete", "who" => who, "to" => ([ nil ] + names - [ who ]).sample(random: r) }
    elsif kind < 13
      { "op" => "categorize", "entry" => r.rand(ENTRIES), "to" => ([ nil ] + names).sample(random: r) }
    elsif kind == 13 && r.rand(4).zero?
      { "op" => "defaults" }
    elsif kind < 16 || tags.empty?
      { "op" => "create_tag", "name" => r.rand(12).zero? ? "" : TAGS.sample(random: r), "color" => Tag::COLORS.sample(random: r) }
    elsif kind == 16
      { "op" => "edit_tag", "who" => tags.sample(random: r), "name" => TAGS.sample(random: r), "color" => Tag::COLORS.sample(random: r) }
    elsif kind == 17
      gone = tags.sample(random: r)
      # A replacement already on one of the transactions would be there twice.
      free = (tags - [ gone ]).reject { |t| transactions.any? { |x| (x.tags.map(&:name) & [ gone, t ]).size == 2 } }
      { "op" => "delete_tag", "who" => gone, "to" => ([ nil ] + free).sample(random: r) }
    else
      { "op" => "tag", "entry" => r.rand(ENTRIES), "tags" => tags.sample(r.rand(4), random: r) }
    end
  end

  def session(seed)
    r = Random.new(seed)
    world do
      steps = (0...STEPS).map do
        step = draw(r)
        ok = perform(step)
        { **step, "ok" => ok, "after" => snapshot }
      end
      { "seed" => seed, "steps" => steps }
    end
  end

  def make(name, color: "#4da568", side: "expense", parent: nil)
    @family.categories.create!(name: name, color: color, lucide_icon: "bus", classification: side, parent: parent && category(parent))
  end

  def divergences
    {
      "recoloured_parent_leaves_its_subcategories" => world {
        make("Food")
        make("Fruit", parent: "Food")
        category("Food").update!(color: "#eb5429")
        snapshot["categories"]
      },
      "parent_changes_side_without_its_subcategories" => world {
        make("Food")
        make("Fruit", parent: "Food")
        category("Food").update!(classification: "income")
        snapshot["categories"]
      },
      "a_category_can_be_its_own_parent" => world {
        make("Food")
        category("Food").update!(parent: category("Food"))
        { "categories" => snapshot["categories"], "top_level" => @family.categories.roots.map(&:name) }
      },
      "names_keep_the_spaces_around_them" => world {
        make("Food")
        make(" Food ")
        snapshot["categories"].map { |c| c["name"] }
      },
      "category_replaced_by_itself" => world {
        make("Food")
        transactions[0].update!(category: category("Food"))
        category("Food").replace_and_destroy!(category("Food"))
        { "categories" => snapshot["categories"], "category" => snapshot["entries"][0]["category"] }
      },
      "replacement_tag_already_there" => world {
        %w[Trip Gift].each { |n| @family.tags.create!(name: n) }
        transactions[0].update!(tags: [ tag("Trip"), tag("Gift") ])
        tag("Trip").replace_and_destroy!(tag("Gift"))
        snapshot["entries"][0]["tags"]
      },
      "a_color_can_be_anything" => world {
        make("Food", color: "tomato")
        snapshot["categories"][0]["color"]
      },
      # No-break space, ideographic space, zero-width space, byte order mark, left-to-right mark.
      "blanks_of_other_kinds" => world {
        [ "\u00a0", "\u3000", "\u200b", "\ufeff", "\u200e", "\u00a0Food\u3000" ].map do |name|
          made = @family.categories.new(name: name, color: "#4da568", lucide_icon: "bus", classification: "expense")
          { "name" => name, "accepted" => made.save, "kept" => made.persisted? ? made.reload.name : nil }
        end
      }
    }
  end
end

ActiveJob::Base.queue_adapter = :test
CategoriesOracle.new.run
