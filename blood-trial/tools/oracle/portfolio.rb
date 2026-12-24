# Reference data for the Blood `portfolio` package: generated trade ledgers run through the real
# Holding::ForwardCalculator, with Holding#avg_cost for each security held at the end.
#
#   bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/portfolio.rb   # rewrite fixtures/portfolio_oracle.json
#
# The way a ledger is built, run and rolled back is HoldingOracle's, in holding.rb. That script runs
# itself when loaded, so everything above its last two statements is evaluated here instead.
holding_oracle = File.read(File.join(__dir__, "holding.rb"))
eval(holding_oracle.split(/^oracle = HoldingOracle\.new$/).first, TOPLEVEL_BINDING, "holding.rb") # rubocop:disable Security/Eval

class PortfolioOracle < HoldingOracle
  def answer(_case, account)
    calculated = Holding::ForwardCalculator.new(account).calculate
    last = calculated.select { |h| h.date == TODAY && !h.qty.zero? }
    { "rows" => rows(calculated),
      "avg_costs" => last.map { |h| { "security" => @names[h.security_id], "amount" => num(h.avg_cost.amount) } } }
  end

  # What a person records in the native app: one currency, nothing dated ahead. When `covered`, a sale
  # never takes more than the days up to it have bought.
  def ledger(r, covered:)
    amount = ->(whole) { r.rand(4).zero? ? r.rand(1..whole).to_s : num(BigDecimal(r.rand(1..whole * 10_000)) / 10_000) }
    names = %w[A B C D].first(r.rand(1..4))
    held = Hash.new(0.to_d)
    days = Array.new(r.rand(1..12)) { r.rand(-25..0) }.sort
    trades = days.map do |d|
      n = names.sample(random: r)
      if held[n].positive? && r.rand(5) < 2
        most = (held[n] * 10_000).to_i
        qty = r.rand(4).zero? ? held[n] : BigDecimal(r.rand(1..most)) / 10_000
        qty = held[n] + amount.(20).to_d unless covered
        held[n] -= qty
        t(n, d, num(-qty), amount.(400))
      else
        qty = amount.(50)
        held[n] += qty.to_d
        t(n, d, qty, amount.(400))
      end
    end
    coverage = [ 0.0, 0.2, 0.5, 0.9 ].sample(random: r)
    prices = names.product((-26..1).to_a).select { r.rand < coverage }.map { |n, d| p(n, d, amount.(400)) }
    { trades:, prices: }
  end

  def write
    140.times { |i| add format("ledger-%03d", i), "generated ledger #{i}", "covered", **ledger(Random.new(7000 + i), covered: true) }
    seed = 8000
    oversold = 0
    while oversold < 12
      input = ledger(Random.new(seed += 1), covered: false)
      next unless input[:trades].any? { |t| t[:qty].start_with?("-") }
      add format("oversold-%02d", oversold), "sells more than it holds", "oversold", **input
      oversold += 1
    end
    header = {
      "schema_version" => 1,
      "layer" => "oracle",
      "generated_by" => "bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/portfolio.rb",
      "conventions" => "as holding_oracle.json; `oversold` cases are a known divergence: Rails goes negative, the native app refuses the sale"
    }
    lines = header.map { |k, v| "#{k.to_json}: #{v.to_json}" }
    body = @cases.map { |c| c.except("name", "source", "account").to_json }.join(",\n")
    FIXTURES.join("portfolio_oracle.json").write("{\n#{lines.join(",\n")},\n\"cases\": [\n#{body}\n]\n}\n")
    puts "#{@cases.size} cases: #{@cases.map { |c| c["kind"] }.tally}, #{@cases.sum { |c| c["expected"]["rows"].size }} rows, #{@cases.sum { |c| c["expected"]["avg_costs"].size }} average costs"
  end
end

PortfolioOracle.new.write
