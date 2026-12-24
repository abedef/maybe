import Foundation

// MARK: Balance sheet

public struct BalanceSheet: Sendable {
    public struct Line: Identifiable, Sendable {
        public let account: Account
        /// In the account's own currency.
        public let balance: Decimal
        /// In the book's currency.
        public let converted: Decimal
        public var id: String { account.id }
    }

    public struct Group: Identifiable, Sendable {
        public let kind: AccountKind
        public let lines: [Line]
        /// Percent of all assets, or of all liabilities.
        public let weight: Double
        public var total: Decimal { lines.reduce(0) { $0 + $1.converted } }
        public var id: String { kind.id }
    }

    public struct Side: Sendable {
        public let classification: Classification
        public let groups: [Group]
        public let total: Decimal
    }

    public let assets: Side
    public let liabilities: Side
    public var netWorth: Decimal { assets.total - liabilities.total }
}

extension Snapshot {
    public var balanceSheet: BalanceSheet {
        let lines = book.sortedAccounts.filter(\.isActive).map { account in
            let balance = currentBalance(account.id)
            return BalanceSheet.Line(account: account, balance: balance,
                                     converted: rates.convert(balance, from: account.currency, to: book.currency, on: today))
        }
        func side(_ classification: Classification) -> BalanceSheet.Side {
            let own = lines.filter { $0.account.classification == classification }
            let total = own.reduce(Decimal(0)) { $0 + $1.converted }
            let groups = AccountKind.allCases.compactMap { kind -> BalanceSheet.Group? in
                let members = own.filter { $0.account.kind == kind }
                guard !members.isEmpty else { return nil }
                let sum = members.reduce(Decimal(0)) { $0 + $1.converted }
                return BalanceSheet.Group(kind: kind, lines: members, weight: total == 0 ? 0 : (sum / total * 100).double)
            }
            return BalanceSheet.Side(classification: classification, groups: groups, total: total)
        }
        return BalanceSheet(assets: side(.asset), liabilities: side(.liability))
    }

    // MARK: Charts

    public struct Point: Identifiable, Equatable, Sendable {
        public let day: Day
        public let value: Decimal
        public var id: Int { day.number }
    }

    public enum BalanceView: Sendable { case total, cash, holdings }

    /// Net value of the accounts on each day of the span, in `currency`: assets minus liabilities.
    /// Long spans get one point a week, always ending on the last day.
    public func series(accountIDs: [String], currency: String, span: DaySpan, view: BalanceView = .total) -> [Point] {
        let step = span.count > 366 ? 7 : 1
        var days = stride(from: span.start.number, through: span.end.number, by: step).map(Day.init(number:))
        if let last = days.last, last != span.end { days.append(span.end) }
        let accounts = accountIDs.compactMap { book.accounts[$0] }

        return days.map { Point(day: $0, value: netValue(of: accounts, in: currency, on: $0, view: view)) }
    }

    /// Assets minus liabilities at the end of one day.
    func netValue(of accounts: [Account], in currency: String, on day: Day, view: BalanceView = .total) -> Decimal {
        var sum: Decimal = 0
        for account in accounts {
            guard let balance = balance(accountID: account.id, on: day) else { continue }
            let value: Decimal
            switch view {
            case .total: value = balance.end
            case .cash: value = balance.endCash
            case .holdings: value = account.isAsset ? balance.endNonCash : 0
            }
            let converted = rates.convert(value, from: account.currency, to: currency, on: day)
            sum += account.isAsset ? converted : -converted
        }
        return sum
    }

    public func netWorthSeries(_ span: DaySpan) -> [Point] {
        series(accountIDs: book.accounts.all.filter(\.isActive).map(\.id), currency: book.currency, span: span)
    }

    /// One account in its own currency. A debt is shown as a positive amount owed.
    public func accountSeries(_ account: Account, span: DaySpan, view: BalanceView = .total) -> [Point] {
        let points = series(accountIDs: [account.id], currency: account.currency, span: span, view: view)
        return account.isAsset ? points : points.map { Point(day: $0.day, value: -$0.value) }
    }

    // MARK: Income statement

    /// Transactions that count as income or spending, from active accounts only.
    public func reportable(_ span: DaySpan? = nil) -> [Entry] {
        var result: [Entry] = []
        for account in book.accounts.all where account.isActive {
            for entry in entries[account.id] ?? [] {
                guard let info = entry.transaction, info.kind.countsInReports, !entry.excluded, span?.contains(entry.date) ?? true else { continue }
                result.append(entry)
            }
        }
        return result
    }

