import AppIntents
import Foundation
import LedgerCore

// The actions Perhaps offers in Shortcuts, Spotlight and Siri. They take the place of the Rails app's web API:
// read accounts, and find, add, edit and delete transactions. They run inside the app, on its open book.

@MainActor
private func openSnapshot() throws -> Snapshot {
    guard let snapshot = AppModel.shared.snapshot else { throw LedgerError("Open Perhaps and set up your ledger first.") }
    return snapshot
}

private func amount(_ value: Decimal, _ currency: String) -> IntentCurrencyAmount {
    IntentCurrencyAmount(amount: value, currencyCode: currency)
}

// MARK: Accounts

struct AccountEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Account"
    static let defaultQuery = AccountQuery()

    let id: String
    @Property(title: "Name") var name: String
    @Property(title: "Type") var type: String
    @Property(title: "Balance") var balance: IntentCurrencyAmount
    @Property(title: "Is Debt") var isDebt: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(MoneyFormat.string(balance.amount, balance.currencyCode))")
    }

    init(_ account: Account, _ snapshot: Snapshot) {
        id = account.id
        name = account.name
        type = account.kind.singularName
        balance = amount(snapshot.currentBalance(account.id), account.currency)
        isDebt = !account.isAsset
    }
}

struct AccountQuery: EntityStringQuery {
    @MainActor private func active() throws -> [AccountEntity] {
        let snapshot = try openSnapshot()
        return snapshot.book.sortedAccounts.filter(\.isActive).map { AccountEntity($0, snapshot) }
    }

    @MainActor func entities(for identifiers: [String]) async throws -> [AccountEntity] {
        let snapshot = try openSnapshot()
        return identifiers.compactMap { snapshot.book.accounts[$0] }.map { AccountEntity($0, snapshot) }
    }

    @MainActor func entities(matching string: String) async throws -> [AccountEntity] {
        try active().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    @MainActor func suggestedEntities() async throws -> [AccountEntity] { try active() }
}

struct GetAccountsIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Accounts"
    static let description = IntentDescription("Gets your active accounts with their balances.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[AccountEntity]> {
        .result(value: try await AccountQuery().suggestedEntities())
    }
}

struct GetNetWorthIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Net Worth"
    static let description = IntentDescription("Gets what you own minus what you owe, in your main currency.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentCurrencyAmount> & ProvidesDialog {
        let snapshot = try openSnapshot()
        let netWorth = snapshot.balanceSheet.netWorth, currency = snapshot.book.currency
        return .result(value: amount(netWorth, currency), dialog: "Your net worth is \(MoneyFormat.string(netWorth, currency)).")
    }
}

// MARK: Categories

struct CategoryEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Category"
    static let defaultQuery = CategoryQuery()

    let id: String
    @Property(title: "Name") var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ category: LedgerCore.Category) {
        id = category.id
        name = category.name
    }
}

struct CategoryQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [CategoryEntity] {
        let book = try openSnapshot().book
        return identifiers.compactMap { book.categories[$0] }.map(CategoryEntity.init)
    }

    @MainActor func entities(matching string: String) async throws -> [CategoryEntity] {
        try await suggestedEntities().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    @MainActor func suggestedEntities() async throws -> [CategoryEntity] {
        try openSnapshot().book.categoryTree.map(CategoryEntity.init)
    }
}

// MARK: Transactions

enum TransactionDirection: String, AppEnum {
    case expense, income

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Transaction Type"
    static let caseDisplayRepresentations: [TransactionDirection: DisplayRepresentation] = [.expense: "Expense", .income: "Income"]

    /// Money in is negative in the ledger.
    func signed(_ amount: Decimal) -> Decimal { self == .income ? -abs(amount) : abs(amount) }
}

