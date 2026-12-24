import Foundation

/// What the AI chat can find out about a ledger. Every answer is JSON text, kept short because each one is
/// sent to the model. Nothing here can change the ledger.
///
/// A question that can't be understood comes back as `{"error": …}`, so that the model can correct itself. Such an
/// error goes out without asking the user, so it must never say anything about the ledger, not even that a name is missing.
///
/// Accounts the user keeps private are taken out before anything is worked out, so they are not in any total either.
///
/// Claude may always know which types of account there are, so that it can say what an answer leaves out. It learns the
/// name of an account only where the user has opened it, and otherwise gets a label such as "Savings #2".
public struct Lookup: Sendable {
    public static let pageSize = 50

    private let everything: Snapshot
    private var sharing: Sharing

    public init(_ snapshot: Snapshot, sharing: Sharing) {
        everything = snapshot
        self.sharing = sharing
        self.sharing.number(snapshot.book.accounts.all)
    }

    /// The ledger without the accounts whose `kind` of data is private.
    private func view(_ kind: SharedKind) throws -> View {
        let hidden = Set(everything.book.accounts.all.filter { kind.applies(to: $0) && sharing.choice(SharingScope($0.id, kind)) == .never }.map(\.id))
        guard !hidden.isEmpty else { return View(snapshot: everything, kind: kind, sharing: sharing, leftOut: nil) }
        let labels = everything.book.sortedAccounts.filter { hidden.contains($0.id) }.map(sharing.label).joined(separator: ", ")
        var book = everything.book
        for id in hidden { book.accounts.remove(id) }
        for entry in book.entries.all where hidden.contains(entry.accountID) { book.entries.remove(entry.id) }
        guard !book.accounts.isEmpty else { throw LedgerError("The user does not share this.") }
        return View(snapshot: Snapshot(book: book, today: everything.today, previous: everything), kind: kind, sharing: sharing,
                    leftOut: "Not in here, nor in any total, because the user keeps them private: \(labels).")
    }

    private func answer(_ body: () throws -> LookupAnswer) -> LookupAnswer {
        do { return try body() } catch { return LookupAnswer(unasked: json(["error": error.localizedDescription])) }
    }

    /// Which accounts there are, by type, and what Claude may see of them. This is sent without asking, so it has no
    /// amounts, and names only for accounts that are open.
    public func accountTypes() -> LookupAnswer {
        struct Line: Encodable { var label, type: String, name: String?, open, keptPrivate: [String] }
        struct Answer: Encodable { var accounts: [Line] }
        var scopes: Set<SharingScope> = []
        let lines = everything.book.sortedAccounts.filter(\.isActive).map { account -> Line in
            func kinds(_ choice: SharingChoice) -> [SharedKind] { SharedKind.allCases.filter { $0.applies(to: account) && sharing.choice(SharingScope(account.id, $0)) == choice } }
            let open = kinds(.always)
            scopes.formUnion(open.map { SharingScope(account.id, $0) })
            return Line(label: sharing.label(account), type: account.kind.singularName, name: open.isEmpty ? nil : account.name,
                        open: open.map(\.rawValue), keptPrivate: kinds(.never).map(\.rawValue))
        }
        return LookupAnswer(unasked: json(Answer(accounts: lines)), scopes: scopes)
    }

    public func accounts(includeHistory: Bool) -> LookupAnswer {
        answer {
            let view = try view(.balances)
            return LookupAnswer(view.accounts(includeHistory: includeHistory), .balances, view.book.sortedAccounts)
        }
    }

    public func balanceSheet() -> LookupAnswer {
        answer {
            let view = try view(.balances)
            return LookupAnswer(view.balanceSheet(), .balances, view.activeAccounts)
        }
    }

    public func holdings() -> LookupAnswer {
        answer {
            let view = try view(.holdings)
            return LookupAnswer(view.holdings(), .holdings, view.activeAccounts.filter { SharedKind.holdings.applies(to: $0) })
        }
    }

    public func incomeStatement(start: String, end: String) -> LookupAnswer {
        answer {
            let span = DaySpan(try day(start), try day(end))
            guard span.start <= span.end else { throw LedgerError("The start date is after the end date.") }
            let view = try view(.totals)
            return LookupAnswer(view.incomeStatement(span), .totals, view.activeAccounts)
        }
    }

