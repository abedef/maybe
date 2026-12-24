import Foundation

/// An account's position in one security on one day, in the account's currency.
public struct Holding: Equatable, Identifiable, Sendable {
    public let securityID: String
    public let date: Day
    public let quantity: Decimal
    public let price: Decimal
    public var amount: Decimal { quantity * price }
    public var id: String { "\(securityID)|\(date.number)" }
}

/// What moved an account's balance on one day, in the account's currency.
/// `start + inflows - outflows + market change + adjustments = end` (flows count the other way round for debts).
public struct DailyBalance: Equatable, Sendable {
    public let date: Day
    public var startCash: Decimal = 0
    public var startNonCash: Decimal = 0
    public var endCash: Decimal = 0
    public var endNonCash: Decimal = 0
    public var cashInflows: Decimal = 0
    public var cashOutflows: Decimal = 0
    public var nonCashInflows: Decimal = 0
    public var nonCashOutflows: Decimal = 0
    public var marketChange: Decimal = 0
    public var cashAdjustment: Decimal = 0
    public var nonCashAdjustment: Decimal = 0

    public var start: Decimal { startCash + startNonCash }
    public var end: Decimal { endCash + endNonCash }
}

/// One line of the sum that explains a day's balance.
public struct BalanceStep: Identifiable, Equatable, Sendable {
    public let label: String
    public let amount: Decimal
    public var id: String { label }
}

extension DailyBalance {
    /// What took the balance from `start` to `end`, leaving out what did not change it. The amounts add up to `end - start`.
    public func steps(_ kind: AccountKind) -> [BalanceStep] {
        let steps: [(String, Decimal)]
        switch kind {
        case .depository:
            steps = [("Money in", cashInflows), ("Money out", -cashOutflows), ("Balance update", cashAdjustment)]
        case .creditCard:
            steps = [("Charges", cashOutflows), ("Payments", -cashInflows), ("Balance update", cashAdjustment)]
        case .investment, .crypto:
            steps = [("Cash", cashInflows - cashOutflows), ("Bought and sold", nonCashInflows - nonCashOutflows),
                     ("Market change", marketChange), ("Balance update", cashAdjustment)]
        case .loan:
            steps = [("Borrowed", nonCashOutflows), ("Payments", -nonCashInflows), ("Balance update", nonCashAdjustment)]
        case .property, .vehicle, .otherAsset, .otherLiability:
            steps = [("Value update", nonCashAdjustment)]
        }
        return steps.filter { $0.1 != 0 }.map { BalanceStep(label: $0.0, amount: $0.1) }
    }
}

public enum LedgerEngine {
    /// Orders entries the way balances apply them: by day, valuations last, then by creation.
    public static func chronological(_ entries: some Sequence<Entry>) -> [Entry] {
        entries.sorted {
            ($0.date.number, $0.valuation == nil ? 0 : 1, $0.createdAt, $0.id) < ($1.date.number, $1.valuation == nil ? 0 : 1, $1.createdAt, $1.id)
        }
    }

    /// Positions for every day from the day before the first entry to today, built up from trades.
    ///
    /// The price of a day is the recorded market price, or the price of a trade that day. A day with neither
    /// repeats the previous day, so a security nobody publishes prices for keeps its last traded value.
    public static func holdings(account: Account, entries: [Entry], prices: [SecurityPrice], rates: RateTable, today: Day = .today) -> [Holding] {
        let trades = entries.compactMap { entry in entry.trade.map { (entry: entry, trade: $0) } }
        guard !trades.isEmpty, let first = entries.map(\.date).min() else { return [] }
        let start = first - 1

        var marketPrices: [String: [Day: Decimal]] = [:]
        for price in prices where price.date >= start && price.date <= today {
            marketPrices[price.securityID, default: [:]][price.date] = rates.convert(price.price, from: price.currency, to: account.currency, on: price.date)
        }

        var result: [Holding] = []
        for (securityID, own) in Dictionary(grouping: trades, by: { $0.trade.securityID }).sorted(by: { $0.key < $1.key }) {
            var priceOn = marketPrices[securityID] ?? [:]
            var change: [Day: Decimal] = [:]
            for (entry, trade) in own {
                change[entry.date, default: 0] += trade.quantity
                if priceOn[entry.date] == nil {
                    priceOn[entry.date] = rates.convert(trade.price, from: entry.currency, to: account.currency, on: entry.date)
                }
            }
            var quantity: Decimal = 0
            var lastPrice: Decimal?
            for day in Day.days(from: start, through: today) {
                quantity += change[day] ?? 0
                if let price = priceOn[day] { lastPrice = price }
                if let lastPrice { result.append(Holding(securityID: securityID, date: day, quantity: quantity, price: lastPrice)) }
            }
        }
        return result
    }

