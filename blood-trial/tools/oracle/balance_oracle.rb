# Generates fixtures/balance_reverse_oracle.json and fixtures/balance_forward_oracle.json: ledgers
# chosen here, rows calculated by the real Balance::ReverseCalculator and Balance::ForwardCalculator
# on records read back from Postgres. Every calculated row is also saved, and the four generated
# columns in the fixture are the ones Postgres computed.
#
#   bin/dx oracle test/models/balance/reverse_calculator_test.rb     # once: loads the schema
#   bin/dx rails env RAILS_ENV=test PLAID_CLIENT_ID=foo PLAID_SECRET=bar \
#     bin/rails runner blood-trial/tools/oracle/balance_oracle.rb
#
# The output is the same on every run: today is fixed, and random ledgers come from a seed.
# Everything happens in transactions that are rolled back.
require_relative "balance_fixture_format"
require "active_support/testing/time_helpers"

F = BalanceFixtureFormat
abort "run with RAILS_ENV=test" unless Rails.env.test?
# A missing rate must stay missing: with a provider configured, Rails would fetch it.
abort "unset SYNTH_API_KEY: the oracle must not call a rate provider" if ExchangeRate.provider

TODAY = Date.new(2026, 6, 15)

LEDGERS = []

def ledger(id, name, type, currency: "USD", balance: "0", entries: [], holdings: [], rates: [])
  raise "duplicate id #{id}" if LEDGERS.any? { |l| l[:id] == id }
  LEDGERS << { id:, name:, type:, currency:, balance:, entries:, holdings:, rates: }
end

# Builders: day offset first, amount next.
def opening(day, amount, currency = nil) = { type: "opening_anchor", day:, amount:, currency: }
def current(day, amount, currency = nil) = { type: "current_anchor", day:, amount:, currency: }
def recon(day, amount, currency = nil) = { type: "reconciliation", day:, amount:, currency: }
def txn(day, amount, currency = nil) = { type: "transaction", day:, amount:, currency: }
def trade(day, amount, currency = nil) = { type: "trade", day:, amount:, currency: }
def held(day, amount, currency = nil) = { day:, amount:, currency: }
def rate(day, from, to, rate) = { day:, from:, to:, rate: }

KINDS = %w[Depository CreditCard Property Vehicle OtherAsset Loan OtherLiability Investment Crypto].freeze

# --- nothing, or almost nothing ------------------------------------------------------------------

KINDS.each do |kind|
  ledger "empty-#{kind.downcase}", "no entries and no holdings: #{kind}", kind, balance: "1234.5678"
  ledger "every-entry-type-#{kind.downcase}", "each entry type once, with holdings: #{kind}", kind, balance: "9.99",
    entries: [ opening(-5, "1000.10"), txn(-4, "25.2525"), txn(-3, "-40.4"), trade(-3, "300.03"), recon(-2, "777.7777"), trade(-1, "-120.5"), txn(-1, "0"), current(0, "1500.55") ],
    holdings: [ held(-4, "10"), held(-3, "310.5"), held(-2, "305.25"), held(-1, "190.1234"), held(0, "200") ]
end
ledger "cached-negative", "no anchor: a negative cached balance", "Depository", balance: "-52.0101"
ledger "cached-investment-with-holdings", "no anchor: cached balance split into cash and today's holdings", "Investment", balance: "500.5", holdings: [ held(0, "120.25"), held(0, "80.0001") ]
ledger "holdings-exceed-total", "holdings worth more than the account: negative cash", "Investment", balance: "100", entries: [ current(0, "100"), txn(-1, "5") ], holdings: [ held(0, "250"), held(-1, "240") ]

# --- which anchors, which dates ------------------------------------------------------------------