    public func inBookCurrency(_ entry: Entry) -> Decimal {
        rates.convert(entry.amount, from: entry.currency, to: book.currency, on: entry.date)
    }

    public var incomeStatement: IncomeStatement { IncomeStatement(self) }
}

public struct IncomeStatement: Sendable {
    public struct CategoryTotal: Identifiable, Sendable {
        public let category: Category
        /// Includes subcategories.
        public let total: Decimal
        /// Percent of the period's income or spending.
        public let weight: Double
        public var id: String { category.id }
    }

    public struct PeriodTotal: Sendable {
        public let total: Decimal
        /// Every category, parents and subcategories alike, including "Uncategorized".
        public let categories: [CategoryTotal]

        public func total(for categoryID: String) -> Decimal { categories.first { $0.id == categoryID }?.total ?? 0 }

        /// Top-level categories with something in them, largest first.
        public var topLevel: [CategoryTotal] {
            categories.filter { $0.category.parentID == nil && $0.total != 0 }.sorted { $0.total > $1.total }
        }
    }

    public enum Interval: Sendable { case week, month }

    private let snapshot: Snapshot
    init(_ snapshot: Snapshot) { self.snapshot = snapshot }

    public func total(_ flow: Category.Flow, in span: DaySpan? = nil) -> PeriodTotal {
        var sums: [String: Decimal] = [:]
        var grand: Decimal = 0
        for entry in snapshot.reportable(span) where entry.isInflow == (flow == .income) {
            let amount = abs(snapshot.inBookCurrency(entry))
            sums[knownCategory(entry), default: 0] += amount
            grand += amount
        }
        let all = Array(snapshot.book.categories.all)
        let totals = (all + [.uncategorized]).map { category -> CategoryTotal in
            let children = all.filter { $0.parentID == category.id }
            let total = children.reduce(sums[category.id] ?? 0) { $0 + (sums[$1.id] ?? 0) }
            return CategoryTotal(category: category, total: total, weight: grand == 0 ? 0 : (total / grand * 100).double)
        }
        return PeriodTotal(total: grand, categories: totals)
    }

    private func knownCategory(_ entry: Entry) -> String {
        snapshot.book.categories[entry.transaction?.categoryID]?.id ?? Category.uncategorizedID
    }

    /// Totals of each week or month that had any activity, oldest first, per category.
    /// The key nil holds the totals over all categories. A parent leaves out its subcategories unless asked.
    public func intervalTotals(_ flow: Category.Flow, interval: Interval = .month, includingSubcategories: Bool = false) -> [String?: [Decimal]] {
        var sums: [String?: [Day: Decimal]] = [:]
        for entry in snapshot.reportable() where entry.isInflow == (flow == .income) {
            let bucket = interval == .month ? entry.date.startOfMonth : entry.date.startOfWeek
            let amount = abs(snapshot.inBookCurrency(entry))
            sums[nil, default: [:]][bucket, default: 0] += amount
            let id = knownCategory(entry)
            sums[id, default: [:]][bucket, default: 0] += amount
            if includingSubcategories, let parentID = snapshot.book.categories[id]?.parentID {
                sums[parentID, default: [:]][bucket, default: 0] += amount
            }
        }
        return sums.mapValues { buckets in buckets.sorted { $0.key < $1.key }.map { $0.value } }
    }

    /// Averages cover only the weeks or months that had activity, and a category's own transactions
    /// without its subcategories.
    public func median(_ flow: Category.Flow, interval: Interval = .month, categoryID: String? = nil) -> Decimal {
        IncomeStatement.median(intervalTotals(flow, interval: interval)[categoryID] ?? [])
    }

    public func average(_ flow: Category.Flow, interval: Interval = .month, categoryID: String? = nil) -> Decimal {
        IncomeStatement.average(intervalTotals(flow, interval: interval)[categoryID] ?? [])
    }

    static func median(_ values: [Decimal]) -> Decimal {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    static func average(_ values: [Decimal]) -> Decimal {
        values.isEmpty ? 0 : values.reduce(0, +) / Decimal(values.count)
    }
}

// MARK: Budgets

/// A month's budget compared with what really happened.
public struct BudgetReport: Sendable {
    public struct Line: Identifiable, Sendable {
        public let category: Category
        public let budgeted: Decimal
        public let actual: Decimal
        public let median: Decimal
        public let average: Decimal
        public var id: String { category.id }
        public var available: Decimal { budgeted - actual }
        /// Share of the budget used, in percent.
        public var percentSpent: Double { budgeted > 0 ? (actual / budgeted * 100).double : 0 }
    }