    /// Replays the ledger from the opening balance. Valuations set the balance outright.
    public static func balances(account: Account, entries: [Entry], holdings: [Holding], rates: RateTable, today: Day = .today) -> [DailyBalance] {
        let type = account.kind.balanceType
        let sign: Decimal = account.isAsset ? 1 : -1
        let isLoan = account.kind == .loan

        let opening = entries.first { $0.valuation == .openingAnchor }
        let startDate = opening?.date
            ?? [entries.filter { $0.valuation != nil }.map(\.date).min(),
                entries.filter { $0.valuation == nil }.map(\.date).min().map { $0 - 1 }].compactMap { $0 }.min()
            ?? today
        let openingBalance = opening?.amount ?? 0
        let endDate = max([entries.map(\.date).max(), holdings.map(\.date).max()].compactMap { $0 }.max() ?? today, startDate)

        var holdingsValue: [Day: Decimal] = [:]
        for holding in holdings { holdingsValue[holding.date, default: 0] += holding.amount }

        func value(_ entry: Entry) -> Decimal { rates.convert(entry.amount, from: entry.currency, to: account.currency, on: entry.date) }
        var flowsOn: [Day: [(amount: Decimal, isTrade: Bool)]] = [:]
        var valuationOn: [Day: Decimal] = [:]
        for entry in entries {
            if entry.valuation != nil { valuationOn[entry.date] = value(entry) } else {
                flowsOn[entry.date, default: []].append((value(entry), entry.trade != nil))
            }
        }

        func cashPart(of total: Decimal, on day: Day) -> Decimal {
            switch type {
            case .cash: return total
            case .investment: return total - (holdingsValue[day] ?? 0)
            case .nonCash: return 0
            }
        }

        var cash = cashPart(of: openingBalance, on: startDate)
        var nonCash = openingBalance - cash
        var result: [DailyBalance] = []
        result.reserveCapacity(endDate - startDate + 1)

        for day in Day.days(from: startDate, through: endDate) {
            var balance = DailyBalance(date: day, startCash: cash, startNonCash: nonCash)

            var net: Decimal = 0
            var inflow: Decimal = 0, outflow: Decimal = 0, sold: Decimal = 0, bought: Decimal = 0
            for flow in flowsOn[day] ?? [] {
                net += flow.amount
                if flow.amount < 0 {
                    inflow -= flow.amount
                    if flow.isTrade { sold -= flow.amount }
                } else {
                    outflow += flow.amount
                    if flow.isTrade { bought += flow.amount }
                }
            }
            if isLoan {
                balance.nonCashInflows = inflow
                balance.nonCashOutflows = outflow
            } else if type != .nonCash {
                balance.cashInflows = inflow
                balance.cashOutflows = outflow
                // Buying takes cash out and puts holdings in.
                balance.nonCashInflows = bought
                balance.nonCashOutflows = sold
            }

            if let valuation = valuationOn[day] {
                balance.endCash = cashPart(of: valuation, on: day)
                balance.endNonCash = valuation - balance.endCash
            } else {
                balance.endCash = type == .nonCash ? 0 : cash - net * sign
                if isLoan {
                    balance.endNonCash = nonCash - net * sign
                } else if type == .investment {
                    balance.endNonCash = holdingsValue[day] ?? 0
                } else {
                    balance.endNonCash = nonCash
                }
            }

            if type == .investment {
                let change = (holdingsValue[day] ?? 0) - (holdingsValue[day - 1] ?? 0)
                balance.marketChange = change - (balance.nonCashInflows - balance.nonCashOutflows)
            }
            if type == .nonCash {
                balance.nonCashAdjustment = balance.endNonCash - nonCash - (balance.nonCashInflows - balance.nonCashOutflows) * sign
            } else {
                balance.cashAdjustment = balance.endCash - cash - (balance.cashInflows - balance.cashOutflows) * sign
            }

            cash = balance.endCash
            nonCash = balance.endNonCash
            result.append(balance)
        }
        return result
    }
}

/// A book together with everything computed from it. Rebuilding after an edit reuses the
/// accounts the edit did not touch.
public struct Snapshot: Sendable {
    public let book: Book
    public let today: Day
    public let rates: RateTable
    /// Per account, in chronological order.
    public let entries: [String: [Entry]]
    public let holdings: [String: [Holding]]
    public let balances: [String: [DailyBalance]]
    /// The currencies each security has prices in.
    let priceCurrencies: [String: Set<String>]