ledger "cached-balance-ignored", "a current anchor beats the cached balance", "Depository", balance: "1", entries: [ current(0, "900"), txn(-2, "10") ]
ledger "stale-current-anchor", "current anchor 3 days old: the range ends there and later entries are ignored", "Depository", balance: "77", entries: [ current(-3, "900"), txn(-4, "10"), txn(-1, "50"), txn(0, "60") ]
ledger "future-current-anchor", "current anchor 2 days ahead", "Depository", entries: [ current(2, "900"), txn(1, "10"), txn(-1, "5") ]
ledger "current-anchor-only", "only a current anchor", "Depository", entries: [ current(0, "900") ]
ledger "current-anchor-only-investment", "only a current anchor, with holdings that day and the day before", "Investment", entries: [ current(0, "900") ], holdings: [ held(0, "300"), held(-1, "250") ]
ledger "opening-anchor-only-today", "only an opening anchor, today: the cached balance is ignored", "Depository", balance: "55", entries: [ opening(0, "900") ]
ledger "opening-anchor-only-past", "only an opening anchor: cached balance back to it", "Depository", balance: "55", entries: [ opening(-3, "900") ]
ledger "opening-after-current", "opening anchor after the current anchor", "Depository", entries: [ current(-3, "900"), opening(-1, "100"), txn(-2, "5") ]
ledger "opening-day-after-current", "opening anchor the day after the current anchor", "Loan", entries: [ current(-3, "900"), opening(-2, "100") ]
ledger "future-entries-only", "no anchor and every entry after tomorrow", "Depository", balance: "55", entries: [ txn(3, "10"), txn(4, "-2") ]
ledger "first-entry-tomorrow", "no anchor and the first entry tomorrow: today is the day before it", "Depository", balance: "55", entries: [ txn(1, "10") ]
ledger "first-entry-today", "no anchor and the first entry today", "Depository", balance: "55", entries: [ txn(0, "10") ]
ledger "start-reconciliation-before", "no opening anchor: starts at a reconciliation older than the entries", "Depository", entries: [ recon(-5, "1"), txn(-3, "10"), current(0, "100") ]
ledger "start-reconciliation-after", "no opening anchor: starts the day before the first entry, before the first valuation", "Depository", entries: [ recon(-2, "1"), txn(-3, "10"), current(0, "100") ]
ledger "start-reconciliation-day-before", "no opening anchor: first valuation is on the day before the first entry", "Depository", entries: [ recon(-4, "1"), txn(-3, "10"), current(0, "100") ]
ledger "start-reconciliation-same-day", "no opening anchor: first valuation and first entry on one day", "Depository", entries: [ recon(-3, "1"), txn(-3, "10"), current(0, "100") ]
ledger "before-opening-ignored", "entries and holdings before the opening anchor", "Investment", entries: [ opening(-2, "500"), txn(-4, "33"), trade(-3, "44"), current(0, "600") ], holdings: [ held(-3, "70"), held(-2, "100"), held(-1, "110"), held(0, "120") ]
ledger "opening-day-flows", "a transaction on the opening anchor's day", "Depository", entries: [ opening(-2, "500"), txn(-2, "33"), txn(-2, "-7"), txn(-1, "10"), current(0, "600") ]
ledger "opening-day-flows-loan", "a payment on the opening anchor's day of a loan", "Loan", entries: [ opening(-2, "500"), txn(-2, "-33"), txn(-1, "-10"), current(0, "400") ]
ledger "opening-day-trade", "a trade on the opening anchor's day", "Investment", entries: [ opening(-2, "500"), trade(-2, "100"), current(0, "600") ], holdings: [ held(-3, "20"), held(-2, "120"), held(-1, "130"), held(0, "140") ]
ledger "current-day-flows", "entries on the current anchor's day are undone", "CreditCard", entries: [ current(0, "600"), txn(0, "33.33"), txn(0, "-7") ]
ledger "opening-is-day-before-current", "two-day account", "Depository", entries: [ opening(-1, "500"), current(0, "600"), txn(0, "-100") ]
ledger "two-opening-anchors", "two opening anchors, the later-dated one first", "Depository", entries: [ opening(-2, "500"), opening(-4, "300"), current(0, "600"), txn(-3, "9") ]
ledger "two-opening-anchors-in-date-order", "two opening anchors, the earlier-dated one first", "Depository", entries: [ opening(-4, "300"), opening(-2, "500"), current(0, "600"), txn(-3, "9") ]
ledger "two-current-anchors", "two current anchors, the older first", "Depository", entries: [ opening(-4, "300"), current(-1, "550"), current(0, "600"), txn(-1, "9") ]
ledger "two-current-anchors-newest-first", "two current anchors, the newer first", "Depository", entries: [ opening(-4, "300"), current(0, "600"), current(-1, "550"), txn(-1, "9") ]