    public struct Group: Identifiable, Sendable {
        public let parent: Line
        public let children: [Line]
        public var id: String { parent.id }
    }

    public let budget: Budget
    public let groups: [Group]
    /// What is left of the budget after the categories, against uncategorized spending.
    public let uncategorized: Line
    public let actualSpending: Decimal
    public let actualIncome: Decimal
    public let medianSpending: Decimal
    public let medianIncome: Decimal

    public var isSetUp: Bool { budget.spending != nil }
    public var budgeted: Decimal { budget.spending ?? 0 }
    public var allocated: Decimal { groups.reduce(0) { $0 + $1.parent.budgeted } }
    public var availableToAllocate: Decimal { budgeted - allocated }
    public var availableToSpend: Decimal { budgeted - actualSpending }
    public var percentSpent: Double { budgeted > 0 ? (actualSpending / budgeted * 100).double : 0 }
    public var allocationsAreValid: Bool { isSetUp && availableToAllocate >= 0 && allocated > 0 }
    public var remainingIncome: Decimal { (budget.expectedIncome ?? 0) - actualIncome }
}

extension Snapshot {
    /// Budgets go back two years, or to the first entry if that is earlier, and no further than this month.
    public func isValidBudgetMonth(_ month: Day) -> Bool {
        let start = month.startOfMonth
        let oldest = entries.values.compactMap { $0.first?.date }.min() ?? today
        return start >= min(today.adding(years: -2).startOfMonth, oldest.startOfMonth) && start <= today.startOfMonth
    }

    public func budgetReport(month: Day) -> BudgetReport {
        let month = month.startOfMonth
        let budget = book.budgets[month.description] ?? Budget(month: month, currency: book.currency)
        let statement = incomeStatement
        let spending = statement.total(.expense, in: .month(of: month))
        let income = statement.total(.income, in: .month(of: month))

        let monthly = statement.intervalTotals(.expense, includingSubcategories: true)

        func line(_ category: Category, budgeted: Decimal) -> BudgetReport.Line {
            let months = monthly[category.id] ?? []
            return BudgetReport.Line(category: category, budgeted: budgeted, actual: spending.total(for: category.id),
                                     median: IncomeStatement.median(months), average: IncomeStatement.average(months))
        }
        let categories = book.sortedCategories.filter { $0.flow == .expense }
        let groups = categories.filter { $0.parentID == nil }.map { parent in
            BudgetReport.Group(parent: line(parent, budgeted: budget.allocations[parent.id] ?? 0),
                               children: categories.filter { $0.parentID == parent.id }.map { line($0, budgeted: budget.allocations[$0.id] ?? 0) })
        }
        let allocated = groups.reduce(Decimal(0)) { $0 + $1.parent.budgeted }
        return BudgetReport(budget: budget, groups: groups,
                            uncategorized: line(.uncategorized, budgeted: max((budget.spending ?? 0) - allocated, 0)),
                            actualSpending: spending.total, actualIncome: income.total,
                            medianSpending: IncomeStatement.median(monthly[nil] ?? []), medianIncome: statement.median(.income))
    }
}

extension Book {
    /// Sets one category's amount. A parent always covers its subcategories, so raising a
    /// subcategory raises the parent, and a parent can't go below the sum of its subcategories.
    public mutating func allocate(_ amount: Decimal, to categoryID: String, month: Day) {
        guard let category = categories[categoryID] else { return }
        var budget = budgets[month.startOfMonth.description] ?? Budget(month: month, currency: currency)
        func childSum(_ parentID: String) -> Decimal {
            categories.all.filter { $0.parentID == parentID }.reduce(0) { $0 + (budget.allocations[$1.id] ?? 0) }
        }
        budget.allocations[categoryID] = max(amount, 0)
        if let parentID = category.parentID {
            budget.allocations[parentID] = max(budget.allocations[parentID] ?? 0, childSum(parentID))
        } else {
            budget.allocations[categoryID] = max(amount, childSum(categoryID), 0)
        }
        budgets.put(budget)
    }
}

// MARK: Search

public struct TransactionFilter: Equatable, Sendable {
    public enum FlowType: String, CaseIterable, Sendable { case income, expense, transfer }
    public enum AmountTest: String, CaseIterable, Sendable { case equal, less, greater }

