# Reference data for the Blood `transfer` package, produced by running the real Rails code.
#
#   bin/dx oracle test/models/transfer_test.rb        # once, to load the schema
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/transfer.rb
#
# Writes blood-trial/fixtures/transfer_oracle.json. First replays the inputs of
# blood-trial/fixtures/transfer.json (transcribed from the Ruby tests) and stops if Rails
# disagrees with an expected value there. Every case runs in a transaction that is rolled back,
# so the database is left as it was found.
#
# The only change to the Rails code is a tie-break: `ORDER BY date_diff` leaves the order of
# equally close pairs to the query plan, so TieOrder appends a second sort key when asked.

require "json"

module TieOrder
  mattr_accessor :sql

  def transfer_match_candidates
    TieOrder.sql ? super.order(Arel.sql(TieOrder.sql)) : super
  end
end
Family.prepend(TieOrder)

class TransferOracle
  FIXTURES = Rails.root.join("blood-trial/fixtures")
  TODAY = Date.new(2025, 6, 15)

  # Input order: the inflow's position, then the outflow's. This is the order the port defines.
  PINNED = "inflow_candidates.created_at ASC, outflow_candidates.created_at ASC".freeze
  OTHER_ORDERS = [
    "inflow_candidates.created_at ASC, outflow_candidates.created_at DESC",
    "inflow_candidates.created_at DESC, outflow_candidates.created_at ASC",
    "inflow_candidates.created_at DESC, outflow_candidates.created_at DESC",
    "outflow_candidates.created_at ASC, inflow_candidates.created_at ASC",
    "outflow_candidates.created_at DESC, inflow_candidates.created_at DESC"
  ].freeze

  def evaluate(op, input)
    result = nil
    rolled_back do
      ExchangeRate.delete_all # the test database may hold rows from fixtures/exchange_rates.yml
      load_world(input)
      result = send("op_#{op}", input)
    end
    result
  end

  private
    def rolled_back
      ActiveRecord::Base.transaction(requires_new: true) do
        yield
        raise ActiveRecord::Rollback
      end
    end

    def load_world(input)
      @families = Hash.new { |h, k| h[k] = Family.create!(name: k) }
      @accounts = {}
      @transactions = {}
      Array(input["accounts"]).each do |a|
        @accounts[a["id"]] = @families[a["family"]].accounts.create!(
          name: a["name"], balance: 0, currency: a["currency"], status: a["status"],
          accountable: a["type"].constantize.new
        )
      end
      Array(input["transactions"]).each_with_index do |t, i|
        transaction = Transaction.new(kind: t["kind"])
        if t["account"]
          Entry.create!(account: @accounts.fetch(t["account"]), name: t["id"], date: TODAY + t["date_offset"],
                        amount: BigDecimal(t["amount"]), currency: t["currency"],
                        created_at: Time.utc(2025, 1, 1) + i, entryable: transaction)
        else
          transaction.save!
        end
        @transactions[t["id"]] = transaction
      end
      @names = @transactions.to_h { |name, t| [ t.id, name ] }
      # insert!, because a ledger may already hold pairs the validations would refuse today.
      Array(input["transfers"]).each do |t|
        Transfer.insert!({ inflow_transaction_id: id(t["inflow"]), outflow_transaction_id: id(t["outflow"]), status: t["status"] })
      end
      Array(input["rejected"]).each do |t|
        RejectedTransfer.insert!({ inflow_transaction_id: id(t["inflow"]), outflow_transaction_id: id(t["outflow"]) })
      end
      Array(input["rates"]).each do |r|
        ExchangeRate.create!(from_currency: r["from"], to_currency: r["to"], date: TODAY + r["date_offset"], rate: BigDecimal(r["rate"]))
      end
      @preexisting = Transfer.pluck(:id)
    end

    def id(name) = @transactions.fetch(name).id

    def pair(record)
      { "inflow" => @names.fetch(record.inflow_transaction_id), "outflow" => @names.fetch(record.outflow_transaction_id) }
    end

    def decimal(number) = BigDecimal(number.to_s).to_s("F")

    def with_ties(sql)
      TieOrder.sql = sql
      yield
    ensure
      TieOrder.sql = nil
    end

    # Runs the real auto_match_transfers! and returns the transfers it created, in order.
    def matches_of(family)
      before = Transfer.pluck(:id)
      family.auto_match_transfers!
      Transfer.where.not(id: before).order(:created_at).map do |t|
        pair(t).merge(
          "status" => t.status,
          "inflow_kind" => t.inflow_transaction.reload.kind,
          "outflow_kind" => t.outflow_transaction.reload.kind
        )
      end
    end

    def op_auto_match(input)
      family = @families[input["family"]]
      candidates = with_ties(PINNED) do
        family.transfer_match_candidates.select("rejected_transfers.id AS rejected_id").map do |c|
          pair(c).merge("days_apart" => c.date_diff, "rejected" => c.rejected_id.present?)
        end
      end
      unpinned = family.transfer_match_candidates.map { |c| [ c.date_diff, pair(c) ] }
      raise "a tie-break changed the candidates" unless unpinned.map(&:last).to_set == candidates.map { |c| c.slice("inflow", "outflow") }.to_set
      raise "candidates out of order" unless unpinned.map(&:first).each_cons(2).all? { |a, b| a <= b }

      own = input["transactions"].select { |t| t["account"] && @accounts[t["account"]].family == family }
      by_transaction = with_ties(PINNED) do
        own.to_h { |t| [ t["id"], Transaction.find(id(t["id"])).transfer_match_candidates.map { |c| pair(c) } ] }
      end

      outcomes = OTHER_ORDERS.map do |sql|
        found = nil
        rolled_back { found = with_ties(sql) { matches_of(family) } }
        found
      end
      rolled_back { outcomes << matches_of(family) } # whatever the query plan gives

      matches = with_ties(PINNED) { matches_of(family) }
      as_set = ->(found) { found.map { |m| m.slice("inflow", "outflow") }.to_set }
      again = with_ties(PINNED) { matches_of(family) }
      {
        "candidates" => candidates,
        "candidates_of" => by_transaction,
        "matches" => matches,
        "match_count" => matches.size,
        "rerun_matches" => again,
        "kinds" => @transactions.to_h { |name, t| [ name, t.reload.kind ] },
        "ties_change_pairs" => outcomes.first(5).any? { |o| as_set.(o) != as_set.(matches) },
        "ties_change_count" => outcomes.first(5).any? { |o| o.size != matches.size }
      }
    end

    def op_validate(input)
      transfer = Transfer.new(
        inflow_transaction: input["inflow"] && Transaction.find(id(input["inflow"])),
        outflow_transaction: input["outflow"] && Transaction.find(id(input["outflow"]))
      )
      transfer.valid?
      { "valid" => transfer.errors.empty?, "messages" => transfer.errors.full_messages, "first_message" => transfer.errors.full_messages.first }
    end

    def op_create(input)
      raise "a rate provider is configured" if ExchangeRate.provider
      account_id = ->(name) { @accounts[name]&.id || SecureRandom.uuid }
      transfer = begin
        Transfer::Creator.new(
          family: @families[input["family"]],
          source_account_id: account_id.(input["source"]),
          destination_account_id: account_id.(input["destination"]),
          date: TODAY + input["date_offset"],
          amount: BigDecimal(input["amount"])
        ).create
      rescue ActiveRecord::RecordNotFound, ActiveRecord::RangeError, Money::Currency::UnknownCurrencyError => e
        return { "error" => e.class.name }
      end
      return { "error" => "invalid", "messages" => transfer.errors.full_messages } unless transfer.persisted?

      side = lambda do |transaction|
        entry = transaction.reload.entry
        { "account" => @accounts.key(entry.account), "date_offset" => (entry.date - TODAY).to_i, "amount" => decimal(entry.amount),
          "currency" => entry.currency, "name" => entry.name, "kind" => transaction.kind }
      end
      describe(transfer).merge("status" => transfer.status, "outflow" => side.(transfer.outflow_transaction), "inflow" => side.(transfer.inflow_transaction))
    end

    def describe(transfer)
      { "transfer_type" => transfer.transfer_type, "name" => transfer.name, "payment" => transfer.payment?,
        "categorizable" => transfer.categorizable?, "amount_abs" => decimal(transfer.amount_abs.amount),
        "date_offset" => (transfer.date - TODAY).to_i }
    end

    # What the transfer in input["inflow"]/["outflow"] says about itself.
    def op_describe(input) = describe(find_transfer(input))

    def op_kind(input) = { "kind" => Transfer.kind_for_account(@accounts.fetch(input["account"])) }

    def find_transfer(input)
      Transfer.find_by!(inflow_transaction_id: id(input["inflow"]), outflow_transaction_id: id(input["outflow"]))
    end

    def op_reject(input)
      find_transfer(input).reject!
      state
    end

    def op_destroy(input)
      find_transfer(input).destroy!
      state
    end

    def op_confirm(input)
      find_transfer(input).confirm!
      state
    rescue ActiveRecord::RecordInvalid => e
      state.merge("error" => "invalid", "messages" => e.record.errors.full_messages)
    end

    # What `entry.destroy` does (the Ruby test's way of deleting a transaction). The savepoint is
    # what a failed DELETE leaves in place, so the state after an error is the real one.
    def op_delete_transaction(input)
      ActiveRecord::Base.transaction(requires_new: true) { Transaction.find(id(input["transaction"])).entry.destroy }
      state
    rescue ActiveRecord::InvalidForeignKey => e
      state.merge("error" => e.class.name)
    end

    def state
      kept = @transactions.select { |_, t| Transaction.exists?(t.id) }
      by_input = ->(rows) { rows.sort_by { |r| [ r["inflow"], r["outflow"] ] } }
      {
        "transaction_count" => kept.size,
        "kinds" => kept.to_h { |name, t| [ name, Transaction.find(t.id).kind ] },
        "transfers" => by_input.(Transfer.where(inflow_transaction_id: kept.values.map(&:id)).map { |t| pair(t).merge("status" => t.status) }),
        "rejected" => by_input.(RejectedTransfer.where(inflow_transaction_id: kept.values.map(&:id)).map { |t| pair(t) })
      }
    end