# --- several entries on one day ------------------------------------------------------------------

ledger "many-on-one-day", "twelve entries on one day", "Investment", entries: [ opening(-3, "1000"), current(0, "1100") ] + 6.times.flat_map { |i| [ txn(-1, (i.even? ? "-" : "") + "#{i}.#{i}1"), trade(-1, (i.odd? ? "-" : "") + "#{i * 3}.07") ] }, holdings: [ held(-1, "10"), held(-1, "20.2"), held(-1, "30.03"), held(0, "61") ]
ledger "in-and-out-cancel", "inflow and outflow of the same amount", "Depository", entries: [ txn(-1, "12.34"), txn(-1, "-12.34"), current(0, "50") ]
ledger "zero-amounts", "entries and holdings of zero", "Investment", entries: [ txn(-1, "0"), trade(-1, "0"), current(0, "0") ], holdings: [ held(0, "0"), held(-1, "0") ]
ledger "listed-out-of-order", "entries created newest first", "Depository", entries: [ current(0, "50"), txn(0, "3"), txn(-1, "-2"), txn(-3, "1") ]
ledger "valuation-and-flow-same-day", "a reconciliation and transactions on one day", "CreditCard", entries: [ opening(-3, "10"), txn(-2, "4.5"), recon(-2, "20"), txn(-1, "-1"), current(0, "21") ]

# --- holdings and trades -------------------------------------------------------------------------

ledger "holding-gaps", "days without holdings between days with them", "Investment", entries: [ opening(-5, "1000"), current(0, "1200") ], holdings: [ held(-5, "100"), held(-3, "130"), held(0, "150") ]
ledger "holding-before-range", "a holding dated the day before the range sets the first day's market flow", "Investment", entries: [ txn(-1, "5"), current(0, "1200") ], holdings: [ held(-3, "40"), held(-2, "100"), held(-1, "130"), held(0, "150") ]
ledger "holding-after-range", "holdings after the current anchor", "Crypto", entries: [ opening(-2, "100"), current(-1, "120") ], holdings: [ held(-2, "10"), held(-1, "20"), held(0, "30"), held(1, "40") ]
ledger "holdings-only", "holdings and no entries", "Investment", balance: "500", holdings: [ held(-2, "10"), held(0, "20"), held(2, "25") ]
ledger "holdings-only-past", "no entries, and every holding before today", "Investment", balance: "500", holdings: [ held(-3, "10"), held(-2, "20") ]
ledger "holdings-on-depository", "holdings on a cash account mean nothing to its balance", "Depository", entries: [ opening(-2, "10"), current(0, "20") ], holdings: [ held(-1, "7"), held(1, "8") ]
ledger "sale", "a sale moves value from holdings to cash", "Investment", entries: [ opening(-2, "1000"), trade(-1, "-400.4"), current(0, "1010") ], holdings: [ held(-2, "900"), held(-1, "510.5"), held(0, "520") ]
ledger "trade-on-depository", "a trade on a cash account", "Depository", entries: [ opening(-2, "100"), trade(-1, "30"), current(0, "70") ]
ledger "trade-on-loan", "a trade on a loan", "Loan", entries: [ opening(-2, "100"), trade(-1, "30"), txn(-1, "-5"), current(0, "70") ]
ledger "trade-on-property", "a trade on a property", "Property", entries: [ opening(-2, "100"), trade(-1, "30"), current(0, "70") ]
ledger "liability-sign", "charges and payments on an other-liability account are ignored", "OtherLiability", entries: [ txn(-2, "30"), txn(-1, "-5"), current(0, "70") ]

# --- currencies ----------------------------------------------------------------------------------

EUR = [ rate(-3, "EUR", "USD", "1.2"), rate(-2, "EUR", "USD", "1.25"), rate(-1, "EUR", "USD", "1.3"), rate(0, "EUR", "USD", "1.1") ].freeze
%w[Depository CreditCard Loan Property Investment].each do |kind|
  ledger "foreign-opening-anchor-#{kind.downcase}", "opening anchor in EUR on a USD account, with a rate: #{kind}", kind, entries: [ opening(-3, "100", "EUR"), txn(-2, "10"), current(0, "80") ], holdings: kind == "Investment" ? [ held(-3, "30"), held(-2, "31") ] : [], rates: EUR
  ledger "foreign-current-anchor-#{kind.downcase}", "current anchor in EUR on a USD account, with a rate: #{kind}", kind, entries: [ opening(-3, "100"), txn(-2, "10"), current(0, "80", "EUR") ], holdings: kind == "Investment" ? [ held(-1, "30"), held(0, "31") ] : [], rates: EUR