struct TransactionEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Transaction"
    static let defaultQuery = TransactionQuery()

    let id: String
    @Property(title: "Name") var name: String
    /// Always positive; `direction` says which way the money went.
    @Property(title: "Amount") var amount: IntentCurrencyAmount
    @Property(title: "Type") var direction: TransactionDirection
    @Property(title: "Is Transfer") var isTransfer: Bool
    @Property(title: "Date") var date: Date
    @Property(title: "Account") var account: String
    @Property(title: "Category") var category: String?
    @Property(title: "Merchant") var merchant: String?
    @Property(title: "Tags") var tags: [String]
    @Property(title: "Notes") var notes: String

    var displayRepresentation: DisplayRepresentation {
        let money = MoneyFormat.string(amount.amount, amount.currencyCode)
        return DisplayRepresentation(title: "\(name)", subtitle: "\(direction == .income ? "+" : "-")\(money), \(Day(date).medium), \(account)")
    }

    /// nil for trades and balance entries.
    init?(_ entry: Entry, _ book: Book) {
        guard let info = entry.transaction else { return nil }
        id = entry.id
        name = entry.name
        amount = Perhaps.amount(abs(entry.amount), entry.currency)
        direction = entry.isInflow ? .income : .expense
        isTransfer = info.kind.isTransfer
        date = entry.date.date
        account = book.accounts[entry.accountID]?.name ?? ""
        category = book.categories[info.categoryID]?.name
        merchant = book.merchants[info.merchantID]?.name
        tags = info.tagIDs.compactMap { book.tags[$0]?.name }
        notes = entry.notes
    }
}

struct TransactionQuery: EntityStringQuery {
    @MainActor private func search(_ text: String) throws -> [TransactionEntity] {
        let snapshot = try openSnapshot()
        var filter = TransactionFilter()
        filter.text = text
        return snapshot.search(filter).entries.prefix(50).compactMap { TransactionEntity($0, snapshot.book) }
    }

    @MainActor func entities(for identifiers: [String]) async throws -> [TransactionEntity] {
        let book = try openSnapshot().book
        return identifiers.compactMap { book.entries[$0] }.compactMap { TransactionEntity($0, book) }
    }

    @MainActor func entities(matching string: String) async throws -> [TransactionEntity] { try search(string) }
    @MainActor func suggestedEntities() async throws -> [TransactionEntity] { try search("") }
}

struct FindTransactionsIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Transactions"
    static let description = IntentDescription("Finds transactions in your active accounts, newest first.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Search", description: "Looks in names, notes and merchants.") var text: String?
    @Parameter(title: "Type") var direction: TransactionDirection?
    @Parameter(title: "Account") var account: AccountEntity?
    @Parameter(title: "Category") var category: CategoryEntity?
    @Parameter(title: "From", kind: .date) var start: Date?
    @Parameter(title: "To", kind: .date) var end: Date?
    @Parameter(title: "Limit", default: 25, inclusiveRange: (1, 1000)) var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Find transactions matching \(\.$text)") {
            \.$direction
            \.$account
            \.$category
            \.$start
            \.$end
            \.$limit
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[TransactionEntity]> {
        let snapshot = try openSnapshot()
        var filter = TransactionFilter()
        filter.text = text ?? ""
        if let account { filter.accountIDs = [account.id] }
        if let category { filter.categoryIDs = [category.id] }
        filter.start = start.map { Day($0) }
        filter.end = end.map { Day($0) }
        // Like the web API, the type goes by the sign alone, so transfers are included.
        let found = snapshot.search(filter).entries.filter { entry in direction.map { ($0 == .income) == entry.isInflow } ?? true }
        return .result(value: found.prefix(limit).compactMap { TransactionEntity($0, snapshot.book) })
    }
}

