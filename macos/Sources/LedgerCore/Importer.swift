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
        case date, amount, moneyOut, moneyIn, name, account, category, tags, notes, currency, ticker, quantity, price, type
        public var id: String { rawValue }

        public func label(_ kind: Kind) -> String {
            switch self {
            case .type: return kind == .accounts ? "Account type" : "Inflow/outflow"
            case .amount: return kind == .accounts ? "Balance" : "Amount"
            case .moneyOut: return "Money out"
            case .moneyIn: return "Money in"
            default: return rawValue.capitalized
            }
        }

        /// Header names seen in bank, broker, Mint and Maybe exports.
        fileprivate func aliases(_ kind: Kind) -> [String] {
            switch self {
            case .date: return ["date", "transaction date", "posted date", "posting date", "trade date"]
            // Next to transactions, a balance is what was left in the account.
            case .amount: return kind == .accounts ? ["amount", "balance", "value"] : ["amount", "transaction amount", "value"]
            case .moneyOut: return ["debit", "debits", "withdrawal", "withdrawals", "money out", "funds out", "paid out"]
            case .moneyIn: return ["credit", "credits", "deposit", "deposits", "money in", "funds in", "paid in"]
            case .name: return ["name", "description", "payee", "merchant", "transaction details", "details", "memo"]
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

    /// A row that seems to be in the account already.
    public struct Duplicate: Equatable, Sendable {
        public let entryID: String
        /// Sure enough to leave the row out unless the user says otherwise.
        public let isCertain: Bool
    }

    public static let maxRows = 10_000

    public let kind: Kind
    public let fileName: String
    public let separator: Character
    public let headers: [String]
    private let cells: [[String]]
    /// The bank whose format this is. Its columns need no setup.
    public private(set) var bank: String?
    /// Whether the columns were set up as in an earlier import of a file like this one.
    public private(set) var isRemembered = false
    /// What a bank's file says about its accounts, by their key in the account column.
    public private(set) var fileAccounts: [String: FileAccount] = [:]
    /// Things the user should know before importing.
    public private(set) var warnings: [String] = []
    /// By row. Filled in by `findDuplicates`.
    public private(set) var duplicates: [Int: Duplicate] = [:]
    /// Rows the bank has not made final.
    public private(set) var pending: Set<Int> = []
    /// Rows of 0.00, such as the lines RBC adds for an installment plan. They move no money.
    public private(set) var empty: Set<Int> = []
    private var autoSkipped: Set<Int> = []
    private let setupID: String?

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

    /// Reads a CSV file. A bank's own format is recognized, unless `recognizesBanks` is off; otherwise the columns
    /// are set up as in `setups`, or guessed from the header line.
    public init(kind: Kind, fileName: String, text: String, separator: Character? = nil, book: Book,
                setups: [ImportSetup] = [], recognizesBanks: Bool = true) throws {
        // Counted over a few lines, because some banks write a title above the header.
        let firstLines = text.split(whereSeparator: \.isNewline).prefix(5)
        func occurrences(_ c: Character) -> Int { firstLines.reduce(0) { $0 + $1.reduce(0) { $0 + ($1 == c ? 1 : 0) } } }
        let candidates: [Character] = [",", ";", "\t"]
        let separator = separator ?? candidates.max { occurrences($0) < occurrences($1) } ?? ","
        var rows = CSV.parse(text, separator: separator)
        func checkSize(_ count: Int) throws {
            guard count > 0 else { throw LedgerError("The file has no rows under its header line.") }
            guard count <= ImportDraft.maxRows else { throw LedgerError("A file can have \(ImportDraft.maxRows) rows at most. Split it up.") }
        }

        if kind == .transactions, recognizesBanks, let table = BankFormats.read(rows) {
            try checkSize(table.lines.count)
            self.init(kind: kind, fileName: fileName, bank: table.bank, lines: table.lines, book: book)
            return
        }

        // A first line with a date in it is already data.
        let hasHeader = !(rows.first ?? []).contains { cell in DateFormat.allCases.contains { $0.parse(cell) != nil } }
        try checkSize(rows.count - (hasHeader ? 1 : 0))
        let headers = hasHeader ? rows.removeFirst() : (1...(rows.map(\.count).max() ?? 1)).map { "Column \($0)" }
        let names = headers.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " *")) }
        self.init(kind: kind, fileName: fileName, separator: separator, headers: headers, cells: rows,
                  setupID: ([kind.rawValue, String(separator)] + names).joined(separator: "|"), book: book)
        for column in ImportDraft.columns(for: kind) {
            if let index = column.aliases(kind).lazy.compactMap({ names.firstIndex(of: $0) }).first { columns[column] = index }
        }
        if columns[.amount] != nil || columns[.moneyOut] == nil || columns[.moneyIn] == nil {
            columns[.moneyOut] = nil
            columns[.moneyIn] = nil
        }
        // A type column decides the direction only once the user says which value means inflow.
        dateFormat = DateFormat.detect(self.rows.map { $0[.date] }) ?? .mdySlash
        if let setup = setups.first(where: { $0.id == setupID }) { use(setup) }
        suggestTargets(book)
    }

    /// Takes over a statement that was read from another kind of file, such as a PDF.
    public init(fileName: String, statement: Statement, book: Book) throws {
        guard !statement.lines.isEmpty else { throw LedgerError("No transactions were found in \(fileName).") }
        guard statement.lines.count <= ImportDraft.maxRows else { throw LedgerError("A file can have \(ImportDraft.maxRows) rows at most.") }
        let account = FileAccount(bank: statement.bank, number: statement.accountNumber, kind: statement.accountKind, currency: statement.currency,
                                  openingBalance: statement.openingBalance, openingDate: statement.openingDate)
        let lines = statement.lines.map {
            BankFormats.Table.Line(date: $0.date.description, amount: (-$0.amount).plain, name: $0.name, notes: $0.notes, account: account,
                                   currency: statement.currency ?? "")
        }
        self.init(kind: .transactions, fileName: fileName, bank: statement.bank ?? "Statement", lines: lines, book: book)
        warnings = statement.warnings
    }

    private init(kind: Kind, fileName: String, bank: String, lines: [BankFormats.Table.Line], book: Book) {
        let columns: [Column] = [.date, .amount, .name, .notes, .account, .currency]
        self.init(kind: kind, fileName: fileName, separator: ",", headers: columns.map { $0.label(kind) },
                  cells: lines.map { [$0.date, $0.amount, $0.name, $0.notes, $0.account.name, $0.currency] }, setupID: nil, book: book)
        self.bank = bank
        for (index, column) in columns.enumerated() { self.columns[column] = index }
        dateFormat = .ymdDash
        fileAccounts = Dictionary(lines.map { ($0.account.name, $0.account) }) { first, _ in first }
        for (key, account) in fileAccounts { accountKinds[key] = account.kind ?? .depository }
        pending = Set(lines.indices.filter { lines[$0].isPending })
        empty = Set(lines.indices.filter { Decimal(plain: lines[$0].amount) == 0 })
        skipped = pending.union(empty)
        suggestTargets(book)
    }

    private init(kind: Kind, fileName: String, separator: Character, headers: [String], cells: [[String]], setupID: String?, book: Book) {
        self.kind = kind
        self.fileName = fileName
        self.separator = separator
        self.headers = headers
        self.cells = cells
        self.setupID = setupID
        defaultCurrency = book.currency
    }

    // MARK: Remembering the setup

    /// How the columns are set up, to use again for the next file like this. nil when a bank's format needs none.
    public var setup: ImportSetup? {
        setupID.map {
            ImportSetup(id: $0, columns: Dictionary(uniqueKeysWithValues: columns.map { ($0.key.rawValue, $0.value) }), dateFormat: dateFormat.rawValue,
                        numberFormat: numberFormat.rawValue, inflowsArePositive: inflowsArePositive, inflowTypeValue: inflowTypeValue,
                        currency: defaultCurrency)
        }
    }

    private mutating func use(_ setup: ImportSetup) {
        columns = Dictionary(uniqueKeysWithValues: setup.columns.compactMap { name, index in
            Column(rawValue: name).flatMap { headers.indices.contains(index) ? ($0, index) : nil }
        })
        numberFormat = NumberFormat(rawValue: setup.numberFormat) ?? numberFormat
        inflowsArePositive = setup.inflowsArePositive
        inflowTypeValue = setup.inflowTypeValue
        defaultCurrency = setup.currency
        // The remembered format settles dates that can be read two ways, but not ones it can't read.
        let dates = rows.map { $0[.date] }.filter { !$0.isEmpty }
        if let format = DateFormat(rawValue: setup.dateFormat), dates.allSatisfy({ format.parse($0) != nil }) {
            dateFormat = format
        } else {
            dateFormat = DateFormat.detect(dates) ?? dateFormat
        }
        isRemembered = missingColumns.isEmpty
    }

    public static func columns(for kind: Kind) -> [Column] {
        switch kind {
        case .transactions: return [.date, .amount, .moneyOut, .moneyIn, .name, .account, .category, .tags, .notes, .currency, .type]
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

    /// Whether the file has money out and money in side by side instead of one amount.
    public var hasTwoAmounts: Bool { kind == .transactions && columns[.amount] == nil && (columns[.moneyOut] != nil || columns[.moneyIn] != nil) }

    private var neededColumns: [Column] { ImportDraft.requiredColumns(for: kind).filter { $0 != .amount || !hasTwoAmounts } }
    public var missingColumns: [Column] { neededColumns.filter { columns[$0] == nil } }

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
        for column in neededColumns where row[column].isEmpty { problems[column] = "is missing" }
        if hasTwoAmounts && row[.moneyOut].isEmpty && row[.moneyIn].isEmpty { problems[columns[.moneyOut] == nil ? .moneyIn : .moneyOut] = "is missing" }
        if ImportDraft.columns(for: kind).contains(.date), !row[.date].isEmpty {
            if let day = dateFormat.parse(row[.date]) {
                if day > today { problems[.date] = "is in the future" }
                if day <= today.adding(years: -30) { problems[.date] = "is more than 30 years ago" }
            } else {
                problems[.date] = "is not in the format \(dateFormat.rawValue)"
            }
        }
        for column in [Column.amount, .moneyOut, .moneyIn, .quantity, .price] where !row[column].isEmpty && numberFormat.parse(row[column]) == nil {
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
        for key in accountKeys where accountTargets[key] == nil {
            if let file = fileAccounts[key] {
                accountTargets[key] = knownAccount(file, key, book).map { .existing($0) } ?? Target.none
            } else {
                accountTargets[key] = key.isEmpty ? Target.none : find(key, accounts)
            }
        }
        let categories = book.sortedCategories.map { (id: $0.id, name: $0.name) }
        for key in categoryKeys where categoryTargets[key] == nil { categoryTargets[key] = find(key, categories) }
        let tags = book.sortedTags.map { (id: $0.id, name: $0.name) }
        for key in tagKeys where tagTargets[key] == nil { tagTargets[key] = find(key, tags) }
        for key in accountKindKeys where accountKinds[key] == nil { accountKinds[key] = ImportDraft.guessKind(key) }
    }

    /// Puts rows that don't say which account they are from in the one the user was looking at. A file that
    /// names its accounts, or that was imported into another one before, goes by that.
    public mutating func preferAccount(_ id: String?, _ book: Book) {
        guard let account = book.accounts[id], kind != .accounts, kind != .trades || account.kind.balanceType == .investment else { return }
        if bank == nil {
            if columns[.account] == nil { accountID = account.id }
        } else if unresolvedAccounts.count == 1 && accountKeys.count == 1 {
            accountTargets[accountKeys[0]] = .existing(account.id)
        }
    }

    /// The account an earlier import put these rows in. A file that doesn't tell its accounts apart goes by
    /// the transactions it shares with an account, because the wrong account is worse than a question.
    private func knownAccount(_ file: FileAccount, _ key: String, _ book: Book) -> String? {
        if let identity = file.identity, let account = book.sortedAccounts.first(where: { $0.statementNumbers.contains(identity) }) { return account.id }
        let keys = Set(rows.filter { $0[.account] == key }.compactMap { row in matchKey(row) })
        var shared: [String: Set<MatchKey>] = [:]
        for entry in book.entries.all where entry.transaction != nil {
            let match = MatchKey(date: entry.date, amount: entry.amount)
            if keys.contains(match) { shared[entry.accountID, default: []].insert(match) }
        }
        let ranked = shared.sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }
        // One match can be chance, and so can two accounts that match equally well.
        guard let best = ranked.first, best.value.count >= min(3, keys.count), ranked.count == 1 || ranked[1].value.count < best.value.count else { return nil }
        return best.key
    }

    private struct MatchKey: Hashable {
        let date: Day
        let amount: Decimal
    }

    private func matchKey(_ row: Row) -> MatchKey? {
        guard let date = dateFormat.parse(row[.date]), let amount = signedAmount(row) else { return nil }
        return MatchKey(date: date, amount: amount.rounded(4))
    }

    // MARK: Duplicates

    static let duplicateWindow = 3

    /// Finds the rows that are in their account already and skips them. Call it again when the accounts or
    /// columns change; rows the user turned back on stay on.
    ///
    /// Each transaction accounts for one row, so two equal purchases on one day stay two. The date can be a few
    /// days off, because a card has both a transaction and a posting date, and a CSV and a PDF can differ in which they give.
    public mutating func findDuplicates(in book: Book) {
        duplicates = [:]
        if kind == .transactions || kind == .mint {
            var open: [String: [Entry]] = [:]
            var incoming: [(row: Row, bucket: String, date: Day)] = []
            for row in rows where !pending.contains(row.id) && !empty.contains(row.id) {
                guard let id = accountID ?? existingAccount(row[.account]), let account = book.accounts[id], let key = matchKey(row) else { continue }
                let currency = row[.currency].isEmpty ? account.currency : row[.currency].uppercased()
                incoming.append((row, ImportDraft.bucket(id, currency, key.amount), key.date))
            }
            let wanted = Set(incoming.map(\.bucket))
            for entry in book.entries.all.sorted(by: { ($0.date, $0.createdAt, $0.id) < ($1.date, $1.createdAt, $1.id) })
            where entry.transaction != nil {
                let bucket = ImportDraft.bucket(entry.accountID, entry.currency, entry.amount)
                if wanted.contains(bucket) { open[bucket, default: []].append(entry) }
            }
            let isPDF = ImportDraft.isPDF(fileName)
            /// Pairs what is still unpaired, nearest dates first.
            func pair(within days: ClosedRange<Int>, isCertain: Bool, _ matches: (Row, Entry) -> Bool) {
                for distance in days {
                    for (row, bucket, date) in incoming where duplicates[row.id] == nil {
                        guard let index = open[bucket]?.firstIndex(where: { abs($0.date.number - date.number) == distance && matches(row, $0) }),
                              let entry = open[bucket]?.remove(at: index) else { continue }
                        duplicates[row.id] = Duplicate(entryID: entry.id, isCertain: isCertain)
                    }
                }
            }
            pair(within: 0...0, isCertain: true) { ImportDraft.isSimilar($0[.name], $1.name) }
            pair(within: 0...0, isCertain: true) { _, _ in true }
            pair(within: 1...ImportDraft.duplicateWindow, isCertain: true) { row, entry in
                if ImportDraft.isSimilar(row[.name], entry.name) { return true }
                // A PDF and a CSV word the same transaction differently.
                return book.imports[entry.importID].map { ImportDraft.isPDF($0.fileName) != isPDF } ?? false
            }
            // A transfer side added by hand has the date of the other account and a name of the app's own.
            let linked = Set(book.transfers.all.flatMap { [$0.inflowID, $0.outflowID] })
            pair(within: 1...Book.transferWindow, isCertain: true) { _, entry in entry.importID == nil && linked.contains(entry.id) }
            pair(within: 1...ImportDraft.duplicateWindow, isCertain: false) { _, _ in true }
        }
        let certain = Set(duplicates.filter { $0.value.isCertain }.keys)
        let turnedOn = autoSkipped.subtracting(skipped)
        skipped = skipped.subtracting(autoSkipped).union(certain.subtracting(turnedOn))
        autoSkipped = certain
    }

    private func existingAccount(_ key: String) -> String? {
        if case .existing(let id)? = accountTargets[key] { return id } else { return nil }
    }

    private static func bucket(_ accountID: String, _ currency: String, _ amount: Decimal) -> String {
        "\(accountID)|\(currency)|\(amount.plain)"
    }

    private static func isPDF(_ fileName: String) -> Bool { fileName.lowercased().hasSuffix(".pdf") }

    static func isSimilar(_ a: String, _ b: String) -> Bool {
        func words(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let a = words(a), b = words(b)
        guard let first = a.first, let second = b.first else { return false }
        if a == b || (first == second && first.count > 3) { return true }
        let one = a.joined(), other = b.joined()
        return min(one.count, other.count) > 3 && (one.contains(other) || other.contains(one))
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
        if includedRows.isEmpty { return duplicates.isEmpty ? "Every row is skipped." : "Everything in this file is in the ledger already." }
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
                let file = fileAccounts[key]
                let accountKind = kind == .trades ? .investment : accountKinds[key] ?? .depository
                let account = Account(name: key, kind: accountKind, subtype: accountKind == file?.kind ? file?.subtype : nil,
                                      currency: file.map { $0.currency ?? "CAD" } ?? defaultCurrency, importID: record.id, createdAt: tick())
                book.accounts.put(account)
                accounts[key] = account
            }
        }
        for (key, account) in accounts {
            guard let identity = fileAccounts[key]?.identity else { continue }
            // The user's latest choice wins.
            book.accounts.updateAll { other in
                if other.id != account.id && other.statementNumbers.contains(identity) { other.statementNumbers.removeAll { $0 == identity } }
                if other.id == account.id && !other.statementNumbers.contains(identity) { other.statementNumbers.append(identity) }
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
            let file = accounts.first { $0.value.id == accountID }.flatMap { fileAccounts[$0.key] }
            if let file, let balance = file.openingBalance, let start = file.openingDate, startsHistory(accountID, start, before: record, book) {
                let first = book.entries.all.filter { $0.accountID == accountID && $0.valuation != .openingAnchor }.map(\.date).min() ?? oldest
                try book.setOpeningBalance(accountID: accountID, balance: balance, date: min(start, first) - 1, today: today)
                book.accounts.update(accountID) { $0.firstStatement = start }
            } else if let opening = book.openingEntry(accountID: accountID) {
                if oldest <= opening.date { book.entries.update(opening.id) { $0.date = oldest - 1 } }
            } else if book.accounts[accountID]?.importID == record.id {
                try book.setOpeningBalance(accountID: accountID, balance: file?.openingBalance ?? 0, date: oldest - 1, today: today)
            }
        }
        book.applyActiveRules(only: Set(added.map(\.id)))
        book.autoMatchTransfers(rates: RateTable(book.rates.all))
        return record
    }

    /// Whether a statement comes before everything else in an account, so that the account starts at its opening balance.
    /// Accounts that the user made by hand keep the opening balance they were given.
    private func startsHistory(_ accountID: String, _ start: Day, before record: ImportRecord, _ book: Book) -> Bool {
        guard let account = book.accounts[accountID], account.importID != nil else { return false }
        // A card statement has purchases from before its period, so the dates of its rows can't tell.
        if let first = account.firstStatement { return start < first }
        return book.entries.all.allSatisfy { $0.accountID != accountID || $0.importID == record.id || $0.valuation != nil || $0.date >= start }
    }

    private func currency(_ row: Row) -> String { row[.currency].isEmpty ? defaultCurrency : row[.currency].uppercased() }

    private func incomeOnly(_ category: String, _ rows: [Row]) -> Bool {
        rows.filter { $0[.category] == category }.allSatisfy { (signedAmount($0) ?? 0) < 0 }
    }

    /// In the book's sign: negative is money in.
    public func signedAmount(_ row: Row) -> Decimal? {
        if hasTwoAmounts {
            guard let out = row[.moneyOut].isEmpty ? 0 : numberFormat.parse(row[.moneyOut]),
                  let into = row[.moneyIn].isEmpty ? 0 : numberFormat.parse(row[.moneyIn]) else { return nil }
            return abs(out) - abs(into)
        }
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

/// The column setup of a finished import, kept for the next file with the same columns.
public struct ImportSetup: Codable, Equatable, Sendable {
    public let id: String
    var columns: [String: Int]
    var dateFormat: String
    var numberFormat: String
    var inflowsArePositive: Bool
    var inflowTypeValue: String?
    var currency: String
}
