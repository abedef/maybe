import Foundation

/// What the AI chat can find out about a ledger. Every answer is JSON text, kept short because each one is
/// sent to the model. Nothing here can change the ledger.
///
/// A question that can't be answered comes back as `{"error": …}`, so that the model can correct itself.
public struct Lookup: Sendable {
    public static let pageSize = 50

    private let snapshot: Snapshot
    private var book: Book { snapshot.book }

    public init(_ snapshot: Snapshot) { self.snapshot = snapshot }

    // MARK: Accounts and net worth

    private struct AccountAnswer: Encodable {
        var name, type, classification, balance, currency: String
        var subtype: String?
        var active: Bool
        var history: [String: String]?
    }

    public func accounts(includeHistory: Bool) -> String {
        struct Answer: Encodable { var asOf: String, accounts: [AccountAnswer] }
        return json(Answer(asOf: snapshot.today.description, accounts: book.sortedAccounts.map { account in
            AccountAnswer(name: account.name, type: account.kind.singularName, classification: account.classification.rawValue,
                          balance: money(snapshot.currentBalance(account.id), account.currency), currency: account.currency,
                          subtype: account.kind.subtypeLabel(account.subtype), active: account.isActive,
                          history: includeHistory ? history([account], in: account.currency) : nil)
        }))
    }

    public func balanceSheet() -> String {
        struct Group: Encodable { var type, total, percent: String }
        struct Side: Encodable { var total: String, groups: [Group], history: [String: String] }
        struct Answer: Encodable {
            var asOf, currency, netWorth, debtToAssetRatio: String
            var netWorthHistory: [String: String]
            var assets, liabilities: Side
        }
        let sheet = snapshot.balanceSheet
        let active = book.sortedAccounts.filter(\.isActive)
        func side(_ side: BalanceSheet.Side) -> Side {
            Side(total: money(side.total), groups: side.groups.map { Group(type: $0.kind.groupName, total: money($0.total), percent: percent($0.weight)) },
                 history: history(active.filter { $0.classification == side.classification }, in: book.currency))
        }
        return json(Answer(asOf: snapshot.today.description, currency: book.currency, netWorth: money(sheet.netWorth),
                           debtToAssetRatio: sheet.assets.total == 0 ? "n/a" : percent((sheet.liabilities.total / sheet.assets.total * 100).double),
                           netWorthHistory: history(active, in: book.currency), assets: side(sheet.assets), liabilities: side(sheet.liabilities)))
    }

    /// Value at each month's end for up to five years, then today. Debts alone count as positive amounts owed.
    private func history(_ accounts: [Account], in currency: String) -> [String: String] {
        guard let first = accounts.compactMap({ snapshot.balances[$0.id]?.first?.date }).min() else { return [:] }
        let areDebts = accounts.allSatisfy { !$0.isAsset }
        var days: [Day] = []
        var day = max(first, snapshot.today.adding(years: -5)).endOfMonth
        while day < snapshot.today {
            days.append(day)
            day = (day + 1).endOfMonth
        }
        days.append(snapshot.today)
        return Dictionary(uniqueKeysWithValues: days.map { day in
            let value = snapshot.netValue(of: accounts, in: currency, on: day)
            return (day.description, money(areDebts ? -value : value, currency))
        })
    }

    public func holdings() -> String {
        struct Position: Encodable {
            var account, ticker, quantity, price, value: String
            var name, averageCost, totalReturn, returnPercent: String?
        }
        struct Answer: Encodable { var asOf, note: String, holdings: [Position] }
        let positions = book.sortedAccounts.filter(\.isActive).flatMap { account in
            snapshot.currentHoldings(account.id).map { holding -> Position in
                let security = book.securities[holding.securityID]
                let cost = snapshot.averageCost(accountID: account.id, securityID: holding.securityID)
                let gain = cost.map { Trend(current: holding.amount, previous: $0 * holding.quantity) }
                return Position(account: account.name, ticker: security?.ticker ?? "?", quantity: holding.quantity.plain,
                                price: money(holding.price, account.currency), value: money(holding.amount, account.currency),
                                name: security.flatMap { $0.name.isEmpty ? nil : $0.name }, averageCost: cost.map { money($0, account.currency) },
                                totalReturn: gain.map { money($0.value, account.currency) }, returnPercent: gain?.percentText)
            }
        }
        return json(Answer(asOf: snapshot.today.description, note: "Each price is the latest one recorded in the app and may be old.", holdings: positions))
    }