    /// `month` is any day in the month.
    public func budget(month: String) -> LookupAnswer {
        answer {
            let day = try day(month)
            let view = try view(.totals)
            return LookupAnswer(view.budget(day), .totals, view.activeAccounts)
        }
    }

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

    public func transactions(_ query: TransactionQuery) -> LookupAnswer {
        answer {
            var filter = TransactionFilter()
            filter.text = query.text ?? ""
            filter.start = try query.start.map(day)
            filter.end = try query.end.map(day)
            filter.types = Set(try query.types.map { name in
                guard let type = TransactionFilter.FlowType(rawValue: name.lowercased()) else { throw LedgerError("Unknown type \"\(name)\". Use income, expense or transfer.") }
                return type
            })
            guard query.page >= 1 else { throw LedgerError("Pages start at 1.") }
            let view = try view(.transactions)
            let book = view.book
            var unknown: [String] = []
            func ids(_ names: [String], _ options: [(id: String, name: String)]) -> Set<String> {
                Set(names.flatMap { name -> [String] in
                    let matches = options.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.id)
                    if matches.isEmpty { unknown.append(name) }
                    return matches
                })
            }
            filter.accountIDs = ids(query.accounts, view.activeAccounts.flatMap { [($0.id, $0.name), ($0.id, sharing.label($0))] })
            filter.merchantIDs = ids(query.merchants, book.sortedMerchants.map { ($0.id, $0.name) })
            filter.tagIDs = ids(query.tags, book.sortedTags.map { ($0.id, $0.name) })
            let chosen = ids(query.categories, [(Category.uncategorizedID, "Uncategorized")] + book.sortedCategories.map { ($0.id, $0.name) })
            filter.categoryIDs = chosen.union(book.categories.all.filter { $0.parentID.map(chosen.contains) ?? false }.map(\.id))

            // An unknown name would drop its filter and match far too much, so the answer is empty and says why.
            var found = unknown.isEmpty ? view.snapshot.search(filter) : view.snapshot.totals([])
            if query.minimumAmount != nil || query.maximumAmount != nil {
                found = view.snapshot.totals(found.entries.filter { entry in
                    let size = abs(entry.amount)
                    return size >= query.minimumAmount ?? 0 && size <= query.maximumAmount ?? size
                })
            }
            let entries = query.oldestFirst ? found.entries.reversed() : found.entries
            let searched = filter.accountIDs.isEmpty ? view.activeAccounts : view.activeAccounts.filter { filter.accountIDs.contains($0.id) }
            let open = Set(searched.filter(view.isOpen).map(\.id))
            let hidden = everything.book.accounts.all.filter { !open.contains($0.id) && !$0.name.isEmpty }.sorted { $0.name.count > $1.name.count }
            let rows = entries.dropFirst((query.page - 1) * Lookup.pageSize).prefix(Lookup.pageSize).map { entry -> LookupAnswer.Row in
                let line = view.line(entry)
                return LookupAnswer.Row(id: entry.id, accountID: entry.accountID, line: hiding(hidden, in: line, of: entry), text: json(line))
            }
            let page = TransactionPage(totalResults: entries.count, page: query.page,
                                       totalPages: max(1, (entries.count + Lookup.pageSize - 1) / Lookup.pageSize),
                                       totalIncome: view.money(found.income), totalExpenses: view.money(found.expenses),
                                       unknownNames: unknown.isEmpty ? nil : unknown, transactions: rows.map(\.line), leftOut: view.leftOut)
            let matches = sharing.rowCount == 0 ? [] : entries.map { (id: $0.id, accountID: $0.accountID, text: json(view.line($0))) }
            return LookupAnswer(text: json(page), kind: .transactions, accounts: searched, rows: rows, matches: matches) { ids in
                json(TransactionPage(transactions: rows.filter { ids.contains($0.id) }.map(\.line),
                                     leftOut: "The user held back some of the matching transactions. What these add up to is not the whole amount."))
            }
        }
    }

    /// Puts labels in place of account names. The app itself names transfers after the account at the other end.
    private func hiding(_ accounts: [Account], in line: TransactionLine, of entry: Entry) -> TransactionLine {
        var line = line
        if let account = accounts.first(where: { $0.id == entry.accountID }) { line.account = sharing.label(account) }
        let start = ["Transfer to ", "Transfer from ", "Payment to ", "Payment from "].first { line.name.hasPrefix($0) }
        guard start != nil || entry.transaction?.kind.isTransfer == true else { return line }
        // The name may be one the account no longer has, so it goes whatever it says.
        if let start, let transfer = everything.book.transfer(for: entry.id),
           let otherEnd = everything.book.entries[transfer.inflowID == entry.id ? transfer.outflowID : transfer.inflowID]?.accountID,
           let account = accounts.first(where: { $0.id == otherEnd }) {
            line.name = start + sharing.label(account)
            return line
        }
        for account in accounts {
            line.name = line.name.replacingOccurrences(of: "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: account.name) + "(?![\\p{L}\\p{N}])",
                                                       with: NSRegularExpression.escapedTemplate(for: sharing.label(account)),
                                                       options: [.regularExpression, .caseInsensitive])
        }
        return line
    }

    private func day(_ text: String) throws -> Day {
        guard let day = Day(iso: text) else { throw LedgerError("\"\(text)\" is not a date in the form YYYY-MM-DD.") }
        return day
    }
}

