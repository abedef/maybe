import Foundation

public struct LedgerError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct Table<Row: Identifiable & Equatable & Sendable>: Equatable, Sendable where Row.ID == String {
    public private(set) var rows: [String: Row]

    public init(_ rows: [Row] = []) {
        self.rows = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    }

    public subscript(id: String?) -> Row? { id.flatMap { rows[$0] } }
    public var all: Dictionary<String, Row>.Values { rows.values }
    public var count: Int { rows.count }
    public var isEmpty: Bool { rows.isEmpty }

    public mutating func put(_ row: Row) { rows[row.id] = row }
    public mutating func remove(_ id: String) { rows[id] = nil }

    @discardableResult
    public mutating func update(_ id: String, _ change: (inout Row) -> Void) -> Bool {
        guard var row = rows[id] else { return false }
        change(&row)
        rows[id] = row
        return true
    }

    public mutating func updateAll(_ change: (inout Row) -> Void) {
        for id in Array(rows.keys) { update(id, change) }
    }
}

/// Everything the user has entered. A value type: an edit works on a copy, and the copy
/// replaces the original only once it has been saved. Balances and holdings are not in
/// here because they are always computed from the entries (see `Snapshot`).
public struct Book: Equatable, Sendable {
    public var currency: String
    public var accounts = Table<Account>()
    public var entries = Table<Entry>()
    public var categories = Table<Category>()
    public var tags = Table<Tag>()
    public var merchants = Table<Merchant>()
    public var securities = Table<Security>()
    public var prices = Table<SecurityPrice>()
    public var rates = Table<ExchangeRate>()
    public var transfers = Table<Transfer>()
    public var rejectedTransfers = Table<RejectedTransfer>()
    public var rules = Table<Rule>()
    public var budgets = Table<Budget>()
    public var imports = Table<ImportRecord>()

    public init(currency: String = "USD") { self.currency = currency }

    // MARK: Lookups