end
ledger "foreign-opening-anchor-no-rate", "opening anchor in EUR and no rate", "Depository", entries: [ opening(-3, "100", "EUR"), txn(-2, "10"), current(0, "80") ]
ledger "foreign-opening-anchor-alone", "nothing but an opening anchor in EUR, today", "Depository", entries: [ opening(0, "100", "EUR") ], rates: EUR
ledger "foreign-opening-anchor-fraction", "opening anchor in EUR whose converted amount needs rounding", "Depository", entries: [ opening(-3, "100.0001", "EUR"), txn(-2, "0.0001", "EUR"), current(0, "80") ], rates: [ rate(-3, "EUR", "USD", "1.23455"), rate(-2, "EUR", "USD", "0.5") ]
ledger "foreign-reconciliation", "reconciliation in EUR, with a rate", "Depository", entries: [ opening(-3, "100"), recon(-2, "50", "EUR"), current(0, "80") ], rates: EUR
ledger "rate-on-own-date", "each entry at the rate of its own date", "Depository", entries: [ txn(-3, "-100", "EUR"), txn(-2, "-100", "EUR"), txn(-1, "-100", "EUR"), txn(0, "-100", "EUR"), current(0, "500") ], rates: EUR
ledger "rate-missing", "a missing rate counts as 1", "Depository", entries: [ txn(-4, "-100", "EUR"), txn(-3, "-100", "EUR"), txn(-3, "-100", "GBP"), current(0, "500") ], rates: EUR
ledger "rate-other-direction", "a rate the other way round is not used", "Depository", entries: [ txn(-1, "-100", "EUR"), current(0, "500") ], rates: [ rate(-1, "USD", "EUR", "0.8") ]
ledger "rate-neighbouring-days", "rates for the day before and after are not used", "Depository", entries: [ txn(-1, "-100", "EUR"), current(0, "500") ], rates: [ rate(-2, "EUR", "USD", "2"), rate(0, "EUR", "USD", "3") ]
ledger "rate-same-currency", "a USD to USD rate is not used", "Depository", entries: [ txn(-1, "-100"), current(0, "500") ], rates: [ rate(-1, "USD", "USD", "3") ]
ledger "lower-case-codes", "lower-case currency codes", "Depository", entries: [ txn(-1, "-100", "usd"), txn(-1, "-100", "eur"), current(0, "500") ], rates: EUR
ledger "lower-case-account", "an account whose currency is lower case", "Depository", currency: "usd", entries: [ txn(-1, "-100", "USD"), txn(-1, "-100", "EUR"), current(0, "500", "USD") ], rates: EUR
ledger "holdings-three-currencies", "holdings in three currencies on one day", "Investment", entries: [ opening(-3, "1000"), current(0, "1200") ], holdings: [ held(-1, "100"), held(-1, "100.01", "EUR"), held(-1, "100.02", "GBP"), held(0, "33.3333", "EUR"), held(-3, "50", "EUR") ], rates: EUR + [ rate(-1, "GBP", "USD", "1.33333") ]
ledger "trade-foreign", "a buy and a sale in EUR", "Investment", entries: [ opening(-3, "1000"), trade(-2, "100.01", "EUR"), trade(-1, "-50.05", "EUR"), current(0, "1200") ], holdings: [ held(-2, "125"), held(-1, "60"), held(0, "61") ], rates: EUR
ledger "yen-account", "a JPY account keeps 4 decimal places", "Depository", currency: "JPY", entries: [ txn(-1, "12.34", "USD"), current(0, "5000") ], rates: [ rate(-1, "USD", "JPY", "151.37123") ]

# --- rounding ------------------------------------------------------------------------------------

