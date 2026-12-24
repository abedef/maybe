import Foundation

/// Names one row of the book. The table and ID also make up the row's record name in iCloud.
public struct SyncKey: Hashable, Sendable {
    public let table: String
    public let id: String

    /// The one row every ledger has.
    public static let currency = SyncKey(table: "settings", id: "currency")

    public init(table: String, id: String) {
        self.table = table
        self.id = id
    }

    public init?(name: String) {
        guard let colon = name.firstIndex(of: ":") else { return nil }
        self.init(table: String(name[..<colon]), id: String(name[name.index(after: colon)...]))
    }

    public var name: String { "\(table):\(id)" }
}

public typealias SyncFields = [String: SQLValue]

extension SQLValue: Codable {
    // A real number is wrapped, so that 1.0 does not come back as the integer 1.
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let number = try? container.decode(Int.self) {
            self = .integer(number)
        } else if let text = try? container.decode(String.self) {
            self = .text(text)
        } else if let real = try container.decode([String: Double].self)["real"] {
            self = .real(real)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .integer(let number): try container.encode(number)
        case .real(let number): try container.encode(["real": number])
        case .text(let text): try container.encode(text)
        }
    }
}

// MARK: The book as rows

private protocol SyncTable {
    var name: String { get }
    func ids(_ book: Book) -> [String]
    func fields(_ id: String, _ book: Book) -> SyncFields?
    /// Throws when this version of the app can't read the row.
    func put(_ id: String, _ fields: SyncFields, _ book: inout Book) throws
    func remove(_ id: String, _ book: inout Book)
    func changed(_ old: Book, _ new: Book) -> [String]
}

private struct TableSync<T: Stored>: SyncTable {
    let path: WritableKeyPath<Book, Table<T>>
    /// Rows this turns down stay on this Mac.
    let isSynced: (T) -> Bool

    init(_ path: WritableKeyPath<Book, Table<T>>, where isSynced: @escaping (T) -> Bool = { _ in true }) {
        self.path = path
        self.isSynced = isSynced
    }

    var name: String { T.table }
    func ids(_ book: Book) -> [String] { book[keyPath: path].all.filter(isSynced).map(\.id) }
    func fields(_ id: String, _ book: Book) -> SyncFields? {
        book[keyPath: path][id].flatMap { isSynced($0) ? $0 : nil }.map { Dictionary(uniqueKeysWithValues: zip(T.columns, $0.values)) }
    }
    func put(_ id: String, _ fields: SyncFields, _ book: inout Book) throws {
        var cells = fields
        cells["id"] = .text(id)
        let row = try T(row: Row(table: T.table, cells: cells))
        guard row.id == id else { throw LedgerError("A synced row has the wrong ID.") }
        book[keyPath: path].put(row)
    }
    func remove(_ id: String, _ book: inout Book) { book[keyPath: path].remove(id) }
    func changed(_ old: Book, _ new: Book) -> [String] {
        let old = old[keyPath: path], new = new[keyPath: path]
        guard old != new else { return [] }
        return new.all.filter { old[$0.id] != $0 }.map(\.id) + old.rows.keys.filter { new[$0] == nil }
    }
}

private struct CurrencySync: SyncTable {
    let name = "settings"
    func ids(_ book: Book) -> [String] { ["currency"] }
    func fields(_ id: String, _ book: Book) -> SyncFields? { id == "currency" ? ["value": .text(book.currency)] : nil }
    func put(_ id: String, _ fields: SyncFields, _ book: inout Book) throws {
        guard id == "currency", case .text(let code)? = fields["value"], Currency.find(code) != nil else {
            throw LedgerError("A synced setting is unreadable.")
        }
        book.currency = code
    }
    func remove(_ id: String, _ book: inout Book) {}
    func changed(_ old: Book, _ new: Book) -> [String] { old.currency == new.currency ? [] : ["currency"] }
}