    // MARK: Income, spending and budgets

    public func incomeStatement(start: String, end: String) -> String {
        struct Line: Encodable { var name, total, percent: String, subcategories: [Line]? }
        struct Flow: Encodable { var total: String, categories: [Line] }
        struct Answer: Encodable {
            var currency, start, end, netIncome, savingsRate: String
            var medianMonthlyIncome, medianMonthlySpending, averageMonthlySpending: String
            var income, spending: Flow
        }
        return answer {
            let span = try span(start, end)
            let statement = snapshot.incomeStatement
            let income = statement.total(.income, in: span), spending = statement.total(.expense, in: span)
            func flow(_ period: IncomeStatement.PeriodTotal) -> Flow {
                func line(_ total: IncomeStatement.CategoryTotal) -> Line {
                    let children = period.categories.filter { $0.category.parentID == total.id && $0.total != 0 }.sorted { $0.total > $1.total }
                    return Line(name: total.category.name, total: money(total.total), percent: percent(total.weight),
                                subcategories: children.isEmpty ? nil : children.map(line))
                }
                return Flow(total: money(period.total), categories: period.topLevel.map(line))
            }
            let net = income.total - spending.total
            return json(Answer(currency: book.currency, start: span.start.description, end: span.end.description, netIncome: money(net),
                               savingsRate: income.total == 0 ? "n/a" : percent((net / income.total * 100).double),
                               medianMonthlyIncome: money(statement.median(.income)), medianMonthlySpending: money(statement.median(.expense)),
                               averageMonthlySpending: money(statement.average(.expense)), income: flow(income), spending: flow(spending)))
        }
    }

    /// `month` is any day in the month.
    public func budget(month: String) -> String {
        struct Line: Encodable { var category, budgeted, spent, available, usualMonth: String }
        struct Answer: Encodable {
            var month, currency, budgeted, spent, available, actualIncome: String
            var expectedIncome: String?
            var categories: [Line]
        }
        return answer {
            let day = try day(month)
            guard snapshot.isValidBudgetMonth(day) else { throw LedgerError("There are no budgets for that month.") }
            let report = snapshot.budgetReport(month: day)
            guard report.isSetUp else { throw LedgerError("The user has not set up a budget for that month.") }
            let lines = report.groups.flatMap { [$0.parent] + $0.children } + [report.uncategorized]
            return json(Answer(month: String(day.description.prefix(7)), currency: report.budget.currency, budgeted: money(report.budgeted),
                               spent: money(report.actualSpending), available: money(report.availableToSpend), actualIncome: money(report.actualIncome),
                               expectedIncome: report.budget.expectedIncome.map { money($0) },
                               categories: lines.filter { $0.budgeted != 0 || $0.actual != 0 }.map {
                                   Line(category: $0.category.name, budgeted: money($0.budgeted), spent: money($0.actual),
                                        available: money($0.available), usualMonth: money($0.median))
                               }))
        }
    }

    // MARK: Transactions

    /// A search in the words the model uses: names, not IDs.
    public struct TransactionQuery: Sendable {
        public var text: String?
        public var start: String?
        public var end: String?
        public var accounts: [String] = []
        /// A category brings its subcategories along. "Uncategorized" finds transactions without one.
        public var categories: [String] = []
        public var merchants: [String] = []
        public var tags: [String] = []
        /// income, expense or transfer.
        public var types: [String] = []
        public var minimumAmount: Decimal?
        public var maximumAmount: Decimal?
        public var oldestFirst = false
        public var page = 1

        public init() {}
    }