HALF = [ rate(-2, "EUR", "USD", "0.5"), rate(-1, "EUR", "USD", "0.5"), rate(0, "EUR", "USD", "0.5") ].freeze
%w[transaction trade].each do |type|
  { "up" => "0.0001", "down" => "-0.0001" }.each do |direction, unit|
    e = ->(amount) { { type:, day: -1, amount:, currency: "EUR" } }
    sign = unit.start_with?("-") ? "-" : ""
    ledger "tie-even-#{type}-#{direction}", "#{unit} EUR at 0.5: a tie after an even digit", "Investment", entries: [ e.(unit), current(0, "10") ], rates: HALF
    ledger "tie-odd-#{type}-#{direction}", "#{sign}0.0003 EUR at 0.5: a tie after an odd digit", "Investment", entries: [ e.("#{sign}0.0003"), current(0, "10") ], rates: HALF
    ledger "tie-twice-#{type}-#{direction}", "two ties: rounded one by one or as a sum", "Investment", entries: [ e.(unit), e.(unit), current(0, "10") ], rates: HALF
    ledger "below-half-#{type}-#{direction}", "three amounts just below a half", "Investment", entries: [ e.(unit), e.(unit), e.(unit), current(0, "10") ], rates: [ rate(-1, "EUR", "USD", "0.49999999") ]
  end
end
ledger "tie-holdings", "three holdings that are each a tie", "Investment", entries: [ opening(-2, "1"), current(0, "10") ], holdings: [ held(0, "0.0001", "EUR"), held(0, "0.0001", "EUR"), held(0, "0.0001", "EUR"), held(-1, "0.0005", "EUR"), held(-2, "0.0003", "EUR") ], rates: HALF
ledger "tie-valuation", "a reconciliation that converts to a tie", "Depository", entries: [ opening(-3, "1"), recon(-1, "100.0001", "EUR"), current(0, "10") ], rates: HALF
ledger "more-than-4-places", "amounts given with more than 4 decimal places", "Depository", balance: "7.00005", entries: [ opening(-3, "100.00005"), txn(-2, "-0.00005"), txn(-2, "0.00015"), txn(-1, "0.00004999"), txn(-1, "-0.00025") ]
ledger "more-than-4-places-anchor", "a current anchor and holdings with more than 4 decimal places", "Investment", entries: [ current(0, "100.00025"), txn(-1, "1.00005", "EUR") ], holdings: [ held(0, "10.00005"), held(-1, "10.00015") ], rates: HALF
ledger "cached-more-than-4-places", "a cached balance with more than 4 decimal places", "CreditCard", balance: "7.00025"
ledger "rounds-twice", "an amount rounded on storage and again after conversion", "Depository", entries: [ txn(-1, "0.00014999", "EUR"), txn(-1, "-1.00005", "EUR"), current(0, "10") ], rates: HALF
ledger "long-rate", "rates with many decimal places", "Depository", entries: [ txn(-2, "1234567.8912", "EUR"), txn(-1, "-98765.4321", "EUR"), current(0, "10") ], rates: [ rate(-2, "EUR", "USD", "1.234567890123456789"), rate(-1, "EUR", "USD", "0.000012345678901234") ]
ledger "long-product-tie", "a product of 32 digits that is an exact tie", "Depository", entries: [ txn(-1, "10000000000.0001", "EUR"), current(0, "10") ], rates: [ rate(-1, "EUR", "USD", "1.0000000000000005") ]
ledger "wide-product", "a product with more digits than a 96-bit decimal holds", "Depository", entries: [ txn(-1, "123456789012.3457", "EUR"), txn(-1, "-123456789012.3456", "EUR"), current(0, "10") ], rates: [ rate(-1, "EUR", "USD", "1.234567890123456789012345") ]
ledger "tiny-rate", "a rate that takes an amount to zero", "Depository", entries: [ txn(-1, "-1", "EUR"), txn(-1, "1", "EUR"), current(0, "10") ], rates: [ rate(-1, "EUR", "USD", "0.00004") ]
ledger "large-amounts", "amounts near the top of decimal(19,4)", "Depository", entries: [ opening(-2, "400000000000000.0001"), txn(-1, "-99999999999999.9999"), current(0, "499999999999999.9999") ]

# --- outside what the port accepts ---------------------------------------------------------------