struct AddTransactionIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Transaction"
    static let description = IntentDescription("Adds an expense or income to an account. Your rules run on it.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Type", default: .expense) var direction: TransactionDirection
    @Parameter(title: "Amount") var amount: IntentCurrencyAmount
    @Parameter(title: "Name") var name: String
    @Parameter(title: "Account") var account: AccountEntity
    @Parameter(title: "Date", description: "Today if left empty.", kind: .date) var date: Date?
    @Parameter(title: "Category") var category: CategoryEntity?
    @Parameter(title: "Notes") var notes: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$direction) of \(\.$amount) for \(\.$name) to \(\.$account)") {
            \.$date
            \.$category
            \.$notes
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<TransactionEntity> & ProvidesDialog {
        let snapshot = try openSnapshot()
        guard amount.amount != 0 else { throw LedgerError("Enter an amount above zero.") }
        var added: Entry?
        try AppModel.shared.change("Add Transaction") { book in
            added = try book.addTransaction(accountID: account.id, name: name, amount: direction.signed(amount.amount), currency: amount.currencyCode,
                                            date: date.map { Day($0) } ?? .today, categoryID: category?.id, notes: notes ?? "", rates: snapshot.rates)
        }
        AppModel.shared.updateRates()
        guard let added, let entity = TransactionEntity(added, try openSnapshot().book) else { throw LedgerError("The transaction could not be added.") }
        return .result(value: entity, dialog: "Added \(added.name), \(MoneyFormat.string(abs(added.amount), added.currency)).")
    }
}

struct EditTransactionIntent: AppIntent {
    static let title: LocalizedStringResource = "Edit Transaction"
    static let description = IntentDescription("Changes a transaction. Anything left empty stays as it is.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Transaction") var transaction: TransactionEntity
    @Parameter(title: "Name") var name: String?
    @Parameter(title: "Amount") var amount: IntentCurrencyAmount?
    @Parameter(title: "Type") var direction: TransactionDirection?
    @Parameter(title: "Date", kind: .date) var date: Date?
    @Parameter(title: "Category") var category: CategoryEntity?
    @Parameter(title: "Notes") var notes: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Edit \(\.$transaction)") {
            \.$name
            \.$amount
            \.$direction
            \.$date
            \.$category
            \.$notes
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<TransactionEntity> {
        let id = transaction.id
        try AppModel.shared.change("Edit Transaction") { book in
            guard var entry = book.entries[id], var info = entry.transaction else { throw LedgerError("That transaction no longer exists.") }
            if let name { entry.name = name }
            if let amount {
                guard amount.amount != 0 else { throw LedgerError("Enter an amount above zero.") }
                entry.amount = entry.isInflow ? -abs(amount.amount).rounded(4) : abs(amount.amount).rounded(4)
                entry.currency = amount.currencyCode
            }
            if let direction { entry.amount = direction.signed(entry.amount) }
            if let date { entry.date = Day(date) }
            if let category { info.categoryID = category.id }
            if let notes { entry.notes = notes }
            entry.transaction = info
            try book.saveUserEdit(entry)
        }
        AppModel.shared.updateRates()
        let book = try openSnapshot().book
        guard let entry = book.entries[id], let entity = TransactionEntity(entry, book) else { throw LedgerError("That transaction no longer exists.") }
        return .result(value: entity)
    }
}

struct DeleteTransactionIntent: AppIntent {
    static let title: LocalizedStringResource = "Delete Transaction"
    static let description = IntentDescription("Deletes a transaction, after asking.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Transaction") var transaction: TransactionEntity

    static var parameterSummary: some ParameterSummary { Summary("Delete \(\.$transaction)") }

    @MainActor func perform() async throws -> some IntentResult {
        let id = transaction.id
        guard try openSnapshot().book.entries[id]?.transaction != nil else { throw LedgerError("That transaction no longer exists.") }
        try await requestConfirmation(result: .result(dialog: "Delete \(transaction.name)?"))
        try AppModel.shared.change("Delete Transaction") { $0.deleteEntries([id]) }
        return .result()
    }
}

struct PerhapsShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddTransactionIntent(), phrases: ["Add a transaction in \(.applicationName)", "Add an expense in \(.applicationName)"],
                    shortTitle: "Add Transaction", systemImageName: "plus.circle")
        AppShortcut(intent: GetNetWorthIntent(), phrases: ["What's my net worth in \(.applicationName)", "Get my \(.applicationName) net worth"],
                    shortTitle: "Net Worth", systemImageName: "chart.line.uptrend.xyaxis")
        AppShortcut(intent: FindTransactionsIntent(), phrases: ["Find transactions in \(.applicationName)"],
                    shortTitle: "Find Transactions", systemImageName: "magnifyingglass")
    }
}