public struct TransactionLine: Encodable, Sendable {
    public var date, name, amount, type, account: String
    public var category, merchant: String?
    public var tags: [String]?
}

private struct TransactionPage: Encodable {
    var totalResults, page, totalPages: Int?
    var totalIncome, totalExpenses: String?
    var unknownNames: [String]?
    var transactions: [TransactionLine]
    var leftOut: String?
}

private func json(_ value: some Encodable) -> String {
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
}

/// The part of a ledger that may be looked at, and the answers worked out from it.
private struct View {
    let snapshot: Snapshot
    let kind: SharedKind
    let sharing: Sharing
    /// Says which accounts were taken out, if any.
    let leftOut: String?

    var book: Book { snapshot.book }
    var activeAccounts: [Account] { book.sortedAccounts.filter(\.isActive) }

    func isOpen(_ account: Account) -> Bool { sharing.choice(SharingScope(account.id, kind)) == .always }
    private func name(_ account: Account) -> String { isOpen(account) ? account.name : sharing.label(account) }

    func money(_ amount: Decimal, _ currency: String? = nil) -> String { MoneyFormat.string(amount, currency ?? book.currency) }
    private func percent(_ value: Double) -> String { String(format: "%.1f%%", value) }

    /// With the real account names.
    func line(_ entry: Entry) -> TransactionLine {
        let info = entry.transaction ?? TransactionInfo()
        let tags = info.tagIDs.compactMap { book.tags[$0]?.name }
        return TransactionLine(date: entry.date.description, name: entry.name, amount: money(abs(entry.amount), entry.currency),
                               type: info.kind.isTransfer ? (entry.isInflow ? "transfer in" : "transfer out") : (entry.isInflow ? "income" : "expense"),
                               account: book.accounts[entry.accountID]?.name ?? "", category: book.categories[info.categoryID]?.name,
                               merchant: book.merchants[info.merchantID]?.name, tags: tags.isEmpty ? nil : tags)
    }

    // MARK: Accounts and net worth

    private struct AccountAnswer: Encodable {
        var name, type, classification, balance, currency: String
        var subtype: String?
        var active: Bool
        var history: [String: String]?
    }

    func accounts(includeHistory: Bool) -> String {
        struct Answer: Encodable { var asOf: String, accounts: [AccountAnswer], leftOut: String? }
        return json(Answer(asOf: snapshot.today.description, accounts: book.sortedAccounts.map { account in
            AccountAnswer(name: name(account), type: account.kind.singularName, classification: account.classification.rawValue,
                          balance: money(snapshot.currentBalance(account.id), account.currency), currency: account.currency,
                          subtype: account.kind.subtypeLabel(account.subtype), active: account.isActive,
                          history: includeHistory ? history([account], in: account.currency) : nil)
        }, leftOut: leftOut))
    }