/// Rows come after the rows they need. Exchange rates and downloaded prices are left out: every Mac gets its own.
private let syncTables: [any SyncTable] = [
    CurrencySync(), TableSync(\Book.accounts), TableSync(\Book.securities), TableSync(\Book.categories), TableSync(\Book.tags),
    TableSync(\Book.merchants), TableSync(\Book.imports), TableSync(\Book.entries), TableSync(\Book.transfers),
    TableSync(\Book.rejectedTransfers), TableSync(\Book.rules), TableSync(\Book.budgets), TableSync(\Book.prices, where: { !$0.isDownloaded }),
]
private let syncTableOrder = Dictionary(uniqueKeysWithValues: syncTables.enumerated().map { ($1.name, $0) })

private func syncTable(_ name: String) -> (any SyncTable)? { syncTableOrder[name].map { syncTables[$0] } }

// MARK: Merging

enum SyncMerge {
    /// Columns holding a dictionary, whose keys merge one by one.
    private static let dictionaries: Set<String> = ["details", "allocations"]

    /// Three-way merge. `base` is what both sides last agreed on. A field changed on one side takes that
    /// side's value; one changed on both keeps the local value, which is then sent to the other side.
    static func merge(base: SyncFields?, local: SyncFields?, server: SyncFields) -> SyncFields {
        guard let local else { return server }
        // Columns only the server knows were written by a newer version of the app, and are kept.
        var result = server
        for (column, mine) in local {
            guard let theirs = server[column] else { result[column] = mine; continue }
            let old = base?[column]
            if mine == theirs || mine == old { continue }
            if theirs != old, dictionaries.contains(column), let merged = mergeDictionaries(old, mine, theirs) {
                result[column] = merged
            } else {
                result[column] = mine
            }
        }
        // One side changed the quantity and the other the price, so neither side's amount fits both.
        if result["quantity"] != server["quantity"] || result["price"] != server["price"],
           result["quantity"] != local["quantity"] || result["price"] != local["price"],
           case .text(let quantity)? = result["quantity"], case .text(let price)? = result["price"],
           let quantity = Decimal(plain: quantity), let price = Decimal(plain: price) {
            result["amount"] = .decimal((quantity * price).rounded(4))
        }
        return result
    }

    private static func mergeDictionaries(_ base: SQLValue?, _ mine: SQLValue, _ theirs: SQLValue) -> SQLValue? {
        func decode(_ value: SQLValue?) -> [String: String]? {
            guard case .text(let text)? = value else { return nil }
            return try? JSONDecoder().decode([String: String].self, from: Data(text.utf8))
        }
        guard let mine = decode(mine), var result = decode(theirs) else { return nil }
        let base = decode(base) ?? [:]
        for key in Set(mine.keys).union(base.keys) where mine[key] != base[key] { result[key] = mine[key] }
        return .json(result)
    }
}

extension Book {
    /// Restores the rules that two people editing at the same time can break. Every Mac makes the same
    /// choices from the same rows, so they all end up with the same book.
    mutating func repairAfterMerge() {
        for entry in entries.all where accounts[entry.accountID] == nil { entries.remove(entry.id) }
        mergeDuplicateSecurities()
        repairCategories()
        repairTransfers()
    }

    private mutating func mergeDuplicateSecurities() {
        for (_, same) in Dictionary(grouping: securities.all, by: \.ticker) where same.count > 1 {
            let sorted = same.sorted { $0.id < $1.id }
            let kept = sorted[0].id
            let dropped = Set(sorted.dropFirst().map(\.id))
            entries.updateAll { entry in
                guard case .trade(var trade) = entry.payload, dropped.contains(trade.securityID) else { return }
                trade.securityID = kept
                entry.payload = .trade(trade)
            }
            for var price in prices.all.sorted(by: { $0.id < $1.id }) where dropped.contains(price.securityID) {
                prices.remove(price.id)
                price.securityID = kept
                if prices[price.id] == nil { prices.put(price) }
            }
            for id in dropped { securities.remove(id) }
        }
    }

    /// Categories are two levels deep.
    private mutating func repairCategories() {
        for category in sortedCategories {
            guard let parentID = category.parentID else { continue }
            if categories[parentID] == nil || categories[parentID]?.parentID != nil { categories.update(category.id) { $0.parentID = nil } }
        }
    }