end

# --- inputs --------------------------------------------------------------------

class TransferCases
  TYPES = %w[Depository Investment Crypto Property Vehicle OtherAsset CreditCard Loan OtherLiability].freeze

  attr_reader :cases

  def initialize
    @cases = []
    money_rules
    same_currency
    conversion
    scope
    matched_and_rejected
    ordering
    kinds
    validations
    creations
    descriptions
    lifecycle
    random_ledgers
    stored_scales
    near_bounds
    calendar
    two_families
    more_ties
    more_validations
    more_creations
    more_changes
    fractional_ledgers
  end

  private
    def add(op, name, input)
      n = @cases.count { |c| c["op"] == op } + 1
      @cases << { "id" => "#{op.tr("_", "-")}-#{n.to_s.rjust(3, "0")}", "name" => name,
                  "source" => "blood-trial/tools/oracle/transfer.rb (#{caller_locations.find { |l| l.label !~ /add|find|valid$|match$|fx|creation$/ }.label.split("#").last})",
                  "op" => op, "input" => input }
    end

    def account(id, type = "Depository", family: "home", currency: "USD", status: "active", name: "Account #{id}")
      { "id" => id, "family" => family, "type" => type, "currency" => currency, "status" => status, "name" => name }
    end

    def txn(id, account, day, amount, currency = "USD", kind: "standard")
      { "id" => id, "account" => account, "date_offset" => day, "amount" => amount, "currency" => currency, "kind" => kind }
    end

    def link(inflow, outflow, status = "confirmed") = { "inflow" => inflow, "outflow" => outflow, "status" => status }
    def no(inflow, outflow) = { "inflow" => inflow, "outflow" => outflow }
    def rate(from, to, day, rate) = { "from" => from, "to" => to, "date_offset" => day, "rate" => rate }
    def two = [ account("a"), account("b", "CreditCard") ]

    def match(name, transactions, accounts: two, transfers: [], rejected: [], rates: [])
      add("auto_match", name, { "family" => "home", "accounts" => accounts, "transactions" => transactions,
                                "transfers" => transfers, "rejected" => rejected, "rates" => rates })
    end

    def money_rules
      match("empty family", [], accounts: [ account("a") ])
      match("one transaction", [ txn("o", "a", 0, "5") ])
      match("two outflows", [ txn("o", "a", 0, "5"), txn("p", "b", 0, "5") ])
      match("two inflows", [ txn("i", "a", 0, "-5"), txn("j", "b", 0, "-5") ])
      match("two zero amounts", [ txn("i", "a", 0, "0"), txn("j", "b", 0, "0") ])
      match("opposite amounts in one account", [ txn("o", "a", 0, "5"), txn("i", "a", 0, "-5") ])
    end

    def same_currency
      match("fractional amounts", [ txn("o", "a", 0, "12.3456"), txn("i", "b", 0, "-12.3456") ])
      match("one ten-thousandth apart", [ txn("o", "a", 0, "12.3456"), txn("i", "b", 0, "-12.3457") ])
      match("equal at different scales", [ txn("o", "a", 0, "12.5"), txn("i", "b", 0, "-12.5000") ])
      match("largest amount a column holds", [ txn("o", "a", 0, "999999999999999.9999"), txn("i", "b", 0, "-999999999999999.9999") ])
      match("within 5% is not enough in one currency", [ txn("o", "a", 0, "100"), txn("i", "b", 0, "-101") ])
      match("currency codes compare with letter case", [ txn("o", "a", 0, "5", "USD"), txn("i", "b", 0, "-5", "usd") ])
      (-5..5).each { |gap| match("inflow #{gap} days after the outflow", [ txn("o", "a", 0, "5"), txn("i", "b", gap, "-5") ]) }
    end

    def fx(name, out, inn, rate_text, out_day: 0, in_day: 0, rates: nil)
      match(name, [ txn("o", "a", out_day, out, "USD"), txn("i", "b", in_day, inn, "CAD") ],
            rates: rates || [ rate("USD", "CAD", out_day, rate_text) ])
    end

    def conversion
      fx("exact conversion", "500", "-700", "1.4")
      fx("ratio 1.05 exactly", "100", "-105", "1")
      fx("ratio just over 1.05", "100", "-105.0001", "1")
      fx("ratio 0.95 exactly", "100", "-95", "1")
      fx("ratio just under 0.95", "100", "-94.9999", "1")
      fx("fractional rate at the upper bound", "300", "-430.6365", "1.3671")
      fx("fractional rate past the upper bound", "300", "-430.6366", "1.3671")
      fx("fractional rate at the lower bound", "300", "-389.6235", "1.3671")
      fx("fractional rate past the lower bound", "300", "-389.6234", "1.3671")
      fx("smallest amounts", "0.0001", "-0.0001", "1")
      fx("smallest outflow, twice the inflow", "0.0001", "-0.0002", "1")
      fx("yen-sized rate", "19.99", "-3012.4931", "150.7")
      fx("rate far below one", "3012.4931", "-19.99", "0.006635700066357")
      fx("zero rate", "100", "-100", "0")
      fx("negative rate matches by size", "100", "-140", "-1.4")
      fx("no rate at all", "100", "-100", nil, rates: [])
      fx("rate only in the other direction", "100", "-140", nil, rates: [ rate("CAD", "USD", 0, "0.714286") ])
      fx("rate dated the inflow's day only", "100", "-140", nil, in_day: 1, rates: [ rate("USD", "CAD", 1, "1.4") ])
      fx("rate of the outflow's day wins over the inflow's", "100", "-140", nil, in_day: 1,
         rates: [ rate("USD", "CAD", 0, "1.4"), rate("USD", "CAD", 1, "9") ])
      fx("rate for another pair", "100", "-140", nil, rates: [ rate("USD", "EUR", 0, "1.4") ])
      fx("rate codes compare with letter case", "100", "-140", nil, rates: [ rate("usd", "cad", 0, "1.4") ])
      fx("converted, four days apart", "100", "-140", "1.4", in_day: 4)
      fx("converted, five days apart", "100", "-140", "1.4", in_day: 5)
      # Postgres divides to 16 or more decimal places and rounds before it compares.
      fx("over 1.05 by less than the division keeps (16 places)", "100000000000000.0001", "-105000000000000.0002", "1")
      fx("over 1.05 by a trace the division keeps (20 places)", "1900000000000.0019", "-1995000000000.0020", "1")
      fx("over 1.05 by just under half of the 16th place", "20000000000000", "-21000000000000.0009", "1")
      fx("over 1.05 by exactly half of the 16th place", "20000000000000", "-21000000000000.0010", "1")
      # Below one, the leading base-10000 digits always give 20 places.
      fx("under 0.95 by less than 16 places keep", "200000000000000.0003", "-190000000000000.0002", "1")
      fx("under 0.95 by less than 20 places keep", "999999999999999.9707", "-921499999999999.9730", "0.97")
      fx("under 0.95 by a trace the division keeps (20 places)", "1900000000000.0019", "-1805000000000.0018", "1")
      fx("over 1.05 across a power of 10000", "9999.9999", "-10500.0000", "1")
      fx("over 1.05 by a trace, quotient crosses a power of 10000", "999900000000000.0001", "-949905000000000.0000", "1")
      fx("a rate with 18 places keeps 22 places of quotient", "100", "-105", "0.999999999999999999")
      fx("a rate with 28 significant digits", "999999999999999.9999", "-999999999999999.9999", "0.9999999999999999999999999999")
      fx("a rate with 28 significant digits at the bound", "100000000000000", "-105000000000000", "1.000000000000000000000000001")
      fx("both amounts at the column limit, ratio 1.05", "952380952380952.3809", "-999999999999999.9999", "1")
      fx("both amounts at the column limit, ratio over 1.05", "952380952380952.3808", "-999999999999999.9999", "1")
      match("a converted pair and an exact pair compete for the outflow",
            [ txn("o", "a", 0, "500"), txn("cad", "b", 1, "-700", "CAD"), txn("usd", "b", 0, "-500") ],
            rates: [ rate("USD", "CAD", 0, "1.4") ])
      match("three currencies", [ txn("o", "a", 0, "100", "USD"), txn("p", "b", 1, "100", "EUR"), txn("q", "c", 2, "100", "GBP"),
                                  txn("i", "a", 0, "-110", "USD"), txn("j", "b", 1, "-80", "GBP"), txn("k", "c", 2, "-120", "EUR") ],
            accounts: [ account("a"), account("b"), account("c") ],
            rates: [ rate("USD", "GBP", 0, "0.8"), rate("EUR", "USD", 1, "1.1"), rate("GBP", "EUR", 2, "1.18"), rate("USD", "EUR", 0, "0.9") ])
    end

    def scope
      statuses = %w[active draft disabled pending_deletion]
      statuses.product(statuses).each do |out, inn|
        match("source #{out}, destination #{inn}", [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-5") ],
              accounts: [ account("a", status: out), account("b", status: inn) ])
      end
      match("inflow in another family", [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-5") ], accounts: [ account("a"), account("b", family: "other") ])
      match("both in another family", [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-5") ],
            accounts: [ account("a", family: "other"), account("b", family: "other"), account("c") ])
      match("account and entry currencies may differ", [ txn("o", "a", 0, "5", "EUR"), txn("i", "b", 0, "-5", "EUR") ])
      %w[standard funds_movement cc_payment loan_payment one_time].each do |kind|
        match("transactions already of kind #{kind}", [ txn("o", "a", 0, "5", kind: kind), txn("i", "b", 0, "-5", kind: kind) ])
      end
    end

    def matched_and_rejected
      base = [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-5"), txn("p", "a", 1, "5"), txn("j", "b", 1, "-5") ]
      match("one pair already matched", base, transfers: [ link("i", "o") ])
      match("a pending transfer counts as matched", base, transfers: [ link("i", "o", "pending") ])
      match("crossed pair already matched", base, transfers: [ link("j", "o") ])
      match("everything matched", base, transfers: [ link("i", "o"), link("j", "p") ])
      match("matched the wrong way round does not count", base, transfers: [ link("o", "i") ])
      match("closest pair rejected", base, rejected: [ no("i", "o") ])
      match("both closest pairs rejected", base, rejected: [ no("i", "o"), no("j", "p") ])
      match("every pair rejected", base, rejected: [ no("i", "o"), no("j", "p"), no("i", "p"), no("j", "o") ])
      match("rejected the wrong way round does not count", base, rejected: [ no("o", "i") ])
      match("matched and rejected", base, transfers: [ link("i", "o") ], rejected: [ no("j", "p") ])
    end

    def ordering
      match("closest first, though it strands a farther pair",
            [ txn("o", "a", 0, "5"), txn("p", "a", 3, "5"), txn("i", "b", 2, "-5"), txn("j", "b", 5, "-5") ])
      match("closest first leaves two unmatched",
            [ txn("o", "a", 0, "5"), txn("i", "b", 3, "-5"), txn("p", "a", 4, "5"), txn("j", "b", 8, "-5") ])
      match("tie: two inflows for one outflow", [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-5"), txn("j", "b", 0, "-5") ])
      match("tie: two outflows for one inflow", [ txn("o", "a", 0, "5"), txn("p", "a", 0, "5"), txn("i", "b", 0, "-5") ])
      match("tie: a day before and a day after", [ txn("o", "a", 0, "5"), txn("i", "b", 1, "-5"), txn("j", "b", -1, "-5") ])
      match("tie that changes how many transfers are made",
            [ txn("o", "a", 0, "100"), txn("p", "a", 0, "103"), txn("i", "b", 0, "-101", "CAD"), txn("j", "b", 0, "-96", "CAD") ],
            rates: [ rate("USD", "CAD", 0, "1") ])
      match("tie among three of each", %w[o p q].map { |t| txn(t, "a", 0, "5") } + %w[i j k].map { |t| txn(t, "b", 0, "-5") })
      three = [ account("a"), account("b"), account("c", "Loan") ]
      match("three accounts moving the same amount", [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-5"), txn("p", "b", 0, "5"), txn("j", "c", 0, "-5") ], accounts: three)
      match("round trip", [ txn("o", "a", 0, "5"), txn("i", "b", 1, "-5"), txn("p", "b", 2, "5"), txn("j", "a", 3, "-5") ], accounts: three)
    end

    def kinds
      TYPES.each { |type| add("kind", type, { "accounts" => [ account("a", type) ], "account" => "a" }) }
      TYPES.product(%w[Depository CreditCard Loan]).each do |to, from|
        match("from #{from} to #{to}", [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-5") ], accounts: [ account("a", from), account("b", to) ])
      end
    end

    def valid(name, inflow, outflow, transactions, accounts: two, transfers: [], rejected: [])
      add("validate", name, { "accounts" => accounts, "transactions" => transactions, "transfers" => transfers, "rejected" => rejected, "inflow" => inflow, "outflow" => outflow })
    end

    def validations
      ok = [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-5") ]
      valid("valid", "i", "o", ok)
      valid("no inflow", nil, "o", ok)
      valid("no outflow", "i", nil, ok)
      valid("neither", nil, nil, ok)
      bare = { "id" => "bare", "account" => nil, "kind" => "standard" }
      valid("inflow without an entry", "bare", "o", ok + [ bare ])
      valid("outflow without an entry", "i", "bare", ok + [ bare ])
      valid("no inflow, taken outflow", nil, "o", ok, transfers: [ link("i", "o") ])
      valid("same transaction twice", "o", "o", ok)
      valid("signs reversed, one currency", "o", "i", ok)
      valid("both zero, one currency", "i", "o", [ txn("o", "a", 0, "0"), txn("i", "b", 0, "0") ])
      valid("one ten-thousandth apart", "i", "o", [ txn("o", "a", 0, "5.0001"), txn("i", "b", 0, "-5") ])
      valid("two currencies, any amounts", "i", "o", [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-99999", "CAD") ])
      valid("two currencies, signs reversed", "i", "o", [ txn("o", "a", 0, "-5"), txn("i", "b", 0, "5", "CAD") ])
      valid("two currencies, zero inflow", "i", "o", [ txn("o", "a", 0, "5"), txn("i", "b", 0, "0", "CAD") ])
      valid("two currencies, zero outflow", "i", "o", [ txn("o", "a", 0, "0"), txn("i", "b", 0, "-5", "CAD") ])
      valid("currency codes compare with letter case", "i", "o", [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-6", "usd") ])
      (3..5).each { |gap| [ gap, -gap ].each { |g| valid("#{g} days apart", "i", "o", [ txn("o", "a", 0, "5"), txn("i", "b", g, "-5") ]) } }
      valid("inflow taken", "i", "o", ok + [ txn("p", "a", 0, "5") ], transfers: [ link("i", "p") ])
      valid("outflow taken", "i", "o", ok + [ txn("j", "b", 0, "-5") ], transfers: [ link("j", "o") ])
      valid("both taken by one transfer", "i", "o", ok, transfers: [ link("i", "o", "pending") ])
      valid("taken in the other role does not count", "i", "o", ok, transfers: [ link("o", "i") ])
      valid("rejected pairs are still valid", "i", "o", ok, rejected: [ no("i", "o") ])
      valid("disabled accounts are still valid", "i", "o", ok, accounts: [ account("a", status: "disabled"), account("b", status: "pending_deletion") ])
      valid("two families", "i", "o", ok, accounts: [ account("a"), account("b", family: "other") ])
      valid("everything wrong at once", "i", "o", [ txn("o", "a", 0, "5"), txn("i", "b", 9, "-6") ],
            accounts: [ account("a"), account("b", family: "other") ], transfers: [ link("i", "o") ])
      valid("one account, wrong amount, too far", "i", "o", [ txn("o", "a", 0, "5"), txn("i", "a", 9, "-6") ])
    end

    def creation(name, from, to, amount, rates: [], family: "home", source: "a", destination: "b", day: 0)
      add("create", name, { "family" => family, "accounts" => [ from, to ], "rates" => rates, "source" => source,
                            "destination" => destination, "date_offset" => day, "amount" => amount })
    end

    def creations
      TYPES.each { |type| creation("to #{type}", account("a", name: "Checking"), account("b", type, name: "Target"), "100") }
      usd = account("a")
      cad = account("b", currency: "CAD")
      creation("from a liability", account("a", "CreditCard"), account("b"), "100")
      creation("negative amount", usd, account("b"), "-100")
      creation("fractional amount", usd, account("b"), "12.3456")
      creation("fifth decimal place rounds half up", usd, account("b"), "0.00005")
      creation("fifth decimal place rounds down", usd, account("b"), "0.00004")
      creation("zero amount", usd, account("b"), "0")
      creation("to itself", usd, account("b"), "100", destination: "a")
      creation("converted", usd, cad, "100", rates: [ rate("USD", "CAD", 0, "1.4") ])
      creation("converted on a tie", usd, cad, "0.5", rates: [ rate("USD", "CAD", 0, "0.0001") ])
      creation("converted below a tie", usd, cad, "0.4999", rates: [ rate("USD", "CAD", 0, "0.0001") ])
      creation("the amount is converted before it is rounded", usd, cad, "0.00005", rates: [ rate("USD", "CAD", 0, "100") ])
      creation("converts to nothing", usd, cad, "0.0001", rates: [ rate("USD", "CAD", 0, "0.1") ])
      creation("a long rate", usd, cad, "987654321.1234", rates: [ rate("USD", "CAD", 0, "1.2345678901234567") ])
      creation("no rate counts as 1", usd, cad, "100")
      creation("rate of another day is not used", usd, cad, "100", rates: [ rate("USD", "CAD", 1, "1.4") ])
      creation("rate in the other direction is not used", usd, cad, "100", rates: [ rate("CAD", "USD", 0, "0.7") ])
      creation("zero rate", usd, cad, "100", rates: [ rate("USD", "CAD", 0, "0") ])
      creation("zero amount between currencies", usd, cad, "0")
      creation("another date", usd, cad, "100", rates: [ rate("USD", "CAD", -40, "1.5") ], day: -40)
      creation("disabled accounts are allowed", account("a", status: "disabled"), account("b", status: "pending_deletion"), "100")
      creation("negative rate", usd, cad, "100", rates: [ rate("USD", "CAD", 0, "-1.4") ])
      creation("currency codes fold letter case", account("a", currency: "usd"), account("b", currency: "USD"), "100")
      creation("one currency in two letter cases needs no rate", account("a", currency: "usd"), account("b"), "100", rates: [ rate("USD", "USD", 0, "2") ])
      creation("rates are asked for in upper case", account("a", currency: "usd"), account("b", currency: "cad"), "100", rates: [ rate("USD", "CAD", 0, "1.4") ])
      creation("unknown source currency", account("a", currency: "ZZZ"), account("b"), "100")
      creation("unknown destination currency", usd, account("b", currency: "ZZZ"), "100")
      creation("one unknown currency", account("a", currency: "ZZZ"), account("b", currency: "ZZZ"), "100")
      creation("largest amount a column holds", usd, account("b"), "999999999999999.9999")
      creation("rounds past the largest amount", usd, account("b"), "999999999999999.99995")
      creation("converts past the largest amount", usd, cad, "999999999999999", rates: [ rate("USD", "CAD", 0, "1.4") ])
      creation("too large, to itself", usd, account("b"), "1000000000000000", destination: "a")
      creation("unknown source", usd, account("b"), "100", source: "nobody")
      creation("unknown destination", usd, account("b"), "100", destination: "nobody")
      creation("source of another family", account("a", family: "other"), account("b"), "100")
      creation("destination of another family", usd, account("b", family: "other"), "100")
    end

    def descriptions
      TYPES.each do |type|
        %w[funds_movement cc_payment loan_payment standard].each do |kind|
          add("describe", "to #{type}, outflow of kind #{kind}", {
            "accounts" => [ account("a"), account("b", type, name: "Target") ],
            "transactions" => [ txn("o", "a", -1, "12.34", kind: kind), txn("i", "b", 2, "-12.34", kind: "funds_movement") ],
            "transfers" => [ link("i", "o") ], "rejected" => [], "inflow" => "i", "outflow" => "o"
          })
        end
      end
    end

    def lifecycle
      kinds = [ txn("o", "a", 0, "5", kind: "cc_payment"), txn("i", "b", 0, "-5", kind: "funds_movement"),
                txn("p", "a", 0, "7", kind: "funds_movement"), txn("j", "b", 0, "-7", kind: "funds_movement") ]
      world = { "accounts" => two, "transactions" => kinds, "transfers" => [ link("i", "o", "pending"), link("j", "p") ], "rejected" => [] }
      %w[reject destroy confirm].each do |op|
        add(op, "#{op} one of two", world.merge("inflow" => "i", "outflow" => "o"))
      end
      add("reject", "reject a pair already rejected", world.merge("rejected" => [ no("i", "o") ], "inflow" => "i", "outflow" => "o"))
      add("confirm", "confirm a confirmed transfer", world.merge("inflow" => "j", "outflow" => "p"))
      add("delete_transaction", "delete the outflow", world.merge("transaction" => "o"))
      add("delete_transaction", "delete the inflow", world.merge("transaction" => "i"))
      add("delete_transaction", "delete a rejected transaction",
          world.merge("transfers" => [], "rejected" => [ no("i", "o"), no("j", "p") ], "transaction" => "o"))
      add("delete_transaction", "delete a rejected inflow",
          world.merge("transfers" => [], "rejected" => [ no("i", "o"), no("j", "p") ], "transaction" => "i"))
    end

    # Crowded ledgers: few amounts and few days, so candidates collide and tie.
    def random_ledgers
      120.times do |seed|
        rng = Random.new(seed)
        accounts = %w[a b c d].map do |name|
          account(name, TYPES.sample(random: rng), status: %w[active active active draft disabled].sample(random: rng), family: rng.rand(8).zero? ? "other" : "home")
        end
        accounts[0] = account("a")
        currencies = seed.even? ? %w[USD] : %w[USD USD CAD EUR]
        spread = [ 2, 5, 9 ][seed % 3]
        transactions = Array.new(4 + rng.rand(12)) do |i|
          size = %w[100 100 102.5 95.25 97.5001 140 71.4286].sample(random: rng)
          txn("t#{i.to_s.rjust(2, "0")}", accounts.sample(random: rng)["id"], rng.rand(spread), (i.even? ? "" : "-") + size, currencies.sample(random: rng))
        end
        outs, ins = transactions.partition { |t| !t["amount"].start_with?("-") }
        pairs = Array.new(rng.rand(4)) { [ ins.sample(random: rng)["id"], outs.sample(random: rng)["id"] ] }.uniq
        rates = %w[USD CAD EUR].permutation(2).flat_map do |from, to|
          (0...spread).filter_map { |day| rate(from, to, day, %w[1 1.02 1.4 0.7142857 0.95 -1.01 0].sample(random: rng)) if rng.rand(5) > 0 }
        end
        match("crowded ledger #{seed}", transactions, accounts: accounts,
              transfers: pairs.first(1).map { |i, o| link(i, o) }, rejected: pairs.drop(1).map { |i, o| no(i, o) },
              rates: currencies.uniq.size == 1 ? [] : rates)
      end
    end

    # The amount columns are decimal(19,4), so PostgreSQL sees 4 decimal places however an amount
    # is written, and those places count towards the scale of the quotient. Rails writes a rate
    # without trailing zeros.
    def stored_scales
      long = "1.00000000000001"
      fx("whole outflow, 14-place rate: 18 places tell 1.05 and a trace from 1.05", "20000000000000", "-21000000000000.2101", long)
      fx("the same outflow written with 4 places", "20000000000000.0000", "-21000000000000.2101", long)
      fx("whole outflow, 14-place rate: 1.05 exactly", "20000000000000", "-21000000000000.2100", long)
      fx("one-place outflow, 13-place rate: a trace over 1.05 is lost at 17 places", "90000000000000.0", "-94500000000000.9451", "1.0000000000001")
      fx("whole amounts, 14-place rate, a trace under 0.95", "200000000000000", "-190000000000001.8999", long)
      fx("a rate written with trailing zeros keeps no extra places", "100000000000000.0001", "-105000000000000.0002", "1.00000000000000000000")
      fx("a rate of 1.4 written with trailing zeros", "71428571428571.4286", "-105000000000000.0003", "1.400000000000000000000000")
      fx("a whole outflow written with 8 places", "20000000000000.00000000", "-21000000002100.0009", "1.0000000001")
      fx("a rate with 22 places puts the smallest amounts at 0.95", "0.0001", "-0.0001", "1.0526315789473684210526")
      fx("a rate one unit higher in the 22nd place", "0.0001", "-0.0001", "1.0526315789473684210527")
      fx("the smallest amounts just past 0.95", "0.0001", "-0.0001", "1.0526315789473684211")
      fx("the smallest amounts at 1.05", "0.0001", "-0.0001", "0.9523809523809523809524")
      fx("the smallest amounts just past 1.05", "0.0001", "-0.0001", "0.952380952380952380")
      fx("a very small rate against the largest outflow", "999999999999999.9999", "-100", "0.0000000000001")
      fx("a very large rate against the smallest outflow", "0.0001", "-99999999", "1000000000000")
      fx("a rate for a zero outflow", "0", "-100", "1.4")
      fx("a zero inflow", "100", "0", "1.4")
      fx("negative rate exactly at the lower bound", "100", "-95", "-1")
    end

    # Converted pairs within a few ten-thousandths of a bound, each on days of its own, so every
    # pair is decided by the query alone. Amounts are written with 0 to 4 places and rates with up
    # to 20, large enough that the rounding of the quotient decides some of them.
    def near_bounds
      12.times do |seed|
        rng = Random.new(5000 + seed)
        transactions, rates = [], []
        30.times do |n|
          day = -7 * n
          places = rng.rand(5)
          out = BigDecimal(rng.rand(10**(places + 1)..10**(places + 8 + rng.rand(7)))) / 10**places
          rate_places = rng.rand(21)
          factor = BigDecimal(rng.rand(1..(3 * 10**rate_places))) / 10**rate_places
          bound = BigDecimal(rng.rand(2).zero? ? "0.95" : "1.05")
          inn = (out * factor * bound).round(4) + BigDecimal(rng.rand(-1..1)) / 10_000
          next if inn <= 0 || inn >= 10**15 || out >= 10**15
          rates << rate("USD", "CAD", day, factor.to_s("F"))
          transactions << txn("o#{n}", "a", day, out.to_s("F").delete_suffix(".0"), "USD")
          transactions << txn("i#{n}", "b", day, "-" + inn.to_s("F").delete_suffix(".0"), "CAD")
        end
        match("converted pairs near the bounds #{seed}", transactions, rates: rates)
      end
    end

    # Days counted from TODAY to a calendar date.
    def on(year, month, day) = (Date.new(year, month, day) - TransferOracle::TODAY).to_i

    def calendar
      { "leap February, 4 days" => [ [ 2024, 2, 27 ], [ 2024, 3, 2 ] ], "leap February, 5 days" => [ [ 2024, 2, 27 ], [ 2024, 3, 3 ] ],
        "plain February, 4 days" => [ [ 2025, 2, 26 ], [ 2025, 3, 2 ] ], "year end, 4 days" => [ [ 2024, 12, 30 ], [ 2025, 1, 3 ] ],
        "year end, 5 days, inflow first" => [ [ 2025, 1, 4 ], [ 2024, 12, 30 ] ], "far future, 4 days" => [ [ 2039, 12, 30 ], [ 2040, 1, 3 ] ],
        "before 2000, 4 days, inflow first" => [ [ 2000, 1, 2 ], [ 1999, 12, 29 ] ] }.each do |name, (out, inn)|
        pair = [ txn("o", "a", on(*out), "5"), txn("i", "b", on(*inn), "-5") ]
        match(name, pair)
        valid(name, "i", "o", pair)
      end
    end

    def two_families
      accounts = [ account("a"), account("b", "CreditCard"), account("c", "Loan", family: "other"), account("d", family: "other"), account("e", family: "other", status: "disabled") ]
      transactions = [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-5"), txn("p", "c", 0, "5"), txn("j", "d", 1, "-5"), txn("k", "e", 0, "-5"), txn("z", "d", 0, "0") ]
      %w[home other].each do |family|
        add("auto_match", "two families with the same amounts: #{family}",
            { "family" => family, "accounts" => accounts, "transactions" => transactions, "transfers" => [], "rejected" => [], "rates" => [] })
      end
    end

    def more_ties
      match("tie: four days before and four days after", [ txn("o", "a", 0, "5"), txn("j", "b", 4, "-5"), txn("i", "b", -4, "-5") ])
      match("tie: listed latest first", [ txn("i", "b", 2, "-5"), txn("j", "b", 1, "-5"), txn("k", "b", 0, "-5"), txn("o", "a", 2, "5"), txn("p", "a", 1, "5"), txn("q", "a", 0, "5") ])
      match("tie: the first pair is rejected", [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-5"), txn("j", "b", 0, "-5"), txn("p", "a", 0, "5") ], rejected: [ no("i", "o") ])
      match("tie: outflows on two sides of the inflow, later one listed first", [ txn("p", "a", 1, "5"), txn("o", "a", -1, "5"), txn("i", "b", 0, "-5") ])
      match("a closer converted pair beats an exact one", [ txn("o", "a", 0, "100"), txn("usd", "b", 1, "-100"), txn("cad", "b", 0, "-133", "CAD") ], rates: [ rate("USD", "CAD", 0, "1.4") ])
      match("one outflow, inflows in three currencies", [ txn("o", "a", 0, "100"), txn("eur", "b", 0, "-90", "EUR"), txn("cad", "b", 0, "-140", "CAD"), txn("gbp", "b", 0, "-80", "GBP") ],
            rates: [ rate("USD", "EUR", 0, "0.9"), rate("USD", "CAD", 0, "1.4"), rate("USD", "GBP", 0, "0.8") ])
      match("an inflow already used as an outflow elsewhere", [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-5"), txn("p", "a", 1, "5") ], transfers: [ link("p", "i") ])
      match("a bigger transfer later in the ledger", [ txn("o", "a", 0, "5"), txn("p", "a", 0, "0.0001"), txn("j", "b", 0, "-0.0001"), txn("i", "b", 0, "-5") ])
    end

    def more_validations
      ok = [ txn("o", "a", 0, "5"), txn("i", "b", 0, "-5") ]
      bare = { "id" => "bare", "account" => nil, "kind" => "standard" }
      valid("two transactions without entries", "bare", "bare2", [ bare, bare.merge("id" => "bare2") ])
      valid("one entryless transaction twice", "bare", "bare", [ bare ])
      valid("taken inflow, no outflow", "i", nil, ok, transfers: [ link("i", "o") ])
      valid("entryless outflow that is taken", "i", "bare", ok + [ bare, txn("j", "b", 0, "-5") ], transfers: [ link("j", "bare") ])
      valid("two currencies, both zero", "i", "o", [ txn("o", "a", 0, "0"), txn("i", "b", 0, "0", "CAD") ])
      valid("two currencies, both positive", "i", "o", [ txn("o", "a", 0, "5"), txn("i", "b", 0, "5", "CAD") ])
      valid("two currencies, both negative", "i", "o", [ txn("o", "a", 0, "-5"), txn("i", "b", 0, "-5", "CAD") ])
      valid("two currencies in one account", "i", "o", [ txn("o", "a", 0, "5"), txn("i", "a", 0, "-7", "CAD") ])
      valid("one currency, both positive", "i", "o", [ txn("o", "a", 0, "5"), txn("i", "b", 0, "5") ])
      valid("largest amounts", "i", "o", [ txn("o", "a", 0, "999999999999999.9999"), txn("i", "b", 0, "-999999999999999.9998") ])
      valid("two families, one of them disabled, five days", "i", "o", [ txn("o", "a", 5, "5"), txn("i", "b", 0, "-5") ],
            accounts: [ account("a", status: "disabled"), account("b", family: "other") ])
    end

    def more_creations
      usd = account("a")
      cad = account("b", currency: "CAD")
      creation("negative tie rounds away from zero", usd, account("b"), "-0.00005")
      creation("just under a tie", usd, account("b"), "2.00004999999999999999")
      creation("tie on an even digit", usd, account("b"), "0.00025")
      creation("converted tie on an even digit", usd, cad, "0.0005", rates: [ rate("USD", "CAD", 0, "0.5") ])
      creation("negative amount converted on a tie", usd, cad, "-0.0003", rates: [ rate("USD", "CAD", 0, "0.5") ])
      creation("a product with more than 28 digits", usd, cad, "987654321012.3456", rates: [ rate("USD", "CAD", 0, "1.23456789012345678901") ])
      creation("a product with more than 28 digits, just under a tie", usd, cad, "100000000000", rates: [ rate("USD", "CAD", 0, "1.000000000000000499999999") ])
      creation("a product with more than 28 digits, on a tie", usd, cad, "100000000000", rates: [ rate("USD", "CAD", 0, "1.0000000000000005") ])
      creation("source rounds to nothing, destination does not", usd, cad, "0.00004", rates: [ rate("USD", "CAD", 0, "100") ])
      creation("converts up to the first amount too large", usd, cad, "999999999999999.9999", rates: [ rate("USD", "CAD", 0, "1.00000000000000001") ])
      creation("too large but converts to little", usd, cad, "1000000000000000", rates: [ rate("USD", "CAD", 0, "0.0001") ])
      creation("zero in one currency spelled two ways", account("a", currency: "usd"), account("b"), "0")
      creation("mixed case code", account("a", currency: "Usd"), account("b", currency: "cAd"), "10", rates: [ rate("USD", "CAD", 0, "1.4") ])
      creation("to itself with an unknown currency", account("a", currency: "ZZZ"), account("b"), "100", destination: "a")
      creation("to itself with nothing to move", usd, account("b"), "0", destination: "a")
      creation("yen has no cents but keeps them", usd, account("b", currency: "JPY"), "10.55", rates: [ rate("USD", "JPY", 0, "150.123") ])
      creation("names are kept as they are", account("a", name: "Épargne  \"A\" & co "), account("b", "Loan", name: "貸付 #1"), "1")
      creation("loan to credit card", account("a", "Loan"), account("b", "CreditCard"), "1")
      creation("credit card to loan", account("a", "CreditCard"), account("b", "Loan"), "1")
      creation("leap day", usd, cad, "100", rates: [ rate("USD", "CAD", on(2024, 2, 29), "1.5"), rate("USD", "CAD", on(2024, 3, 1), "9") ], day: on(2024, 2, 29))
    end

    def more_changes
      transactions = [ txn("o", "a", 0, "5", kind: "one_time"), txn("i", "b", 0, "-5", kind: "one_time"), txn("p", "a", 0, "5", kind: "cc_payment"), txn("j", "b", 1, "-5") ]
      world = { "accounts" => two, "transactions" => transactions, "transfers" => [], "rejected" => [] }
      delete = ->(name, id, **rest) { add("delete_transaction", name, world.merge(rest.transform_keys(&:to_s)).merge("transaction" => id)) }
      delete.("an inflow rejected twice cannot be deleted", "i", rejected: [ no("i", "o"), no("i", "p") ])
      delete.("an outflow rejected twice cannot be deleted", "o", rejected: [ no("i", "o"), no("j", "o") ])
      delete.("an inflow rejected twice cannot be deleted, matched or not", "i", transfers: [ link("i", "o") ], rejected: [ no("i", "o"), no("i", "p") ])
      delete.("rejected once in each role", "i", rejected: [ no("i", "o"), no("p", "i") ])
      delete.("another transaction is rejected twice", "o", rejected: [ no("i", "o"), no("i", "p") ])
      delete.("in one transfer in each role", "i", transfers: [ link("i", "o"), link("p", "i", "pending") ])
      delete.("not in any transfer", "j", transfers: [ link("i", "o") ])
      both = world.merge("transfers" => [ link("i", "o"), link("p", "i", "pending") ], "inflow" => "i", "outflow" => "o")
      %w[reject destroy confirm].each { |op| add(op, "#{op} a transfer whose inflow is the outflow of another", both) }
      # confirm! is an update!, so it checks the rules again: a transfer can stop being valid when
      # one of its transactions is edited.
      confirm = lambda do |name, out, inn, transfers: [ link("i", "o", "pending") ], accounts: two, rejected: []|
        add("confirm", name, { "accounts" => accounts, "transactions" => [ out, inn, txn("p", "a", 0, "5"), txn("j", "b", 0, "-5") ],
                               "transfers" => transfers, "rejected" => rejected, "inflow" => "i", "outflow" => "o" })
      end
      out, inn = txn("o", "a", 0, "5"), txn("i", "b", 0, "-5")
      confirm.("confirm after an amount was edited", out, txn("i", "b", 0, "-6"))
      confirm.("confirm after a date was edited", out, txn("i", "b", 5, "-5"))
      confirm.("confirm after everything was edited", out, txn("i", "a", 9, "-6"))
      confirm.("confirm again after an amount was edited", out, txn("i", "b", 0, "-6"), transfers: [ link("i", "o") ])
      confirm.("confirm when the inflow is in two transfers", out, inn, transfers: [ link("i", "o", "pending"), link("i", "p") ])
      confirm.("confirm when the outflow is in two transfers", out, inn, transfers: [ link("i", "o", "pending"), link("j", "o") ])
      confirm.("confirm two currencies of any size", out, txn("i", "b", 4, "-999", "CAD"))
      confirm.("confirm a rejected pair in disabled accounts", out, inn, rejected: [ no("i", "o") ],
               accounts: [ account("a", status: "disabled"), account("b", status: "disabled") ])
      add("reject", "reject keeps other rejections", world.merge("transfers" => [ link("i", "o") ], "rejected" => [ no("j", "o"), no("o", "i") ], "inflow" => "i", "outflow" => "o"))
    end

    # Fractional amounts, long rates and wider date ranges than random_ledgers.
    def fractional_ledgers
      40.times do |seed|
        rng = Random.new(9000 + seed)
        accounts = %w[a b c].map { |name| account(name, TYPES.sample(random: rng), status: %w[active active active draft].sample(random: rng)) }
        codes = %w[USD EUR JPY]
        base = { "USD" => 1.to_d, "EUR" => "0.9173".to_d, "JPY" => "151.37219".to_d }
        spread = 4 + rng.rand(10)
        rates = codes.permutation(2).flat_map do |from, to|
          (0...spread).filter_map { |day| rate(from, to, day, (base[to] / base[from] * (BigDecimal(rng.rand(985..1015)) / 1000)).round(4 + rng.rand(12)).to_s("F")) if rng.rand(8) > 0 }
        end
        transactions = Array.new(6 + rng.rand(14)) do |i|
          code = codes.sample(random: rng)
          size = (%w[12.3456 1999.99 0.5].sample(random: rng).to_d * base[code] * (BigDecimal([ 1000, 1000, 1000, 950, 1050, 1030 ].sample(random: rng)) / 1000)).round(4)
          txn("t#{i}", accounts.sample(random: rng)["id"], rng.rand(spread), (rng.rand(2).zero? ? size : -size).to_s("F"), code, kind: %w[standard one_time].sample(random: rng))
        end
        outs, ins = transactions.partition { |t| !t["amount"].start_with?("-") }
        pairs = outs.empty? || ins.empty? ? [] : Array.new(rng.rand(6)) { [ ins.sample(random: rng)["id"], outs.sample(random: rng)["id"] ] }.uniq
        match("fractional ledger #{seed}", transactions, accounts: accounts, rejected: pairs.map { |i, o| no(i, o) }, rates: rates)
      end
    end
end

oracle = TransferOracle.new
counts = -> { [ Family, Account, Entry, Transaction, Transfer, RejectedTransfer, ExchangeRate, Sync ].map(&:count) }
before = counts.()

test_layer = TransferOracle::FIXTURES.join("transfer.json")
if test_layer.exist?
  replayed = JSON.parse(test_layer.read)["cases"].each do |c|
    actual = oracle.evaluate(c["op"], c["input"])
    c["expected"].each do |key, want|
      got = actual[key]
      got = got.slice(*want.keys) if want.is_a?(Hash)
      abort "#{c["id"]} #{key}: the Ruby test says #{want.inspect}, Rails says #{got.inspect}" unless got == want
    end
  end
  puts "replayed #{replayed.size} cases of transfer.json: Rails agrees"
end

cases = TransferCases.new.cases.map { |c| c.merge("expected" => oracle.evaluate(c["op"], c["input"])) }
abort "the database changed" unless counts.() == before

header = {
  "fixture" => "transfer_oracle", "version" => 1, "layer" => "oracle",
  "generated_by" => "bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/transfer.rb",
  "conventions" => "The same as transfer.json. In auto_match cases every list is in the order date_diff, inflow position, outflow position; " \
                   "ties_change_pairs and ties_change_count say whether five other tie orders gave Rails other pairs, or another number of pairs.",
  "case_count" => cases.size, "counts" => cases.map { |c| c["op"] }.tally
}
lines = cases.map { |c| "    " + JSON.generate(c) }.join(",\n")
File.write(TransferOracle::FIXTURES.join("transfer_oracle.json"), JSON.pretty_generate(header).delete_suffix("\n}") + ",\n  \"cases\": [\n#{lines}\n  ]\n}\n")
puts "wrote #{cases.size} cases: #{cases.map { |c| c["op"] }.tally}"
