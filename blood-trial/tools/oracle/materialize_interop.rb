# The Rails half of materialize_interop.sh, which see.
require "active_support/testing/time_helpers"
include ActiveSupport::Testing::TimeHelpers

abort "run through materialize_interop.sh" unless ActiveRecord::Base.connection.current_database == "store_interop"
ExchangeRate.define_singleton_method(:provider) { nil }
Security.define_singleton_method(:provider) { nil }
TODAY = Date.new(2026, 6, 15)
KINDS = %w[Depository CreditCard Property Vehicle OtherAsset Loan OtherLiability Investment Crypto].freeze
DB = ActiveRecord::Base.connection

def accounts(owner) = Account.where("name LIKE ?", "#{owner}-%").order(:name)
# A line for the shell script.
def say(line) = puts("interop: #{line}")
def ids(owner) = say(accounts(owner).map(&:id).join(" "))
def sync(owner) = accounts(owner).each { |a| Account::Syncer.new(a).perform_sync(nil) }

# Every row of an account but for the columns that say who wrote it and when.
def contents(account)
  %w[balances holdings].map { |t| DB.select_values("SELECT (to_jsonb(t) - '{id,account_id,created_at,updated_at}'::text[])::text FROM #{t} t WHERE account_id = '#{account.id}' ORDER BY 1") } +
    [ DB.select_rows("SELECT balance, cash_balance FROM accounts WHERE id = '#{account.id}'") ]
end

# What must survive an upsert by the other side: the row under each key. Its amounts may change,
# since a second sync of a linked account is not always the same as the first (see the spec).
def identities = %w[balances holdings].flat_map { |t| DB.select_values("SELECT concat_ws(' ', id, account_id, created_at, date, currency, to_jsonb(t) -> 'security_id') FROM #{t} t") }.sort

def same!(what)
  accounts("rails").zip(accounts("blood")).each do |r, b|
    abort "#{what}: #{r.name} and #{b.name} differ:\n#{contents(r).zip(contents(b)).map { |x, y| "#{(x - y).first(3)}\n#{(y - x).first(3)}" }.join("\n")}" unless contents(r) == contents(b)
  end
end

travel_to(TODAY.in_time_zone.change(hour: 12)) do
  case ARGV.last
  when "prepare"
    family = Family.create!(name: "Interop", currency: "USD")
    item = PlaidItem.create!(family:, name: "Bank", access_token: "none", plaid_id: "interop")
    r = Random.new(9000)
    amount = ->(whole) { BigDecimal(r.rand(1..whole * 10_000)) / 10_000 }
    securities = %w[A B C].map { |n| Security.create!(ticker: "INTEROP-#{n}", name: n) }
    currencies = %w[USD EUR JPY]
    securities.product((-12..0).to_a).each { |s, d| Security::Price.create!(security: s, date: TODAY + d, price: amount.(90), currency: currencies.sample(random: r)) if r.rand < 0.5 }
    currencies.permutation(2).to_a.product((-12..0).to_a).each { |(f, t), d| ExchangeRate.find_or_create_by!(from_currency: f, to_currency: t, date: TODAY + d) { |x| x.rate = amount.(3) } if r.rand < 0.7 }
    KINDS.product([ false, true ], [ 0, 1 ]).each_with_index do |(kind, linked, _), i|
      seed = r.rand(1_000_000)
      %w[rails blood].each do |owner|
        q = Random.new(seed)
        money = ->(whole) { (q.rand(2).zero? ? -1 : 1) * BigDecimal(q.rand(1..whole * 10_000)) / 10_000 }
        name = format("%s-%02d", owner, i)
        plaid = PlaidAccount.create!(plaid_item: item, plaid_id: name, plaid_type: "depository", currency: "USD", name:, current_balance: 0) if linked
        account = family.accounts.create!(name:, balance: money.(900), cash_balance: 0, currency: currencies.sample(random: q), accountable: kind.constantize.new, plaid_account: plaid)
        account.entries.create!(name: "Opening", date: TODAY - 10, amount: money.(5000), currency: account.currency, entryable: Valuation.new(kind: "opening_anchor"))
        8.times do |n|
          security, qty, price = securities.sample(random: q), money.(9), money.(80).abs
          trade = q.rand(2).zero?
          account.entries.create!(name: "Entry", date: TODAY - q.rand(0..9), amount: trade ? qty * price : money.(300), currency: currencies.sample(random: q), created_at: Time.current + n,
            entryable: trade ? Trade.new(security:, qty:, price:, currency: currencies.sample(random: q)) : Transaction.new)
        end
        account.holdings.create!(security: securities.first, date: TODAY, qty: 3, price: 12.5, amount: 37.5, currency: account.currency) if linked
        account.balances.create!(date: TODAY - 30, balance: 1, currency: account.currency)
      end
    end
    ids "blood"
  when "compare"
    sync "rails"
    same! "each its own"
    # Rails reads what Blood wrote, through its models.
    balances = accounts("blood").flat_map { |a| a.balances.to_a }
    abort "a balance Blood wrote is not valid" unless balances.all?(&:valid?)
    abort "money does not add up" unless balances.all? { |b| b.end_balance_money == b.end_cash_balance_money + b.end_non_cash_balance_money }
    holdings = accounts("blood").flat_map { |a| a.holdings.includes(:security).to_a }
    abort "a holding Blood wrote cannot be read" unless holdings.all? { |h| h.amount_money.amount == h.amount && h.ticker.start_with?("INTEROP") }
    before = identities
    sync "blood"
    abort "Rails replaced rows that Blood wrote" unless identities == before
    DB.execute("CREATE TABLE interop_before AS SELECT unnest(ARRAY[#{before.map { |x| DB.quote(x) }.join(",")}]) AS row")
    ids "rails"
  when "finish"
    before = DB.select_values("SELECT row FROM interop_before").sort
    abort "Blood replaced rows that Rails wrote" unless identities == before
    same! "each over the other's"
    linked = accounts("blood").count(&:linked?)
    say "#{accounts("rails").size} ledgers (#{linked} linked), #{before.size} rows: equal after a sync by each side, equal again after each synced the other's, and no row was replaced"
  end
end