    /// Each transaction is in one transfer at most, and only transactions in a transfer count as one.
    private mutating func repairTransfers() {
        var used = Set<String>(), freed = Set<String>()
        for transfer in transfers.all.sorted(by: { ($0.status == .confirmed ? 0 : 1, $0.id) < ($1.status == .confirmed ? 0 : 1, $1.id) }) {
            let sides = [transfer.inflowID, transfer.outflowID]
            let rejected = transfer.status == .pending
                && rejectedTransfers[RejectedTransfer(inflowID: transfer.inflowID, outflowID: transfer.outflowID).id] != nil
            if rejected || !used.isDisjoint(with: sides) || sides.contains(where: { entries[$0]?.transaction == nil }) {
                transfers.remove(transfer.id)
                freed.formUnion(sides)
            } else {
                used.formUnion(sides)
                if let account = accounts[entries[transfer.inflowID]?.accountID] {
                    correctKind(transfer.inflowID, .fundsMovement)
                    correctKind(transfer.outflowID, .outflow(to: account))
                }
            }
        }
        for id in freed.subtracting(used) {
            entries.update(id) { entry in
                guard var info = entry.transaction, info.kind.isTransfer else { return }
                info.kind = .standard
                entry.transaction = info
            }
        }
    }

    private mutating func correctKind(_ entryID: String, _ kind: TransactionKind) {
        guard var info = entries[entryID]?.transaction, !info.kind.isTransfer else { return }
        info.kind = kind
        entries.update(entryID) { $0.transaction = info }
    }
}

// MARK: Sync file

/// What this Mac knows about the copy in iCloud. It has its own file, so a backup of the ledger never
/// carries it. The file can fall behind the ledger, never ahead: merging the same rows twice changes nothing.
public final class SyncFile {
    public struct Incoming: Sendable {
        public let key: SyncKey
        public let fields: SyncFields
        /// CloudKit's own data about the record, needed to change it later.
        public let system: Data

        public init(key: SyncKey, fields: SyncFields, system: Data) {
            self.key = key
            self.fields = fields
            self.system = system
        }
    }

    public enum Change: Equatable, Sendable { case save, delete }

    private struct Known {
        /// The latest version from iCloud. nil once deleted there.
        var server: SyncFields?
        /// The version the local book last took in. Differs from `server` until the next merge.
        var base: SyncFields?
        var system: Data?
    }

    private let database: Database
    private var rows: [SyncKey: Known] = [:]
    /// Stored for `base` when it equals `server`, as it nearly always does, so large ledgers open faster.
    private static let sameAsServer = "="

