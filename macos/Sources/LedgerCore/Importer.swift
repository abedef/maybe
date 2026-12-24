import Foundation

/// A CSV file on its way into the book: what its columns mean, which rows are fine, and which
/// accounts, categories and tags its names stand for. Nothing touches the book until `apply`.
public struct ImportDraft: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        case transactions = "Transactions"
        case trades = "Trades"
        case accounts = "Accounts"
        case mint = "Mint"
        public var id: String { rawValue }
    }

    public enum Column: String, CaseIterable, Identifiable, Sendable {
        case date, amount, name, account, category, tags, notes, currency, ticker, quantity, price, type
        public var id: String { rawValue }

        public func label(_ kind: Kind) -> String {
            switch self {
            case .type: return kind == .accounts ? "Account type" : "Inflow/outflow"
            case .amount: return kind == .accounts ? "Balance" : "Amount"
            default: return rawValue.capitalized
            }
        }

        /// Header names seen in bank, broker, Mint and Maybe exports.
        fileprivate var aliases: [String] {
            switch self {
            case .date: return ["date", "transaction date", "posted date", "posting date", "trade date"]
            case .amount: return ["amount", "balance", "value"]
            case .name: return ["name", "description", "payee", "merchant", "memo"]
            case .account: return ["account", "account name", "account_name"]
            case .category: return ["category"]
            case .tags: return ["tags", "labels"]
            case .notes: return ["notes", "note"]
            case .currency: return ["currency", "currency code"]
            case .ticker: return ["ticker", "symbol"]
            case .quantity: return ["qty", "quantity", "shares", "units"]
            case .price: return ["price", "unit price", "share price"]
            case .type: return ["transaction type", "account type", "type", "amount_type"]
            }
        }
    }

    /// What a name in the file becomes.
    public enum Target: Hashable, Sendable {
        case create
        case existing(String)
        case none
    }

    public struct Row: Identifiable, Equatable, Sendable {
        public let id: Int
        public var fields: [Column: String]
        public subscript(column: Column) -> String { fields[column] ?? "" }
    }

    public static let maxRows = 10_000

    public let kind: Kind
    public let fileName: String
    public let separator: Character
    public let headers: [String]
    private let cells: [[String]]

    public var columns: [Column: Int] = [:]
    public var dateFormat: DateFormat = .mdySlash
    public var numberFormat: NumberFormat = .commaDot
    /// For trades: whether purchases have a positive quantity.
    public var inflowsArePositive = true
    /// Reads the direction from the type column instead of the amount's sign when set.
    public var inflowTypeValue: String?
    /// All rows go to this account; the account column is ignored.
    public var accountID: String?
    public var defaultCurrency: String
    public var edits: [Int: [Column: String]] = [:]
    public var skipped: Set<Int> = []
    public var accountTargets: [String: Target] = [:]
    public var categoryTargets: [String: Target] = [:]
    public var tagTargets: [String: Target] = [:]
    public var accountKinds: [String: AccountKind] = [:]

    public init(kind: Kind, fileName: String, text: String, separator: Character? = nil, book: Book) throws {
        let firstLine = text.prefix { !$0.isNewline }
        func occurrences(_ c: Character) -> Int { firstLine.reduce(0) { $0 + ($1 == c ? 1 : 0) } }
        let candidates: [Character] = [",", ";", "\t"]
        let separator = separator ?? candidates.max { occurrences($0) < occurrences($1) } ?? ","
        var rows = CSV.parse(text, separator: separator)
        guard rows.count > 1 else { throw LedgerError("The file has no rows under its header line.") }
        guard rows.count - 1 <= ImportDraft.maxRows else { throw LedgerError("A file can have \(ImportDraft.maxRows) rows at most. Split it up.") }
        self.kind = kind
        self.fileName = fileName
        self.separator = separator
        headers = rows.removeFirst()
        cells = rows
        defaultCurrency = book.currency

        let names = headers.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " *")) }
        for column in ImportDraft.columns(for: kind) {
            if let index = column.aliases.lazy.compactMap({ names.firstIndex(of: $0) }).first { columns[column] = index }
        }
        // A type column decides the direction only once the user says which value means inflow.
        dateFormat = DateFormat.detect(self.rows.map { $0[.date] }) ?? .mdySlash
        suggestTargets(book)
    }

    public static func columns(for kind: Kind) -> [Column] {
        switch kind {
        case .transactions: return [.date, .amount, .name, .account, .category, .tags, .notes, .currency, .type]
        case .trades: return [.date, .ticker, .quantity, .price, .name, .account, .currency]
        case .accounts: return [.type, .name, .amount, .currency]
        case .mint: return [.date, .amount, .name, .account, .category, .tags, .notes, .currency, .type]
        }
    }

    public static func requiredColumns(for kind: Kind) -> [Column] {
        switch kind {
        case .transactions: return [.date, .amount]
        case .trades: return [.date, .ticker, .quantity, .price]
        case .accounts: return [.name, .amount]
        case .mint: return [.date, .amount, .type]
        }
    }

    public var missingColumns: [Column] { ImportDraft.requiredColumns(for: kind).filter { columns[$0] == nil } }

    public var rows: [Row] {
        cells.enumerated().map { index, line in
            var fields: [Column: String] = [:]
            for (column, position) in columns where position < line.count { fields[column] = line[position] }
            if let edit = edits[index] { fields.merge(edit) { $1 } }
            return Row(id: index, fields: fields)
        }
    }

    public var includedRows: [Row] { rows.filter { !skipped.contains($0.id) } }

    // MARK: Checking

    public func problems(_ row: Row, today: Day = .today) -> [Column: String] {
        var problems: [Column: String] = [:]
        for column in ImportDraft.requiredColumns(for: kind) where row[column].isEmpty { problems[column] = "is missing" }
        if ImportDraft.columns(for: kind).contains(.date), !row[.date].isEmpty {
            if let day = dateFormat.parse(row[.date]) {
                if day > today { problems[.date] = "is in the future" }
                if day <= today.adding(years: -30) { problems[.date] = "is more than 30 years ago" }
            } else {
                problems[.date] = "is not in the format \(dateFormat.rawValue)"
            }
        }
        for column in [Column.amount, .quantity, .price] where !row[column].isEmpty && numberFormat.parse(row[column]) == nil {
            problems[column] = "is not a number"
        }
        if !row[.currency].isEmpty && Currency.find(row[.currency]) == nil { problems[.currency] = "is not a known currency" }
        return problems
    }

    /// Counts the included rows with problems.
    public func problemCount(today: Day = .today) -> Int {
        includedRows.reduce(0) { $0 + (problems($1, today: today).isEmpty ? 0 : 1) }
    }

    // MARK: Matching names

    private func unique(_ values: [String]) -> [String] { Array(Set(values)).sorted() }
    public var accountKeys: [String] { kind == .accounts || accountID != nil ? [] : unique(includedRows.map { $0[.account] }) }
    public var categoryKeys: [String] { unique(includedRows.map { $0[.category] }).filter { !$0.isEmpty } }
    public var tagKeys: [String] { unique(includedRows.flatMap { ImportDraft.tags($0) }) }
    public var accountKindKeys: [String] { kind == .accounts ? unique(includedRows.map { $0[.type] }) : [] }

    static func tags(_ row: Row) -> [String] {
        row[.tags].split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Fills in targets for names that have none yet: something with the same name if it exists, else a new one.
    /// Rows without an account name need the user to choose.
    public mutating func suggestTargets(_ book: Book) {
        func find(_ key: String, _ options: [(id: String, name: String)]) -> Target {
            options.first { $0.name.caseInsensitiveCompare(key) == .orderedSame }.map { .existing($0.id) } ?? .create
        }
        let accounts = book.sortedAccounts.map { (id: $0.id, name: $0.name) }
        for key in accountKeys where accountTargets[key] == nil { accountTargets[key] = key.isEmpty ? Target.none : find(key, accounts) }
        let categories = book.sortedCategories.map { (id: $0.id, name: $0.name) }
        for key in categoryKeys where categoryTargets[key] == nil { categoryTargets[key] = find(key, categories) }
        let tags = book.sortedTags.map { (id: $0.id, name: $0.name) }
        for key in tagKeys where tagTargets[key] == nil { tagTargets[key] = find(key, tags) }
        for key in accountKindKeys where accountKinds[key] == nil { accountKinds[key] = ImportDraft.guessKind(key) }
    }

    static func guessKind(_ text: String) -> AccountKind? {
        let text = text.lowercased()
        let words: [(String, AccountKind)] = [
            ("credit", .creditCard), ("checking", .depository), ("saving", .depository), ("cash", .depository), ("depository", .depository),
            ("invest", .investment), ("brokerage", .investment), ("401", .investment), ("ira", .investment), ("crypto", .crypto),
            ("mortgage", .loan), ("loan", .loan), ("property", .property), ("house", .property), ("vehicle", .vehicle), ("car", .vehicle),
            ("liability", .otherLiability), ("asset", .otherAsset)]
        return words.first { text.contains($0.0) }?.1
    }

    public var unresolvedAccounts: [String] { accountKeys.filter { (accountTargets[$0] ?? Target.none) == Target.none } }
    public var unresolvedKinds: [String] { accountKindKeys.filter { accountKinds[$0] == nil } }

    /// Why the import can't run yet, or nil when it can.
    public func blocker(today: Day = .today) -> String? {
        if let column = missingColumns.first { return "Choose the column for \(column.label(kind).lowercased())." }
        if includedRows.isEmpty { return "Every row is skipped." }
        let bad = problemCount(today: today)
        if bad > 0 { return "\(bad) \(bad == 1 ? "row needs" : "rows need") fixing." }
        if let name = unresolvedAccounts.first { return name.isEmpty ? "Choose an account for the rows without one." : "Choose an account for \"\(name)\"." }
        if let name = unresolvedKinds.first { return "Choose a type for \"\(name)\"." }
        return nil
    }

    // MARK: Writing

    /// Adds everything to the book under one import record, then runs the rules and the transfer matcher.
    @discardableResult
    public func apply(to book: inout Book, today: Day = .today) throws -> ImportRecord {
        if let blocker = blocker(today: today) { throw LedgerError(blocker) }
        let rows = includedRows
        let record = ImportRecord(kind: kind.rawValue, fileName: fileName, rowCount: rows.count)
        book.imports.put(record)
        // Keeps the rows in file order when they share a date.
        var clock = Date().timeIntervalSince1970
        func tick() -> Double { clock += 0.001; return clock }

        if kind == .accounts {
            for row in rows {
                let accountKind = accountKinds[row[.type]]!
                var balance = numberFormat.parse(row[.amount])!
                // Exports write a debt as a negative balance; here a debt is a positive amount owed.
                if accountKind.classification == .liability { balance = abs(balance) }
                let account = Account(name: row[.name], kind: accountKind, currency: currency(row), importID: record.id, createdAt: tick())
                try book.addAccount(account, openingBalance: balance, today: today)
            }
            return record
        }

        var accounts: [String: Account] = [:]
        for key in accountKeys {
            switch accountTargets[key] {
            case .existing(let id)?:
                guard let account = book.accounts[id] else { throw LedgerError("Choose an account for \"\(key)\".") }
                accounts[key] = account
            default:
                let account = Account(name: key, kind: kind == .trades ? .investment : .depository, currency: defaultCurrency,
                                      importID: record.id, createdAt: tick())
                book.accounts.put(account)
                accounts[key] = account
            }
        }
        let fixedAccount = book.accounts[accountID]
        var categories: [String: String] = [:]
        for key in categoryKeys {
            switch categoryTargets[key] {
            case .existing(let id)?: categories[key] = id
            case .create?:
                let color = Category.palette[categories.count % Category.palette.count]
                let category = Category(name: key, colorHex: color, flow: incomeOnly(key, rows) ? .income : .expense)
                try book.saveCategory(category)
                categories[key] = category.id
            default: break
            }
        }
        var tags: [String: String] = [:]
        for key in tagKeys {
            switch tagTargets[key] {
            case .existing(let id)?: tags[key] = id
            case .create?:
                let tag = Tag(name: key, colorHex: Category.palette[tags.count % Category.palette.count])
                book.tags.put(tag)
                tags[key] = tag.id
            default: break
            }
        }

        var added: [Entry] = []
        for row in rows {
            guard let account = fixedAccount ?? accounts[row[.account]] else { throw LedgerError("Choose an account for every row.") }
            let date = dateFormat.parse(row[.date])!
            let currency = row[.currency].isEmpty ? account.currency : row[.currency].uppercased()
            if kind == .trades {
                guard account.kind.balanceType == .investment else { throw LedgerError("\(account.name) can't hold trades. Choose an investment or crypto account.") }
                let security = try book.security(ticker: row[.ticker])
                let quantity = numberFormat.parse(row[.quantity])! * (inflowsArePositive ? 1 : -1)
                let price = numberFormat.parse(row[.price])!
                let name = row[.name].isEmpty ? "\(quantity < 0 ? "Sell" : "Buy") \(abs(quantity).plain) shares of \(security.ticker)" : row[.name]
                added.append(Entry(accountID: account.id, date: date, name: name, amount: quantity * price, currency: currency,
                                   importID: record.id, createdAt: tick(),
                                   payload: .trade(TradeInfo(securityID: security.id, quantity: quantity, price: price))))
            } else {
                let info = TransactionInfo(categoryID: categories[row[.category]], tagIDs: ImportDraft.tags(row).compactMap { tags[$0] })
                added.append(Entry(accountID: account.id, date: date, name: row[.name].isEmpty ? "Imported item" : row[.name],
                                   amount: signedAmount(row)!, currency: currency, notes: row[.notes],
                                   importID: record.id, createdAt: tick(), payload: .transaction(info)))
            }
        }
        for entry in added { book.entries.put(entry) }

        // Give new accounts an opening balance, and move openings that would hide older rows.
        for (accountID, entries) in Dictionary(grouping: added, by: \.accountID) {
            let oldest = entries.map(\.date).min()!
            if let opening = book.openingEntry(accountID: accountID) {
                if oldest <= opening.date { book.entries.update(opening.id) { $0.date = oldest - 1 } }
            } else if book.accounts[accountID]?.importID == record.id {
                try book.setOpeningBalance(accountID: accountID, balance: 0, date: oldest - 1, today: today)
            }
        }
        book.applyActiveRules(only: Set(added.map(\.id)))
        book.autoMatchTransfers(rates: RateTable(book.rates.all))
        return record
    }

    private func currency(_ row: Row) -> String { row[.currency].isEmpty ? defaultCurrency : row[.currency].uppercased() }

    private func incomeOnly(_ category: String, _ rows: [Row]) -> Bool {
        rows.filter { $0[.category] == category }.allSatisfy { (signedAmount($0) ?? 0) < 0 }
    }

    /// In the book's sign: negative is money in.
    public func signedAmount(_ row: Row) -> Decimal? {
        guard let amount = numberFormat.parse(row[.amount]) else { return nil }
        if kind == .mint {
            // Mint writes every amount without a sign and puts the direction in its own column.
            return row[.type].lowercased() == "credit" ? -abs(amount) : abs(amount)
        }
        if let inflowTypeValue { return row[.type] == inflowTypeValue ? -abs(amount) : abs(amount) }
        return inflowsArePositive ? -amount : amount
    }

    /// Distinct values of the type column, to pick the one that means inflow.
    public var typeValues: [String] { unique(rows.map { $0[.type] }).filter { !$0.isEmpty } }
}