ledger "zero-rate", "a rate of zero", "Depository", entries: [ txn(-1, "-100", "EUR"), current(0, "500") ], rates: [ rate(-1, "EUR", "USD", "0") ]
ledger "negative-rate", "a rate below zero", "Depository", entries: [ txn(-1, "-100", "EUR"), current(0, "500") ], rates: [ rate(-1, "EUR", "USD", "-2") ]
ledger "unknown-currency", "an entry in a currency that config/currencies.yml doesn't list", "Depository", entries: [ txn(-1, "-100", "ZZZ"), current(0, "500") ]

# --- random ledgers ------------------------------------------------------------------------------

RANDOM = Random.new(20260615)
def pick(list) = list[RANDOM.rand(list.size)]
def random_amount(negative: true)
  units = case RANDOM.rand(6)
  when 0 then 0
  when 1 then RANDOM.rand(1..9)
  when 2, 3 then RANDOM.rand(1..99_999)
  else RANDOM.rand(1..99_999_999)
  end
  text = format("%d.%04d", units / 10_000, units % 10_000)
  negative && RANDOM.rand(2).zero? && units.positive? ? "-#{text}" : text
end

(1..81).each do |n|
  days = (-6..2).to_a.shuffle(random: RANDOM)
  code = -> { pick([ nil, nil, "EUR", "GBP", "JPY" ]) }
  entries = []
  # One valuation per date, as the Entry model requires.
  entries << opening(days.pop, random_amount, code.()) if RANDOM.rand(3) > 0
  entries << current(days.pop, random_amount, code.()) if RANDOM.rand(3) > 0
  RANDOM.rand(0..2).times { entries << recon(days.pop, random_amount, code.()) }
  RANDOM.rand(0..7).times { entries << send(pick(%i[txn txn trade]), RANDOM.rand(-6..2), random_amount, code.()) }
  holdings = RANDOM.rand(0..6).times.map { held(RANDOM.rand(-7..2), random_amount(negative: false), code.()) }
  rates = %w[EUR GBP JPY].product((-7..2).to_a).filter_map do |from, day|
    rate(day, from, "USD", pick(%w[0.5 1.5 1.2345 0.00675 1.333333333333 0.65 151.05])) if RANDOM.rand(4) > 0
  end
  # Only the rates the ledger can use.
  used = (entries + holdings).map { |i| [ i[:currency], i[:day] ] }
  rates.select! { |r| used.include?([ r[:from], r[:day] ]) }
  ledger format("random-%03d", n), "random ledger #{n}", KINDS[n % KINDS.size], balance: random_amount,
    entries: entries.shuffle(random: RANDOM), holdings:, rates:
end

# --- running them --------------------------------------------------------------------------------

def create_account(family, l)
  account = family.accounts.create!(name: l[:id], accountable: l[:type].constantize.new, balance: l[:balance], cash_balance: 0, currency: l[:currency])
  l[:rates].each { |r| ExchangeRate.create!(date: TODAY + r[:day], from_currency: r[:from], to_currency: r[:to], rate: r[:rate]) }
  l[:entries].each_with_index do |e, i|
    currency = e[:currency] || l[:currency]
    # `valuations.opening_anchor.first` orders by the valuation's id, a random UUID. Ids that
    # rise in listing order make "the first one listed" and "the first one Rails finds" the same.
    entryable = case e[:type]
    when "transaction" then Transaction.new
    when "trade" then Trade.new(security: security("T"), qty: e[:amount].start_with?("-") ? -1 : 1, price: e[:amount].delete_prefix("-"), currency:)
    else Valuation.new(id: format("00000000-0000-4000-8000-%012d", i + 1), kind: e[:type])
    end
    account.entries.create!(name: e[:type], date: TODAY + e[:day], amount: e[:amount], currency:, entryable:)
  end
  l[:holdings].each_with_index do |h, i|
    Holding.create!(account:, security: security("H#{i}"), date: TODAY + h[:day], qty: 1, price: h[:amount], amount: h[:amount], currency: h[:currency] || l[:currency])
  end
  Account.find(account.id)
end

def security(ticker) = Security.find_or_create_by!(ticker:) { |s| s.name = ticker }

