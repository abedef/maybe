import Foundation

/// A row that knows its table. Decimals are stored as text so that no digit is ever lost.
protocol Stored: Identifiable, Equatable, Sendable where ID == String {
    static var table: String { get }
    /// Column names other than `id`, in the order of `values`.
    static var columns: [String] { get }
    var values: [SQLValue] { get }
    init(row: Row) throws
}

struct Row {
    let table: String
    let cells: [String: SQLValue]

    private func bad(_ column: String) -> LedgerError { LedgerError("The ledger file has an unreadable value in \(table).\(column).") }

    func optionalText(_ column: String) -> String? {
        if case .text(let text)? = cells[column] { return text } else { return nil }
    }

    func text(_ column: String) throws -> String {
        guard let text = optionalText(column) else { throw bad(column) }
        return text
    }

    func bool(_ column: String) -> Bool { cells[column] == .integer(1) }

    func int(_ column: String) throws -> Int {
        guard case .integer(let number)? = cells[column] else { throw bad(column) }
        return number
    }

    func double(_ column: String) throws -> Double {
        switch cells[column] {
        case .real(let number)?: return number
        case .integer(let number)?: return Double(number)
        default: throw bad(column)
        }
    }

    func optionalDecimal(_ column: String) throws -> Decimal? {
        guard let text = optionalText(column) else { return nil }
        guard let value = Decimal(plain: text) else { throw bad(column) }
        return value
    }

    func decimal(_ column: String) throws -> Decimal {
        guard let value = try optionalDecimal(column) else { throw bad(column) }
        return value
    }

    func optionalDay(_ column: String) throws -> Day? {
        guard let text = optionalText(column) else { return nil }
        guard let day = Day(iso: text) else { throw bad(column) }
        return day
    }

    func day(_ column: String) throws -> Day {
        guard let day = try optionalDay(column) else { throw bad(column) }
        return day
    }

    func value<T: RawRepresentable>(_ column: String, as type: T.Type = T.self) throws -> T where T.RawValue == String {
        guard let value = T(rawValue: try text(column)) else { throw bad(column) }
        return value
    }

    func json<T: Decodable>(_ column: String, as type: T.Type = T.self) throws -> T {
        guard let value = try? JSONDecoder().decode(T.self, from: Data(try text(column).utf8)) else { throw bad(column) }
        return value
    }
}

extension SQLValue {
    static func optional(_ text: String?) -> SQLValue { text.map(SQLValue.text) ?? .null }
    static func decimal(_ value: Decimal) -> SQLValue { .text(value.plain) }
    static func bool(_ value: Bool) -> SQLValue { .integer(value ? 1 : 0) }