    public func transactions(_ query: TransactionQuery) -> String {
        struct Line: Encodable {
            var date, name, amount, type, account: String
            var category, merchant: String?
            var tags: [String]?
        }
        struct Answer: Encodable {
            var totalResults, page, totalPages: Int
            var totalIncome, totalExpenses: String
            var transactions: [Line]
        }
        return answer {
            var filter = TransactionFilter()
            filter.text = query.text ?? ""
            filter.start = try query.start.map(day)
            filter.end = try query.end.map(day)
            filter.types = Set(try query.types.map { name in
                guard let type = TransactionFilter.FlowType(rawValue: name.lowercased()) else { throw LedgerError("Unknown type \"\(name)\". Use income, expense or transfer.") }
                return type
            })
            filter.accountIDs = try ids(query.accounts, "account", book.sortedAccounts.filter(\.isActive).map { ($0.id, $0.name) })
            filter.merchantIDs = try ids(query.merchants, "merchant", book.sortedMerchants.map { ($0.id, $0.name) })
            filter.tagIDs = try ids(query.tags, "tag", book.sortedTags.map { ($0.id, $0.name) })
            let chosen = try ids(query.categories, "category", [(Category.uncategorizedID, "Uncategorized")] + book.sortedCategories.map { ($0.id, $0.name) })
            filter.categoryIDs = chosen.union(book.categories.all.filter { $0.parentID.map(chosen.contains) ?? false }.map(\.id))

            var found = snapshot.search(filter)
            if query.minimumAmount != nil || query.maximumAmount != nil {
                found = snapshot.totals(found.entries.filter { entry in
                    let size = abs(entry.amount)
                    return size >= query.minimumAmount ?? 0 && size <= query.maximumAmount ?? size
                })
            }
            let entries = query.oldestFirst ? found.entries.reversed() : found.entries
            let pages = max(1, (entries.count + Lookup.pageSize - 1) / Lookup.pageSize)
            guard (1...pages).contains(query.page) else { throw LedgerError("There are only \(pages) pages.") }
            let shown = entries.dropFirst((query.page - 1) * Lookup.pageSize).prefix(Lookup.pageSize)
            return json(Answer(totalResults: entries.count, page: query.page, totalPages: pages, totalIncome: money(found.income),
                               totalExpenses: money(found.expenses), transactions: shown.map { entry in
                let info = entry.transaction ?? TransactionInfo()
                let tags = info.tagIDs.compactMap { book.tags[$0]?.name }
                return Line(date: entry.date.description, name: entry.name, amount: money(abs(entry.amount), entry.currency),
                            type: info.kind.isTransfer ? (entry.isInflow ? "transfer in" : "transfer out") : (entry.isInflow ? "income" : "expense"),
                            account: book.accounts[entry.accountID]?.name ?? "", category: book.categories[info.categoryID]?.name,
                            merchant: book.merchants[info.merchantID]?.name, tags: tags.isEmpty ? nil : tags)
            }))
        }
    }

    private func ids(_ names: [String], _ what: String, _ options: [(id: String, name: String)]) throws -> Set<String> {
        var result: Set<String> = []
        for name in names {
            let matches = options.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            guard !matches.isEmpty else {
                let known = options.prefix(100).map(\.name).joined(separator: ", ")
                throw LedgerError("There is no \(what) named \"\(name)\". " + (options.isEmpty ? "The user has none." : "These exist: \(known)."))
            }
            result.formUnion(matches.map(\.id))
        }
        return result
    }

    // MARK: Helpers

    private func answer(_ body: () throws -> String) -> String {
        do { return try body() } catch { return json(["error": error.localizedDescription]) }
    }

    private func json(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private func day(_ text: String) throws -> Day {
        guard let day = Day(iso: text) else { throw LedgerError("\"\(text)\" is not a date in the form YYYY-MM-DD.") }
        return day
    }

    private func span(_ start: String, _ end: String) throws -> DaySpan {
        let span = DaySpan(try day(start), try day(end))
        guard span.start <= span.end else { throw LedgerError("The start date is after the end date.") }
        return span
    }

    private func money(_ amount: Decimal, _ currency: String? = nil) -> String { MoneyFormat.string(amount, currency ?? book.currency) }
    private func percent(_ value: Double) -> String { String(format: "%.1f%%", value) }
}