def expected_rows(calculator, account)
  calculator.new(account).calculate.map do |row|
    stored = row.dup.tap(&:save!).reload
    unless (F::AMOUNTS - F::GENERATED).all? { |c| stored[c] == row[c] } && row.currency == account.currency
      raise "#{account.name}: a stored row differs from the calculated one on #{row.date}"
    end
    { "date_offset" => (row.date - TODAY).to_i }.merge(F::AMOUNTS.to_h { |c| [ c, F.decimal(stored[c]) ] })
  end
end

def fixture_case(l, prefix, calculator)
  result = nil
  ActiveRecord::Base.transaction(requires_new: true) do
    account = create_account(FAMILY.first, l)
    outcome = begin
      # A savepoint, so that a failed statement doesn't end the outer transaction.
      ActiveRecord::Base.transaction(requires_new: true) { { "expected" => expected_rows(calculator, account) } }
    rescue Money::Currency::UnknownCurrencyError => e
      { "expected_error" => { "class" => e.class.name, "message" => e.message } }
    end
    result = {
      "id" => "#{prefix}-#{l[:id]}",
      "name" => l[:name],
      "source" => "oracle: #{calculator.name} on Rails #{Rails.version}, Ruby #{RUBY_VERSION}",
      "account" => F.account(account, cached_balance: l[:balance], cached_cash: 0),
      "entries" => l[:entries].map { |e|
        amount = given(e[:amount])
        fields = case e[:type]
        when "transaction" then { "amount" => amount }
        when "trade" then { "qty" => e[:amount].start_with?("-") ? "-1.0000" : "1.0000", "price" => amount.delete_prefix("-"), "amount" => amount }
        else { "balance" => amount }
        end
        { "type" => e[:type], "date_offset" => e[:day] }.merge(fields, "currency" => e[:currency] || l[:currency])
      },
      "holdings" => l[:holdings].map { |h| { "date_offset" => h[:day], "amount" => given(h[:amount]), "currency" => h[:currency] || l[:currency] } },
      "security_prices" => [],
      "exchange_rates" => l[:rates].map { |r| { "date_offset" => r[:day], "from" => r[:from], "to" => r[:to], "rate" => given(r[:rate]) } },
      "assert_dates" => "exact_set"
    }.merge(outcome)
    raise ActiveRecord::Rollback
  end
  result
end

# Inputs are written as they were given to Rails, before any rounding to a column's scale.
def given(text) = F.decimal(text)

FAMILY = []
include ActiveSupport::Testing::TimeHelpers
before = [ Family, Account, Entry, Valuation, Holding, Security, ExchangeRate, Balance ].to_h { |m| [ m, m.count ] }
travel_to TODAY.in_time_zone.noon do
  ActiveRecord::Base.transaction do
    # The Rails suite leaves its fixtures committed; start without their rates.
    ExchangeRate.delete_all
    FAMILY << Family.create!(name: "oracle", currency: "USD")
    { "rev-oracle" => [ Balance::ReverseCalculator, "balance_reverse_oracle.json" ],
      "fwd-oracle" => [ Balance::ForwardCalculator, "balance_forward_oracle.json" ] }.each do |prefix, (calculator, file)|
      cases = LEDGERS.map { |l| fixture_case(l, prefix, calculator) }
      F.write(File.join(F::FIXTURES, file), {
        "schema_version" => 1,
        "target" => "#{calculator.name}#calculate",
        "layer" => "oracle",
        "generated_by" => "blood-trial/tools/oracle/balance_oracle.rb",
        "conventions" => F::CONVENTIONS.merge(
          "expected" => "Every amount column of every row. start_balance and the end_* fields were computed by Postgres when the row was saved.",
          "inputs" => "As given to Rails, which rounds amounts to 4 places when it stores them.",
          "valuation order" => "Valuation ids rise in listing order, so the first anchor listed is the one Rails finds first.",
          "expected_error" => "In place of 'expected': the calculator raised."
        ),
        "cases" => cases
      })
      puts "#{cases.size} cases, #{cases.sum { |c| (c["expected"] || []).size }} rows, #{cases.count { |c| c["expected_error"] }} errors"
    end
    raise ActiveRecord::Rollback
  end
end
after = before.keys.to_h { |m| [ m, m.count ] }
abort "the database changed: #{before} -> #{after}" unless before == after
puts "database unchanged"