    public var sortedAccounts: [Account] {
        accounts.all.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    public var sortedCategories: [Category] {
        categories.all.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    /// Parents by name, each followed by its subcategories.
    public var categoryTree: [Category] {
        let sorted = sortedCategories
        return sorted.filter { $0.parentID == nil }.flatMap { parent in
            [parent] + sorted.filter { $0.parentID == parent.id }
        }
    }

    public var sortedTags: [Tag] { tags.all.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) } }
    public var sortedMerchants: [Merchant] { merchants.all.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) } }
    public var sortedRules: [Rule] { rules.all.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) } }

    public func isVisible(_ entry: Entry) -> Bool { accounts[entry.accountID]?.isActive ?? false }

    public func transfer(for entryID: String) -> Transfer? {
        transfers.all.first { $0.inflowID == entryID || $0.outflowID == entryID }
    }

    // MARK: Accounts

    /// Creates an account with an opening balance entry, dated two years back unless told otherwise.
    @discardableResult
    public mutating func addAccount(_ account: Account, openingBalance: Decimal, openingDate: Day? = nil, today: Day = .today) throws -> Account {
        try validate(account)
        accounts.put(account)
        try setOpeningBalance(accountID: account.id, balance: openingBalance, date: openingDate, today: today)
        return account
    }

    public mutating func updateAccount(_ account: Account) throws {
        guard let old = accounts[account.id] else { throw LedgerError("That account no longer exists.") }
        guard old.currency == account.currency || !entries.all.contains(where: { $0.accountID == account.id && $0.valuation == nil }) else {
            throw LedgerError("The currency can't change once an account has transactions.")
        }
        try validate(account)
        accounts.put(account)
        if old.currency != account.currency || old.kind != account.kind {
            entries.updateAll { entry in
                guard entry.accountID == account.id, let kind = entry.valuation else { return }
                entry.currency = account.currency
                entry.name = account.kind.valuationName(kind)
            }
        }
    }

    private func validate(_ account: Account) throws {
        guard !account.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw LedgerError("Give the account a name.") }
        guard Currency.find(account.currency) != nil else { throw LedgerError("\(account.currency) is not a known currency.") }
    }

    public mutating func deleteAccount(_ id: String) {
        deleteEntries(entries.all.filter { $0.accountID == id }.map(\.id))
        accounts.remove(id)
    }

    public func openingEntry(accountID: String) -> Entry? {
        entries.all.first { $0.accountID == accountID && $0.valuation == .openingAnchor }
    }

    /// Without a date, a new opening balance goes two years back, or the day before the oldest entry if that is earlier.
    public mutating func setOpeningBalance(accountID: String, balance: Decimal, date: Day? = nil, today: Day = .today) throws {
        guard let account = accounts[accountID] else { throw LedgerError("That account no longer exists.") }
        let existing = openingEntry(accountID: accountID)
        let oldest = entries.all.filter { $0.accountID == accountID && $0.id != existing?.id }.map(\.date).min()
        if let date, let oldest, date >= oldest {
            throw LedgerError("The opening balance must be dated before the account's oldest entry (\(oldest)).")
        }
        if var entry = existing {
            entry.amount = balance.rounded(4)
            if let date { entry.date = date }
            entries.put(entry)
        } else {
            let twoYearsAgo = today.adding(years: -2)
            let fallback = oldest.map { min($0 - 1, twoYearsAgo) } ?? twoYearsAgo
            entries.put(Entry(accountID: accountID, date: date ?? fallback, name: account.kind.valuationName(.openingAnchor),
                              amount: balance, currency: account.currency, payload: .valuation(.openingAnchor)))
        }
    }

    /// Records what an account was really worth on a day. A second value on the same day replaces the first.
    public mutating func reconcile(accountID: String, balance: Decimal, date: Day, replacing entryID: String? = nil) throws {
        guard let account = accounts[accountID] else { throw LedgerError("That account no longer exists.") }
        if let opening = openingEntry(accountID: accountID), opening.id != entryID, date < opening.date {
            throw LedgerError("The date must be on or after the opening balance (\(opening.date)).")
        }
        let sameDay = entries.all.first { $0.accountID == accountID && $0.date == date && $0.valuation != nil }
        if let entryID, let sameDay, sameDay.id != entryID {
            throw LedgerError("There is already a balance recorded on \(date).")
        }
        if var entry = entries[entryID] ?? sameDay {
            entry.date = date
            entry.amount = balance.rounded(4)
            entries.put(entry)
        } else {
            entries.put(Entry(accountID: accountID, date: date, name: account.kind.valuationName(.reconciliation),
                              amount: balance, currency: account.currency, payload: .valuation(.reconciliation)))
        }
    }

    /// Whether an account's balance follows from its opening balance and its transactions alone. If it is wrong then,
    /// the opening balance is what needs correcting. A balance recorded later would hide any change to the opening.
    public func followsFromOpening(_ accountID: String) -> Bool {
        accounts[accountID]?.kind.balanceType == .cash && !entries.all.contains { $0.accountID == accountID && $0.valuation == .reconciliation }
    }

    /// Moves every balance of an account by `difference`, by changing what it opened with.
    public mutating func correctOpening(accountID: String, by difference: Decimal, today: Day = .today) throws {
        guard followsFromOpening(accountID) else { throw LedgerError("This account has recorded balances. Change those instead.") }
        try setOpeningBalance(accountID: accountID, balance: (openingEntry(accountID: accountID)?.amount ?? 0) + difference, today: today)
    }

    // MARK: Entries

    /// Adds or replaces an entry after checking it.
    public mutating func saveEntry(_ entry: Entry, today: Day = .today) throws {
        guard let account = accounts[entry.accountID] else { throw LedgerError("Choose an account.") }
        guard !entry.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw LedgerError("Give the entry a name.") }
        guard entry.date > today.adding(years: -30) else { throw LedgerError("Dates can go back 30 years at most.") }
        guard Currency.find(entry.currency) != nil else { throw LedgerError("\(entry.currency) is not a known currency.") }
        if entry.valuation == nil { moveOpening(before: entry.date, accountID: account.id) }
        if let old = entries[entry.id], let transfer = transfer(for: entry.id),
           old.amount != entry.amount || old.date != entry.date || old.accountID != entry.accountID || old.currency != entry.currency {
            entries.put(entry)
            // An edit that breaks the match also breaks the transfer.
            if !isValidTransfer(inflowID: transfer.inflowID, outflowID: transfer.outflowID) { unlinkTransfer(transfer.id) }
            return
        }
        entries.put(entry)
    }

    /// An entry on or before the opening date would be ignored by the balance, so the opening moves back.
    private mutating func moveOpening(before date: Day, accountID: String) {
        guard let opening = openingEntry(accountID: accountID), date <= opening.date else { return }
        entries.update(opening.id) { $0.date = date - 1 }
    }

    /// Moves transactions and trades to one day. Recorded balances stay where they are.
    public mutating func setDate(_ date: Day, of ids: some Sequence<String>, today: Day = .today) throws {
        guard date > today.adding(years: -30) else { throw LedgerError("Dates can go back 30 years at most.") }
        let moved = Set(ids.filter { entries[$0].map { $0.valuation == nil } ?? false })
        for id in moved {
            entries.update(id) { $0.date = date }
            if let accountID = entries[id]?.accountID { moveOpening(before: date, accountID: accountID) }
        }
        // Checked only now, because both sides of a transfer may have moved.
        for transfer in transfers.all where moved.contains(transfer.inflowID) || moved.contains(transfer.outflowID) {
            if !isValidTransfer(inflowID: transfer.inflowID, outflowID: transfer.outflowID) { unlinkTransfer(transfer.id) }
        }
    }

    /// Adds a transaction the way the app does: active rules fill in what the user left open, and a matching
    /// transaction in another account becomes a transfer. `amount` is negative for money in.
    @discardableResult
    public mutating func addTransaction(accountID: String, name: String, amount: Decimal, currency: String? = nil, date: Day, categoryID: String? = nil,
                                        merchantID: String? = nil, tagIDs: [String] = [], notes: String = "", rates: RateTable, today: Day = .today) throws -> Entry {
        guard let account = accounts[accountID] else { throw LedgerError("Choose an account.") }
        var locked: Set<LockableField> = [.name]
        if categoryID != nil { locked.insert(.category) }
        if merchantID != nil { locked.insert(.merchant) }
        if !tagIDs.isEmpty { locked.insert(.tags) }
        let entry = Entry(accountID: accountID, date: date, name: name, amount: amount, currency: currency ?? account.currency, notes: notes, locked: locked,
                          payload: .transaction(TransactionInfo(categoryID: categoryID, merchantID: merchantID, tagIDs: tagIDs)))
        try saveEntry(entry, today: today)
        applyActiveRules(only: [entry.id])
        autoMatchTransfers(rates: rates)
        return entries[entry.id] ?? entry
    }

    /// Saves a user's edit and locks what changed, so rules leave it alone from now on.
    public mutating func saveUserEdit(_ edited: Entry, today: Day = .today) throws {
        var entry = edited
        let old = entries[entry.id]
        let was = old?.transaction ?? TransactionInfo()
        if old == nil || old?.name != entry.name { entry.locked.insert(.name) }
        if let now = entry.transaction {
            if was.categoryID != now.categoryID { entry.locked.insert(.category) }
            if was.merchantID != now.merchantID { entry.locked.insert(.merchant) }
            if was.tagIDs != now.tagIDs { entry.locked.insert(.tags) }
        }
        try saveEntry(entry, today: today)
    }

    /// Deleting one side of a transfer turns the other side back into an ordinary transaction.
    public mutating func deleteEntries(_ ids: [String]) {
        let set = Set(ids)
        for transfer in transfers.all where set.contains(transfer.inflowID) || set.contains(transfer.outflowID) {
            unlinkTransfer(transfer.id)
        }
        for rejected in rejectedTransfers.all where set.contains(rejected.inflowID) || set.contains(rejected.outflowID) {
            rejectedTransfers.remove(rejected.id)
        }
        for id in ids { entries.remove(id) }
    }

    /// Finds a security by ticker or creates it.
    public mutating func security(ticker: String) throws -> Security {
        let ticker = ticker.trimmingCharacters(in: .whitespaces).uppercased()
        guard !ticker.isEmpty else { throw LedgerError("Enter a ticker.") }
        if let found = securities.all.first(where: { $0.ticker == ticker }) { return found }
        let created = Security(ticker: ticker)
        securities.put(created)
        return created
    }

    @discardableResult
    public mutating func addTrade(accountID: String, ticker: String, isSale: Bool, quantity: Decimal, price: Decimal,
                                  currency: String? = nil, date: Day, today: Day = .today) throws -> Entry {
        guard let account = accounts[accountID], account.kind.balanceType == .investment else {
            throw LedgerError("Trades need an investment or crypto account.")
        }
        try checkTrade(quantity: quantity, price: price)
        let security = try security(ticker: ticker)
        let signed = isSale ? -quantity : quantity
        let entry = Entry(accountID: accountID, date: date,
                          name: Book.tradeName(signed, security),
                          amount: signed * price, currency: currency ?? account.currency,
                          payload: .trade(TradeInfo(securityID: security.id, quantity: signed, price: price)))
        try saveEntry(entry, today: today)
        return entry
    }

    /// Changes what was traded. The name follows, unless the user has given the trade a name of their own.
    public mutating func editTrade(_ entryID: String, isSale: Bool, quantity: Decimal, price: Decimal, today: Day = .today) throws {
        guard var entry = entries[entryID], let old = entry.trade, let security = securities[old.securityID] else {
            throw LedgerError("That trade no longer exists.")
        }
        try checkTrade(quantity: quantity, price: price)
        let signed = isSale ? -quantity : quantity
        if entry.name == Book.tradeName(old.quantity, security) { entry.name = Book.tradeName(signed, security) }
        entry.amount = (signed * price).rounded(4)
        entry.payload = .trade(TradeInfo(securityID: old.securityID, quantity: signed, price: price))
        try saveEntry(entry, today: today)
    }

    private func checkTrade(quantity: Decimal, price: Decimal) throws {
        guard quantity > 0 else { throw LedgerError("Enter a quantity above zero.") }
        guard price >= 0 else { throw LedgerError("The price can't be negative.") }
    }

    private static func tradeName(_ quantity: Decimal, _ security: Security) -> String {
        "\(quantity < 0 ? "Sell" : "Buy") \(abs(quantity).plain) shares of \(security.ticker)"
    }

    // MARK: Categories, tags, merchants

    public mutating func saveCategory(_ category: Category) throws {
        var category = category
        category.name = category.name.trimmingCharacters(in: .whitespaces)
        guard !category.name.isEmpty else { throw LedgerError("Give the category a name.") }
        guard !categories.all.contains(where: { $0.id != category.id && $0.name == category.name }) else {
            throw LedgerError("There is already a category named \(category.name).")
        }
        let children = categories.all.filter { $0.parentID == category.id }
        if let parentID = category.parentID {
            guard let parent = categories[parentID], parentID != category.id else { throw LedgerError("Choose another parent category.") }
            guard parent.parentID == nil, children.isEmpty else { throw LedgerError("Categories can only be two levels deep.") }
            guard parent.flow == category.flow else { throw LedgerError("A subcategory must be the same type (income or expense) as its parent.") }
            category.colorHex = parent.colorHex
        }
        guard children.allSatisfy({ $0.flow == category.flow }) else {
            throw LedgerError("Its subcategories are a different type (income or expense).")
        }
        categories.put(category)
        for child in children { categories.update(child.id) { $0.colorHex = category.colorHex } }
    }

    /// Moves the category's transactions to `replacement`, or leaves them uncategorized.
    public mutating func deleteCategory(_ id: String, replacement: String? = nil) {
        entries.updateAll { entry in
            guard var info = entry.transaction, info.categoryID == id else { return }
            info.categoryID = replacement
            entry.transaction = info
        }
        categories.updateAll { if $0.parentID == id { $0.parentID = nil } }
        budgets.updateAll { $0.allocations[id] = nil }
        dropRuleActions(.setCategory, value: id)
        categories.remove(id)
    }

    public mutating func deleteTag(_ id: String, replacement: String? = nil) {
        entries.updateAll { entry in
            guard var info = entry.transaction, info.tagIDs.contains(id) else { return }
            info.tagIDs.removeAll { $0 == id || $0 == replacement }
            if let replacement { info.tagIDs.append(replacement) }
            entry.transaction = info
        }
        dropRuleActions(.setTags, value: id)
        tags.remove(id)
    }

    public mutating func deleteMerchant(_ id: String) {
        entries.updateAll { entry in
            guard var info = entry.transaction, info.merchantID == id else { return }
            info.merchantID = nil
            entry.transaction = info
        }
        dropRuleActions(.setMerchant, value: id)
        merchants.remove(id)
    }

    /// A rule whose target is gone can't do anything; one left with no actions is switched off.
    private mutating func dropRuleActions(_ kind: Rule.ActionKind, value: String) {
        rules.updateAll { rule in
            guard rule.actions.contains(where: { $0.kind == kind && $0.value == value }) else { return }
            rule.actions.removeAll { $0.kind == kind && $0.value == value }
            if rule.actions.isEmpty { rule.isActive = false }
        }
    }

    // MARK: Imports

    /// Removes everything an import created: its entries, and its accounts with all their entries.
    public mutating func revertImport(_ id: String) {
        for account in accounts.all where account.importID == id { deleteAccount(account.id) }
        deleteEntries(entries.all.filter { $0.importID == id }.map(\.id))
        imports.remove(id)
    }
}