    public init(book: Book, today: Day = .today, previous: Snapshot? = nil) {
        self.book = book
        self.today = today
        let sameRates = previous?.book.rates == book.rates
        let rates = sameRates ? previous!.rates : RateTable(book.rates.all)
        self.rates = rates
        let reusable = sameRates && previous?.today == today && previous?.book.prices == book.prices

        let grouped = Dictionary(grouping: book.entries.all, by: \.accountID)
        let prices = Dictionary(grouping: book.prices.all, by: \.securityID)
        priceCurrencies = prices.mapValues { Set($0.map(\.currency)) }
        var entries: [String: [Entry]] = [:]
        var holdings: [String: [Holding]] = [:]
        var balances: [String: [DailyBalance]] = [:]
        for account in book.accounts.all {
            let own = LedgerEngine.chronological(grouped[account.id] ?? [])
            entries[account.id] = own
            if reusable, let previous, let old = previous.book.accounts[account.id],
               old.kind == account.kind, old.currency == account.currency, previous.entries[account.id] == own {
                holdings[account.id] = previous.holdings[account.id]
                balances[account.id] = previous.balances[account.id]
                continue
            }
            let securityIDs = Set(own.compactMap { $0.trade?.securityID })
            let held = account.kind.balanceType == .investment
                ? LedgerEngine.holdings(account: account, entries: own, prices: securityIDs.flatMap { prices[$0] ?? [] }, rates: rates, today: today)
                : []
            holdings[account.id] = held
            balances[account.id] = LedgerEngine.balances(account: account, entries: own, holdings: held, rates: rates, today: today)
        }
        self.entries = entries
        self.holdings = holdings
        self.balances = balances
    }

    /// The balance at the end of `day`, or of the last earlier day that has one. nil before the account opened.
    public func balance(accountID: String, on day: Day) -> DailyBalance? {
        guard let list = balances[accountID], let first = list.first, day >= first.date else { return nil }
        return list[min(day - first.date, list.count - 1)]
    }

    /// Includes entries dated in the future, as the account's ledger does.
    public func currentBalance(_ accountID: String) -> Decimal { balances[accountID]?.last?.end ?? 0 }
    public func currentCash(_ accountID: String) -> Decimal { balances[accountID]?.last?.endCash ?? 0 }

    /// Open positions today, largest first.
    public func currentHoldings(_ accountID: String) -> [Holding] {
        (holdings[accountID] ?? []).filter { $0.date == today && $0.quantity != 0 }.sorted { $0.amount > $1.amount }
    }

    /// Average price paid per share over all purchases, in the account's currency.
    public func averageCost(accountID: String, securityID: String) -> Decimal? {
        guard let account = book.accounts[accountID] else { return nil }
        var cost: Decimal = 0, shares: Decimal = 0
        for entry in entries[accountID] ?? [] {
            guard let trade = entry.trade, trade.securityID == securityID, trade.quantity > 0 else { continue }
            cost += rates.convert(trade.price, from: entry.currency, to: account.currency, on: entry.date) * trade.quantity
            shares += trade.quantity
        }
        return shares == 0 ? nil : cost / shares
    }

    /// What one share is worth today, in the account's currency.
    public func currentPrice(accountID: String, securityID: String) -> Decimal? {
        holdings[accountID]?.first { $0.securityID == securityID && $0.date == today }?.price
    }

    /// What the shares of a purchase cost and what they are worth today, in the account's currency. nil for a sale.
    public func gain(on entry: Entry) -> Trend? {
        guard let trade = entry.trade, trade.quantity > 0, let account = book.accounts[entry.accountID],
              let price = currentPrice(accountID: account.id, securityID: trade.securityID) else { return nil }
        let cost = rates.convert(trade.price, from: entry.currency, to: account.currency, on: entry.date)
        return Trend(current: price * trade.quantity, previous: cost * trade.quantity)
    }

    /// How an account's value changed since the first one recorded, which for a house or car is its purchase price.
    public func changeSincePurchase(_ account: Account) -> Trend? {
        guard let first = entries[account.id]?.first(where: { $0.valuation != nil }) else { return nil }
        return Trend(current: currentBalance(account.id), previous: first.amount, upIsGood: account.isAsset)
    }

    /// Currency pairs that are being counted 1:1 because no rate is known.
    public var missingRates: [(from: String, to: String)] {
        var pairs = Set<[String]>()
        for (id, list) in entries {
            guard let account = book.accounts[id], account.isActive else { continue }
            pairs.insert([account.currency, book.currency])
            for entry in list {
                pairs.insert([entry.currency, account.currency])
                pairs.insert([entry.currency, book.currency])
                for currency in priceCurrencies[entry.trade?.securityID ?? ""] ?? [] { pairs.insert([currency, account.currency]) }
            }
        }
        return pairs.filter { rates.rate(from: $0[0], to: $0[1], on: today) == nil }
            .sorted { $0.joined() < $1.joined() }.map { ($0[0], $0[1]) }
    }
}