    public var text = ""
    public var types: Set<FlowType> = []
    public var accountIDs: Set<String> = []
    /// `Category.uncategorizedID` finds transactions without a category.
    public var categoryIDs: Set<String> = []
    public var merchantIDs: Set<String> = []
    public var tagIDs: Set<String> = []
    public var start: Day?
    public var end: Day?
    public var amount: Decimal?
    public var amountTest: AmountTest = .equal

    public init() {}

    public var isEmpty: Bool { self == TransactionFilter() }

    /// Turns every filter off, and keeps the search text.
    public mutating func clear() {
        let text = text
        self = TransactionFilter()
        self.text = text
    }

    /// How many kinds of filter are on, leaving out the search text.
    public var activeCount: Int {
        [!types.isEmpty, !accountIDs.isEmpty, !categoryIDs.isEmpty, !merchantIDs.isEmpty, !tagIDs.isEmpty,
         start != nil || end != nil, amount != nil].filter { $0 }.count
    }

    func matches(_ entry: Entry, _ info: TransactionInfo, book: Book) -> Bool {
        if !text.isEmpty && !entry.mentions(text, book: book) { return false }
        if !types.isEmpty {
            let type: FlowType = info.kind.isTransfer ? .transfer : (entry.isInflow ? .income : .expense)
            guard types.contains(type) else { return false }
        }
        if !accountIDs.isEmpty && !accountIDs.contains(entry.accountID) { return false }
        if !categoryIDs.isEmpty {
            if let id = info.categoryID {
                guard categoryIDs.contains(id) else { return false }
            } else {
                guard categoryIDs.contains(Category.uncategorizedID), info.kind != .fundsMovement, info.kind != .cardPayment else { return false }
            }
        }
        if !merchantIDs.isEmpty {
            guard let id = info.merchantID, merchantIDs.contains(id) else { return false }
        }
        if !tagIDs.isEmpty && tagIDs.isDisjoint(with: info.tagIDs) { return false }
        if let start, entry.date < start { return false }
        if let end, entry.date > end { return false }
        if let amount {
            let size = abs(entry.amount), wanted = abs(amount)
            switch amountTest {
            case .equal: guard abs(size - wanted) <= Decimal(1) / 100 else { return false }
            case .less: guard size < wanted else { return false }
            case .greater: guard size > wanted else { return false }
            }
        }
        return true
    }
}

public struct TransactionSearchResult: Sendable {
    /// Newest first.
    public let entries: [Entry]
    public let income: Decimal
    public let expenses: Decimal
}

extension Entry {
    /// Looks in the name and notes, and in the names of the merchant and security.
    func mentions(_ text: String, book: Book) -> Bool {
        let security = book.securities[trade?.securityID]
        return [name, notes, book.merchants[transaction?.merchantID]?.name, security?.ticker, security?.name]
            .contains { $0?.localizedCaseInsensitiveContains(text) ?? false }
    }
}

extension Snapshot {
    /// Everything in one account that mentions the text, newest first. Empty text finds all of it.
    public func entries(accountID: String, matching text: String) -> [Entry] {
        let text = text.trimmingCharacters(in: .whitespaces)
        return (entries[accountID] ?? []).reversed().filter { text.isEmpty || $0.mentions(text, book: book) }
    }

    /// An account's trades of one security, newest first.
    public func trades(accountID: String, securityID: String) -> [Entry] {
        (entries[accountID] ?? []).reversed().filter { $0.trade?.securityID == securityID }
    }

    public func search(_ filter: TransactionFilter) -> TransactionSearchResult {
        var found: [Entry] = []
        for account in book.accounts.all where account.isActive {
            found += (entries[account.id] ?? []).filter { entry in entry.transaction.map { filter.matches(entry, $0, book: book) } ?? false }
        }
        found.sort { ($0.date.number, $0.createdAt, $0.id) > ($1.date.number, $1.createdAt, $1.id) }
        return totals(found)
    }

    /// Transfers between own accounts are neither income nor spending. Loan payments are spending.
    func totals(_ entries: [Entry]) -> TransactionSearchResult {
        var income: Decimal = 0, expenses: Decimal = 0
        for entry in entries {
            guard let kind = entry.transaction?.kind, kind != .fundsMovement, kind != .cardPayment else { continue }
            let amount = abs(inBookCurrency(entry))
            if entry.isInflow { income += amount } else { expenses += amount }
        }
        return TransactionSearchResult(entries: entries, income: income, expenses: expenses)
    }
}