    func balanceSheet() -> String {
        struct Group: Encodable { var type, total, percent: String }
        struct Side: Encodable { var total: String, groups: [Group], history: [String: String] }
        struct Answer: Encodable {
            var asOf, currency, netWorth, debtToAssetRatio: String
            var netWorthHistory: [String: String]
            var assets, liabilities: Side
            var leftOut: String?
        }
        let sheet = snapshot.balanceSheet
        let active = activeAccounts
        func side(_ side: BalanceSheet.Side) -> Side {
            Side(total: money(side.total), groups: side.groups.map { Group(type: $0.kind.groupName, total: money($0.total), percent: percent($0.weight)) },
                 history: history(active.filter { $0.classification == side.classification }, in: book.currency))
        }
        return json(Answer(asOf: snapshot.today.description, currency: book.currency, netWorth: money(sheet.netWorth),
                           debtToAssetRatio: sheet.assets.total == 0 ? "n/a" : percent((sheet.liabilities.total / sheet.assets.total * 100).double),
                           netWorthHistory: history(active, in: book.currency), assets: side(sheet.assets), liabilities: side(sheet.liabilities), leftOut: leftOut))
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

    func holdings() -> String {
        struct Position: Encodable {
            var account, ticker, quantity, price, value: String
            var name, averageCost, totalReturn, returnPercent: String?
        }
        struct Answer: Encodable { var asOf, note: String, holdings: [Position], leftOut: String? }
        let positions = activeAccounts.flatMap { account in
            snapshot.currentHoldings(account.id).map { holding -> Position in
                let security = book.securities[holding.securityID]
                let cost = snapshot.averageCost(accountID: account.id, securityID: holding.securityID)
                let gain = cost.map { Trend(current: holding.amount, previous: $0 * holding.quantity) }
                return Position(account: name(account), ticker: security?.ticker ?? "?", quantity: holding.quantity.plain,
                                price: money(holding.price, account.currency), value: money(holding.amount, account.currency),
                                name: security.flatMap { $0.name.isEmpty ? nil : $0.name }, averageCost: cost.map { money($0, account.currency) },
                                totalReturn: gain.map { money($0.value, account.currency) }, returnPercent: gain?.percentText)
            }
        }
        return json(Answer(asOf: snapshot.today.description, note: "Each price is the latest one recorded in the app and may be old.", holdings: positions, leftOut: leftOut))
    }

    // MARK: Income, spending and budgets

    func incomeStatement(_ span: DaySpan) -> String {
        struct Line: Encodable { var name, total, percent: String, subcategories: [Line]? }
        struct Flow: Encodable { var total: String, categories: [Line] }
        struct Answer: Encodable {
            var currency, start, end, netIncome, savingsRate: String
            var medianMonthlyIncome, medianMonthlySpending, averageMonthlySpending: String
            var income, spending: Flow
            var leftOut: String?
        }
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
                           averageMonthlySpending: money(statement.average(.expense)), income: flow(income), spending: flow(spending), leftOut: leftOut))
    }

    func budget(_ day: Day) -> String {
        struct Line: Encodable { var category, budgeted, spent, available, usualMonth: String }
        struct Answer: Encodable {
            var month, currency, budgeted, spent, available, actualIncome: String
            var expectedIncome: String?
            var categories: [Line]
            var leftOut: String?
        }
        guard snapshot.isValidBudgetMonth(day), case let report = snapshot.budgetReport(month: day), report.isSetUp else {
            return json(["note": "The user has not set up a budget for that month."])
        }
        let lines = report.groups.flatMap { [$0.parent] + $0.children } + [report.uncategorized]
        return json(Answer(month: String(day.description.prefix(7)), currency: report.budget.currency, budgeted: money(report.budgeted),
                           spent: money(report.actualSpending), available: money(report.availableToSpend), actualIncome: money(report.actualIncome),
                           expectedIncome: report.budget.expectedIncome.map { money($0) },
                           categories: lines.filter { $0.budgeted != 0 || $0.actual != 0 }.map {
                               Line(category: $0.category.name, budgeted: money($0.budgeted), spent: money($0.actual),
                                    available: money($0.available), usualMonth: money($0.median))
                           }, leftOut: leftOut))
    }
}