    public init(path: String) throws {
        database = try Database(path: path)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS rows (name TEXT PRIMARY KEY, server TEXT, base TEXT, system TEXT);
            CREATE TABLE IF NOT EXISTS state (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            """)
        rows = try SyncFile.decode(try database.run("SELECT * FROM rows"))
    }

    /// Reading the JSON takes most of the time it takes to open a large file, so all cores share it.
    private static func decode(_ cells: [[String: SQLValue]]) throws -> [SyncKey: Known] {
        let size = 500
        var parts = [Result<[(SyncKey, Known)], Error>](repeating: .success([]), count: (cells.count + size - 1) / size)
        parts.withUnsafeMutableBufferPointer { buffer in
            // Each pass writes only its own part.
            nonisolated(unsafe) let buffer = buffer
            DispatchQueue.concurrentPerform(iterations: buffer.count) { part in
                buffer[part] = Result { try cells[part * size..<min(cells.count, (part + 1) * size)].compactMap(decode) }
            }
        }
        var rows: [SyncKey: Known] = [:]
        rows.reserveCapacity(cells.count)
        for part in parts { for (key, known) in try part.get() { rows[key] = known } }
        return rows
    }

    private static func decode(_ cells: [String: SQLValue]) throws -> (SyncKey, Known)? {
        let row = Row(table: "rows", cells: cells)
        guard let key = SyncKey(name: try row.text("name")) else { return nil }
        let server: SyncFields? = row.optionalText("server") == nil ? nil : try row.json("server")
        let base: SyncFields?
        switch row.optionalText("base") {
        case nil: base = nil
        case sameAsServer?: base = server
        default: base = try row.json("base")
        }
        return (key, Known(server: server, base: base, system: row.optionalText("system").flatMap { Data(base64Encoded: $0) }))
    }

    // MARK: Settings

    public func value(_ key: String) throws -> String? {
        guard case .text(let text)? = try database.run("SELECT value FROM state WHERE key = ?", [.text(key)]).first?["value"] else { return nil }
        return text
    }

    public func set(_ key: String, _ value: String?) throws {
        if let value {
            try database.run("INSERT INTO state (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value", [.text(key), .text(value)])
        } else {
            try database.run("DELETE FROM state WHERE key = ?", [.text(key)])
        }
    }

    /// Forgets everything, as when sync is turned off.
    public func erase() throws {
        try database.execute("DELETE FROM rows; DELETE FROM state;")
        rows = [:]
    }

    private func write(_ changes: [SyncKey: Known]) throws {
        guard !changes.isEmpty else { return }
        try database.transaction {
            let gone = changes.filter { $0.value.server == nil && $0.value.base == nil }
            try database.runMany("DELETE FROM rows WHERE name = ?", gone.map { [.text($0.key.name)] })
            try database.runMany("""
                INSERT INTO rows (name, server, base, system) VALUES (?, ?, ?, ?)
                ON CONFLICT (name) DO UPDATE SET server = excluded.server, base = excluded.base, system = excluded.system
                """, changes.filter { gone[$0.key] == nil }.map { key, row in
                    [.text(key.name), row.server.map { SQLValue.json($0) } ?? .null, row.base.map { $0 == row.server ? .text(SyncFile.sameAsServer) : SQLValue.json($0) } ?? .null,
                     .optional(row.system?.base64EncodedString())]
                })
        }
        for (key, row) in changes { rows[key] = row.server == nil && row.base == nil ? nil : row }
    }

    // MARK: From iCloud

    public var keysInCloud: Set<SyncKey> { Set(rows.filter { $0.value.server != nil }.keys) }

    public func received(saved: [Incoming] = [], deleted: [SyncKey] = []) throws {
        var changes: [SyncKey: Known] = [:]
        for row in saved {
            var known = changes[row.key] ?? rows[row.key] ?? Known()
            known.server = row.fields
            known.system = row.system
            changes[row.key] = known
        }
        for key in deleted {
            guard var known = changes[key] ?? rows[key] else { continue }
            known.server = nil
            known.system = nil
            changes[key] = known
        }
        try write(changes)
    }

    /// iCloud took a row this Mac sent, so both sides agree on it.
    public func sent(saved: [Incoming] = [], deleted: [SyncKey] = []) throws {
        var changes: [SyncKey: Known] = [:]
        for row in saved { changes[row.key] = Known(server: row.fields, base: row.fields, system: row.system) }
        for key in deleted { changes[key] = Known() }
        try write(changes)
    }

    /// The book with everything new from iCloud worked in. Save it, then pass `merged` to `accept`.
    /// Rows whose account or other side has not arrived yet, or that a newer app wrote, wait for a later merge.
    public func merge(into local: Book) -> (book: Book, merged: [SyncKey]) {
        let open = rows.filter { $0.value.server != $0.value.base }
        guard !open.isEmpty else { return (local, []) }
        var book = local
        var merged: [SyncKey] = []
        for (key, known) in open where known.server == nil {
            // Deleting wins over editing. What depended on the row is cleaned up below.
            if key.table != Security.table { syncTable(key.table)?.remove(key.id, &book) }
            merged.append(key)
        }
        let isChild = { (key: SyncKey) in if case .text? = open[key]?.server?["parent_id"] { true } else { false } }
        for key in SyncFile.sorted(open.filter { $0.value.server != nil }.keys, isChild: isChild) {
            guard let known = open[key], let server = known.server, let table = syncTable(key.table) else { continue }
            // Every book has a currency, so one that never synced is only what a joining Mac starts with.
            let mine = key == .currency && known.base == nil ? nil : table.fields(key.id, book)
            if mine == nil && known.base != nil {
                merged.append(key)
                continue
            }
            let fields = SyncMerge.merge(base: known.base, local: mine, server: server)
            guard SyncFile.hasParents(key, fields, book), (try? table.put(key.id, fields, &book)) != nil else { continue }
            merged.append(key)
        }
        // A security that a local trade still needs stays, and is then sent to iCloud again.
        let traded = Set(book.entries.all.compactMap { $0.trade?.securityID })
        for (key, known) in open where key.table == Security.table && known.server == nil && !traded.contains(key.id) {
            book.securities.remove(key.id)
        }
        book.repairAfterMerge()
        return (book, merged)
    }

    public func accept(_ merged: [SyncKey]) throws {
        try write(Dictionary(uniqueKeysWithValues: merged.compactMap { key in
            rows[key].map { (key, Known(server: $0.server, base: $0.server, system: $0.system)) }
        }))
    }

    private static func hasParents(_ key: SyncKey, _ fields: SyncFields, _ book: Book) -> Bool {
        func text(_ column: String) -> String? { if case .text(let text)? = fields[column] { return text } else { return nil } }
        switch key.table {
        case Category.table:
            return text("parent_id").map { book.categories[$0] != nil } ?? true
        case Entry.table:
            return book.accounts[text("account_id")] != nil && (text("security_id").map { book.securities[$0] != nil } ?? true)
        case Transfer.table:
            return book.entries[text("inflow_id")] != nil && book.entries[text("outflow_id")] != nil
        default:
            return true
        }
    }

    // MARK: To iCloud

    /// What has to be sent for one row, or nil when both sides agree.
    public func pending(_ key: SyncKey, in book: Book) -> Change? {
        guard let table = syncTable(key.table) else { return nil }
        let base = rows[key]?.base
        guard let mine = table.fields(key.id, book) else { return base == nil ? nil : .delete }
        guard let base else { return .save }
        return mine.allSatisfy { base[$0.key] == $0.value } ? nil : .save
    }

    /// Everything still to be sent, in the order to send it.
    public func pending(in book: Book) -> [(key: SyncKey, change: Change)] {
        var keys = Set(rows.keys)
        for table in syncTables { for id in table.ids(book) { keys.insert(SyncKey(table: table.name, id: id)) } }
        return pending(keys, in: book)
    }

    /// What one edit adds to the rows still to be sent.
    public func pending(from old: Book, to new: Book) -> [(key: SyncKey, change: Change)] {
        pending(Set(syncTables.flatMap { table in table.changed(old, new).map { SyncKey(table: table.name, id: $0) } }), in: new)
    }

    public func pending(_ keys: some Collection<SyncKey>, in book: Book) -> [(key: SyncKey, change: Change)] {
        SyncFile.sorted(keys, isChild: { book.categories[$0.id]?.parentID != nil }).compactMap { key in pending(key, in: book).map { (key, $0) } }
    }

    /// The row as it should be stored in iCloud, with CloudKit's data from last time if there is any. nil when
    /// the row is gone, and while iCloud has a version that is not merged yet, which sending would overwrite.
    /// Once `merge` has taken that in, the row shows up as pending again if it still has to be sent.
    public func outgoing(_ key: SyncKey, in book: Book) -> (fields: SyncFields, system: Data?)? {
        guard let mine = syncTable(key.table)?.fields(key.id, book) else { return nil }
        let known = rows[key]
        guard known?.server == known?.base else { return nil }
        return ((known?.server ?? [:]).merging(mine) { _, mine in mine }, known?.system)
    }

    /// Parents first, so another Mac can use what it gets as it comes in.
    private static func sorted(_ keys: some Collection<SyncKey>, isChild: (SyncKey) -> Bool) -> [SyncKey] {
        func rank(_ key: SyncKey) -> (Int, Int, String) {
            (syncTableOrder[key.table] ?? .max, key.table == Category.table && isChild(key) ? 1 : 0, key.id)
        }
        return keys.map { ($0, rank($0)) }.sorted { $0.1 < $1.1 }.map(\.0)
    }
}