    static func json(_ value: some Encodable) -> SQLValue {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        // Only strings, booleans, arrays and dictionaries of them are ever stored this way.
        return .text((try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null")
    }
}

extension Account: Stored {
    static let table = "accounts"
    static let columns = ["name", "kind", "subtype", "currency", "is_active", "details", "import_id", "created_at"]
    var values: [SQLValue] {
        [.text(name), .text(kind.rawValue), .optional(subtype), .text(currency), .bool(isActive), .json(details), .optional(importID), .real(createdAt)]
    }
    init(row: Row) throws {
        try self.init(id: row.text("id"), name: row.text("name"), kind: row.value("kind"), subtype: row.optionalText("subtype"),
                      currency: row.text("currency"), isActive: row.bool("is_active"), details: row.json("details"),
                      importID: row.optionalText("import_id"), createdAt: row.double("created_at"))
    }
}

extension Entry: Stored {
    static let table = "entries"
    static let columns = ["account_id", "type", "date", "name", "amount", "currency", "notes", "excluded", "import_id", "created_at", "locked",
                          "category_id", "merchant_id", "tag_ids", "transaction_kind", "security_id", "quantity", "price", "valuation_kind"]
    var values: [SQLValue] {
        let type: String
        var category = SQLValue.null, merchant = SQLValue.null, tags = SQLValue.null, kind = SQLValue.null
        var security = SQLValue.null, quantity = SQLValue.null, price = SQLValue.null, valuation = SQLValue.null
        switch payload {
        case .transaction(let info):
            type = "transaction"
            category = .optional(info.categoryID)
            merchant = .optional(info.merchantID)
            tags = .json(info.tagIDs)
            kind = .text(info.kind.rawValue)
        case .trade(let info):
            type = "trade"
            security = .text(info.securityID)
            quantity = .decimal(info.quantity)
            price = .decimal(info.price)
        case .valuation(let info):
            type = "valuation"
            valuation = .text(info.rawValue)
        }
        return [.text(accountID), .text(type), .text(date.description), .text(name), .decimal(amount), .text(currency), .text(notes),
                .bool(excluded), .optional(importID), .real(createdAt), .json(locked.map(\.rawValue).sorted()),
                category, merchant, tags, kind, security, quantity, price, valuation]
    }
    init(row: Row) throws {
        let payload: Payload
        switch try row.text("type") {
        case "transaction":
            payload = .transaction(TransactionInfo(categoryID: row.optionalText("category_id"), merchantID: row.optionalText("merchant_id"),
                                                   tagIDs: try row.json("tag_ids"), kind: try row.value("transaction_kind")))
        case "trade":
            payload = .trade(TradeInfo(securityID: try row.text("security_id"), quantity: try row.decimal("quantity"), price: try row.decimal("price")))
        default:
            payload = .valuation(try row.value("valuation_kind"))
        }
        let locked: [String] = try row.json("locked")
        try self.init(id: row.text("id"), accountID: row.text("account_id"), date: row.day("date"), name: row.text("name"),
                      amount: row.decimal("amount"), currency: row.text("currency"), notes: row.text("notes"), excluded: row.bool("excluded"),
                      importID: row.optionalText("import_id"), createdAt: row.double("created_at"),
                      locked: Set(locked.compactMap(LockableField.init(rawValue:))), payload: payload)
    }
}

extension Category: Stored {
    static let table = "categories"
    static let columns = ["name", "color", "icon", "flow", "parent_id"]
    var values: [SQLValue] { [.text(name), .text(colorHex), .text(icon), .text(flow.rawValue), .optional(parentID)] }
    init(row: Row) throws {
        try self.init(id: row.text("id"), name: row.text("name"), colorHex: row.text("color"), icon: row.text("icon"),
                      flow: row.value("flow"), parentID: row.optionalText("parent_id"))
    }
}

extension Tag: Stored {
    static let table = "tags"
    static let columns = ["name", "color"]
    var values: [SQLValue] { [.text(name), .text(colorHex)] }
    init(row: Row) throws { try self.init(id: row.text("id"), name: row.text("name"), colorHex: row.text("color")) }
}

extension Merchant: Stored {
    static let table = "merchants"
    static let columns = ["name", "color"]
    var values: [SQLValue] { [.text(name), .text(colorHex)] }
    init(row: Row) throws { try self.init(id: row.text("id"), name: row.text("name"), colorHex: row.text("color")) }
}

extension Security: Stored {
    static let table = "securities"
    static let columns = ["ticker", "name"]
    var values: [SQLValue] { [.text(ticker), .text(name)] }
    init(row: Row) throws { try self.init(id: row.text("id"), ticker: row.text("ticker"), name: row.text("name")) }
}

extension SecurityPrice: Stored {
    static let table = "security_prices"
    static let columns = ["security_id", "date", "price", "currency", "is_downloaded"]
    var values: [SQLValue] { [.text(securityID), .text(date.description), .decimal(price), .text(currency), .bool(isDownloaded)] }
    init(row: Row) throws {
        try self.init(securityID: row.text("security_id"), date: row.day("date"), price: row.decimal("price"), currency: row.text("currency"),
                      isDownloaded: row.bool("is_downloaded"))
    }
}

extension ExchangeRate: Stored {
    static let table = "exchange_rates"
    static let columns = ["from_currency", "to_currency", "date", "rate"]
    var values: [SQLValue] { [.text(from), .text(to), .text(date.description), .decimal(rate)] }
    init(row: Row) throws {
        try self.init(from: row.text("from_currency"), to: row.text("to_currency"), date: row.day("date"), rate: row.decimal("rate"))
    }
}

extension Transfer: Stored {
    static let table = "transfers"
    static let columns = ["inflow_id", "outflow_id", "status", "notes"]
    var values: [SQLValue] { [.text(inflowID), .text(outflowID), .text(status.rawValue), .text(notes)] }
    init(row: Row) throws {
        try self.init(id: row.text("id"), inflowID: row.text("inflow_id"), outflowID: row.text("outflow_id"),
                      status: row.value("status"), notes: row.text("notes"))
    }
}

extension RejectedTransfer: Stored {
    static let table = "rejected_transfers"
    static let columns = ["inflow_id", "outflow_id"]
    var values: [SQLValue] { [.text(inflowID), .text(outflowID)] }
    init(row: Row) throws { try self.init(inflowID: row.text("inflow_id"), outflowID: row.text("outflow_id")) }
}

extension Rule: Stored {
    static let table = "rules"
    static let columns = ["name", "is_active", "effective_date", "condition_groups", "actions", "created_at"]
    var values: [SQLValue] {
        [.text(name), .bool(isActive), .optional(effectiveDate?.description), .json(groups), .json(actions), .real(createdAt)]
    }
    init(row: Row) throws {
        try self.init(id: row.text("id"), name: row.text("name"), isActive: row.bool("is_active"), effectiveDate: row.optionalDay("effective_date"),
                      groups: row.json("condition_groups"), actions: row.json("actions"), createdAt: row.double("created_at"))
    }
}

extension Budget: Stored {
    static let table = "budgets"
    static let columns = ["month", "currency", "spending", "expected_income", "allocations"]
    var values: [SQLValue] {
        [.text(month.description), .text(currency), .optional(spending?.plain), .optional(expectedIncome?.plain), .json(allocations.mapValues(\.plain))]
    }
    init(row: Row) throws {
        let allocations: [String: String] = try row.json("allocations")
        try self.init(month: row.day("month"), currency: row.text("currency"), spending: row.optionalDecimal("spending"),
                      expectedIncome: row.optionalDecimal("expected_income"), allocations: allocations.compactMapValues { Decimal(plain: $0) })
    }
}

extension ImportRecord: Stored {
    static let table = "imports"
    static let columns = ["kind", "file_name", "row_count", "created_at"]
    var values: [SQLValue] { [.text(kind), .text(fileName), .integer(rowCount), .real(createdAt)] }
    init(row: Row) throws {
        try self.init(id: row.text("id"), kind: row.text("kind"), fileName: row.text("file_name"),
                      rowCount: row.int("row_count"), createdAt: row.double("created_at"))
    }
}

/// The ledger file: one SQLite database.
public final class Store {
    private let database: Database

    /// Each element upgrades the file by one version. Never edit one that has shipped; add another.
    private static let migrations = [
        """
        CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE accounts (id TEXT PRIMARY KEY, name TEXT NOT NULL, kind TEXT NOT NULL, subtype TEXT, currency TEXT NOT NULL,
          is_active INTEGER NOT NULL, details TEXT NOT NULL, import_id TEXT, created_at REAL NOT NULL);
        CREATE TABLE securities (id TEXT PRIMARY KEY, ticker TEXT NOT NULL, name TEXT NOT NULL);
        CREATE TABLE entries (id TEXT PRIMARY KEY,
          account_id TEXT NOT NULL REFERENCES accounts(id) DEFERRABLE INITIALLY DEFERRED,
          type TEXT NOT NULL CHECK (type IN ('transaction', 'trade', 'valuation')),
          date TEXT NOT NULL, name TEXT NOT NULL, amount TEXT NOT NULL, currency TEXT NOT NULL, notes TEXT NOT NULL,
          excluded INTEGER NOT NULL, import_id TEXT, created_at REAL NOT NULL, locked TEXT NOT NULL,
          category_id TEXT, merchant_id TEXT, tag_ids TEXT, transaction_kind TEXT,
          security_id TEXT REFERENCES securities(id) DEFERRABLE INITIALLY DEFERRED, quantity TEXT, price TEXT, valuation_kind TEXT);
        CREATE INDEX entries_account_date ON entries(account_id, date);
        CREATE TABLE categories (id TEXT PRIMARY KEY, name TEXT NOT NULL, color TEXT NOT NULL, icon TEXT NOT NULL, flow TEXT NOT NULL, parent_id TEXT);
        CREATE TABLE tags (id TEXT PRIMARY KEY, name TEXT NOT NULL, color TEXT NOT NULL);
        CREATE TABLE merchants (id TEXT PRIMARY KEY, name TEXT NOT NULL, color TEXT NOT NULL);
        CREATE TABLE security_prices (id TEXT PRIMARY KEY, security_id TEXT NOT NULL, date TEXT NOT NULL, price TEXT NOT NULL, currency TEXT NOT NULL);
        CREATE TABLE exchange_rates (id TEXT PRIMARY KEY, from_currency TEXT NOT NULL, to_currency TEXT NOT NULL, date TEXT NOT NULL, rate TEXT NOT NULL);
        CREATE TABLE transfers (id TEXT PRIMARY KEY,
          inflow_id TEXT NOT NULL UNIQUE REFERENCES entries(id) DEFERRABLE INITIALLY DEFERRED,
          outflow_id TEXT NOT NULL UNIQUE REFERENCES entries(id) DEFERRABLE INITIALLY DEFERRED,
          status TEXT NOT NULL, notes TEXT NOT NULL);
        CREATE TABLE rejected_transfers (id TEXT PRIMARY KEY, inflow_id TEXT NOT NULL, outflow_id TEXT NOT NULL);
        CREATE TABLE rules (id TEXT PRIMARY KEY, name TEXT NOT NULL, is_active INTEGER NOT NULL, effective_date TEXT,
          condition_groups TEXT NOT NULL, actions TEXT NOT NULL, created_at REAL NOT NULL);
        CREATE TABLE budgets (id TEXT PRIMARY KEY, month TEXT NOT NULL, currency TEXT NOT NULL, spending TEXT, expected_income TEXT, allocations TEXT NOT NULL);
        CREATE TABLE imports (id TEXT PRIMARY KEY, kind TEXT NOT NULL, file_name TEXT NOT NULL, row_count INTEGER NOT NULL, created_at REAL NOT NULL);
        """,
        "ALTER TABLE security_prices ADD COLUMN is_downloaded INTEGER NOT NULL DEFAULT 0;",
        "CREATE TABLE chats (id TEXT PRIMARY KEY, title TEXT NOT NULL, messages TEXT NOT NULL, created_at REAL NOT NULL);",
    ]

    /// Opens the file, creating or upgrading it as needed.
    public init(path: String) throws {
        database = try Database(path: path)
        // Not WAL: its side files would outlive the app, and a backup put back next to them would be damaged.
        try database.execute("PRAGMA journal_mode = DELETE; PRAGMA foreign_keys = ON;")
        guard case .integer(let version)? = try database.run("PRAGMA user_version").first?["user_version"] else {
            throw LedgerError("That file is not a ledger.")
        }
        guard version <= Store.migrations.count else {
            throw LedgerError("This ledger was made by a newer version of the app. Update the app to open it.")
        }
        for (index, sql) in Store.migrations.enumerated().dropFirst(version) {
            try database.transaction {
                try database.execute(sql)
                try database.execute("PRAGMA user_version = \(index + 1)")
            }
        }
    }

    /// nil when the file is new and holds no book yet.
    public func load() throws -> Book? {
        guard case .text(let currency)? = try database.run("SELECT value FROM settings WHERE key = 'currency'").first?["value"] else { return nil }
        var book = Book(currency: currency)
        book.accounts = try read()
        book.entries = try read()
        book.categories = try read()
        book.tags = try read()
        book.merchants = try read()
        book.securities = try read()
        book.prices = try read()
        book.rates = try read()
        book.transfers = try read()
        book.rejectedTransfers = try read()
        book.rules = try read()
        book.budgets = try read()
        book.imports = try read()
        return book
    }

    func read<T: Stored>() throws -> Table<T> {
        Table(try database.run("SELECT * FROM \(T.table)").map { try T(row: Row(table: T.table, cells: $0)) })
    }

    /// Writes only the rows that differ, all or nothing.
    public func save(_ book: Book, replacing old: Book?) throws {
        let old = old ?? Book(currency: "")
        try database.transaction {
            if old.currency != book.currency {
                try database.run("INSERT INTO settings (key, value) VALUES ('currency', ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
                                 [.text(book.currency)])
            }
            try write(book.accounts, old.accounts)
            try write(book.securities, old.securities)
            // Transfers first: a changed link must free its unique entry before another takes it.
            try write(book.transfers, old.transfers)
            try write(book.entries, old.entries)
            try write(book.categories, old.categories)
            try write(book.tags, old.tags)
            try write(book.merchants, old.merchants)
            try write(book.prices, old.prices)
            try write(book.rates, old.rates)
            try write(book.rejectedTransfers, old.rejectedTransfers)
            try write(book.rules, old.rules)
            try write(book.budgets, old.budgets)
            try write(book.imports, old.imports)
        }
    }

    func write<T: Stored>(_ new: Table<T>, _ old: Table<T>) throws {
        guard new != old else { return }
        try database.runMany("DELETE FROM \(T.table) WHERE id = ?", old.rows.keys.filter { new[$0] == nil }.map { [.text($0)] })
        let changed = new.all.filter { old[$0.id] != $0 }
        let columns = ["id"] + T.columns
        let sql = """
            INSERT INTO \(T.table) (\(columns.joined(separator: ", "))) VALUES (\(columns.map { _ in "?" }.joined(separator: ", ")))
            ON CONFLICT (id) DO UPDATE SET \(T.columns.map { "\($0) = excluded.\($0)" }.joined(separator: ", "))
            """
        try database.runMany(sql, changed.map { [.text($0.id)] + $0.values })
    }

    /// What the user lets the chat send. Kept apart from the book, so undo never brings a permission back.
    public func sharing() throws -> Sharing {
        guard case .text(let text)? = try database.run("SELECT value FROM settings WHERE key = 'sharing'").first?["value"] else { return Sharing() }
        guard let sharing = try? JSONDecoder().decode(Sharing.self, from: Data(text.utf8)) else {
            throw LedgerError("What you allowed Claude to see could not be read, so you will be asked again.")
        }
        return sharing
    }

    public func save(_ sharing: Sharing) throws {
        try database.run("INSERT INTO settings (key, value) VALUES ('sharing', ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value", [.json(sharing)])
    }

    /// How the user set up the columns of earlier import files. Kept apart from the book, so undoing an import doesn't forget them.
    public func importSetups() throws -> [ImportSetup] {
        guard case .text(let text)? = try database.run("SELECT value FROM settings WHERE key = 'import_setups'").first?["value"] else { return [] }
        return (try? JSONDecoder().decode([ImportSetup].self, from: Data(text.utf8))) ?? []
    }

    /// Replaces an earlier setup for the same kind of file.
    public func save(_ setup: ImportSetup) throws {
        let setups = [setup] + (try importSetups()).filter { $0.id != setup.id }.prefix(49)
        try database.run("INSERT INTO settings (key, value) VALUES ('import_setups', ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value", [.json(setups)])
    }

    /// Writes a complete, compact copy of the ledger to a new file.
    public func backUp(to path: String) throws {
        try database.run("VACUUM INTO ?", [.text(path)])
    }
}
