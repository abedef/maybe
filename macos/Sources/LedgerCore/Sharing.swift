import Foundation

/// The kinds of data the chat can send to Claude. Each account has its own choice for each kind.
public enum SharedKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case balances, holdings, totals, transactions

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .balances: return "Balances"
        case .holdings: return "Holdings"
        case .totals: return "Income and spending totals"
        case .transactions: return "Transactions"
        }
    }

    public func applies(to account: Account) -> Bool { self != .holdings || account.kind.balanceType == .investment }
}

public enum SharingChoice: String, Codable, CaseIterable, Sendable { case ask, always, never }

/// One kind of data from one account.
public struct SharingScope: Codable, Hashable, Sendable {
    public var accountID: String
    public var kind: SharedKind

    public init(_ accountID: String, _ kind: SharedKind) {
        self.accountID = accountID
        self.kind = kind
    }
}

/// What the user lets the chat send to Claude. Whatever is not in here has to be asked about.
public struct Sharing: Codable, Equatable, Sendable {
    private struct Setting: Codable, Equatable, Sendable {
        var choice: SharingChoice
        /// When the user last took a permission back.
        var withdrawnAt: Double?
    }

    private struct SharedRow: Codable, Equatable, Sendable {
        var accountID: String
        /// What the row looked like when it was allowed. A row that has changed since is asked about again.
        var text: String
    }

    private var settings: [String: Setting] = [:]
    /// Single transactions that may always be sent, by entry ID.
    private var rows: [String: SharedRow] = [:]
    /// Stands in for the names of accounts that are not open. An account keeps its number, so that old chats stay true.
    private var numbers: [String: Int] = [:]

    public init() {}

    /// Gives every account a number. Returns whether any was new.
    @discardableResult
    public mutating func number(_ accounts: some Sequence<Account>) -> Bool {
        let new = accounts.filter { numbers[$0.id] == nil }.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        for account in new { numbers[account.id] = (numbers.values.max() ?? 0) + 1 }
        return !new.isEmpty
    }

    /// What Claude calls an account whose name it may not see: its type and number, such as "Savings #2".
    public func label(_ account: Account) -> String {
        "\(account.kind.subtypeLabel(account.subtype) ?? account.kind.singularName) #\(numbers[account.id] ?? 0)"
    }

    /// Puts the real names in front of the labels, to show to the user. The result must never be sent.
    public func revealing(_ text: String, _ accounts: some Sequence<Account>) -> String {
        accounts.filter { numbers[$0.id] != nil }.reduce(text) { text, account in
            let label = label(account)
            return text.replacingOccurrences(of: NSRegularExpression.escapedPattern(for: label) + "(?![0-9])",
                                             with: NSRegularExpression.escapedTemplate(for: "\(account.name) (\(label))"),
                                             options: [.regularExpression, .caseInsensitive])
        }
    }

    private func key(_ scope: SharingScope) -> String { "\(scope.accountID)|\(scope.kind.rawValue)" }

    public func choice(_ scope: SharingScope) -> SharingChoice { settings[key(scope)]?.choice ?? .ask }

    public var rowCount: Int { rows.count }

    func allowsRow(id: String, text: String) -> Bool { rows[id]?.text == text }

    /// Returns whether this took any permission back.
    @discardableResult
    public mutating func set(_ choice: SharingChoice, for scopes: some Sequence<SharingScope>, now: Double = Date().timeIntervalSince1970) -> Bool {
        let openness: [SharingChoice: Int] = [.never: 0, .ask: 1, .always: 2]
        var isWithdrawal = false
        for scope in scopes {
            var setting = settings[key(scope)] ?? Setting(choice: .ask)
            if openness[choice]! < openness[setting.choice]! {
                setting.withdrawnAt = now
                isWithdrawal = true
            }
            setting.choice = choice
            settings[key(scope)] = setting
            if choice == .never && scope.kind == .transactions { rows = rows.filter { $0.value.accountID != scope.accountID } }
        }
        return isWithdrawal
    }

    public mutating func allowRows(_ allowed: [LookupAnswer.Row]) {
        for row in allowed { rows[row.id] = SharedRow(accountID: row.accountID, text: row.text) }
    }

    public mutating func forgetRows(now: Double = Date().timeIntervalSince1970) {
        for accountID in Set(rows.values.map(\.accountID)) {
            settings[key(SharingScope(accountID, .transactions)), default: Setting(choice: .ask)].withdrawnAt = now
        }
        rows = [:]
    }

    /// Whether an earlier answer may be sent again as part of its chat. Not if it rests on something the user has since taken back.
    public func allowsAgain(_ message: ChatMessage) -> Bool {
        message.sources.allSatisfy { scope in
            guard let setting = settings[key(scope)] else { return true }
            return setting.choice != .never && message.createdAt > setting.withdrawnAt ?? -.infinity
        }
    }
}

/// The answer to one of Claude's lookups, before it is sent. `text` is exactly what Claude would get.
public struct LookupAnswer: Sendable {
    /// A transaction that the user can hold back.
    public struct Row: Identifiable, Sendable {
        public let id: String
        public let accountID: String
        public let line: TransactionLine
        /// The transaction with nothing hidden, to notice when it changes. It is never sent.
        let text: String
    }

    public let text: String
    /// nil when the answer holds nothing to ask about: a complaint about a date, or the list of account types.
    public let kind: SharedKind?
    /// Every account the answer rests on, even one that has nothing to show: that is information too.
    public let scopes: Set<SharingScope>
    /// The transactions in `text`, if it holds any.
    public let rows: [Row]
    /// All matches, on this page or not, when the user has allowed single rows before.
    private let matches: [(id: String, accountID: String, text: String)]
    private let shortened: @Sendable (Set<String>) -> String

    init(_ text: String, _ kind: SharedKind, _ accounts: [Account]) {
        self.init(text: text, kind: kind, accounts: accounts, rows: [], matches: []) { _ in text }
    }

    init(text: String, kind: SharedKind, accounts: [Account], rows: [Row], matches: [(id: String, accountID: String, text: String)],
         shortened: @escaping @Sendable (Set<String>) -> String) {
        self.text = text
        self.kind = kind
        scopes = Set(accounts.map { SharingScope($0.id, kind) })
        self.rows = rows
        self.matches = matches
        self.shortened = shortened
    }

    /// For text that goes out without asking. `scopes` are the permissions it relies on.
    init(unasked text: String, scopes: Set<SharingScope> = []) {
        self.text = text
        kind = nil
        self.scopes = scopes
        rows = []
        matches = []
        shortened = { _ in text }
    }

    /// The answer with only these rows. Without all of them it has no totals, which would give the others away.
    public func text(sending ids: Set<String>) -> String { rows.allSatisfy { ids.contains($0.id) } ? text : shortened(ids) }

    public func needsApproval(_ sharing: Sharing) -> Bool {
        guard kind != nil else { return false }
        if !scopes.isEmpty && scopes.allSatisfy({ sharing.choice($0) == .always }) { return false }
        let areRowsAllowed = !matches.isEmpty && matches.allSatisfy {
            sharing.choice(SharingScope($0.accountID, .transactions)) == .always || sharing.allowsRow(id: $0.id, text: $0.text)
        }
        return !areRowsAllowed
    }

    /// The answer laid out for reading. Nothing is left out except, if asked, the transactions, which are shown as `rows`.
    public func outline(withoutRows: Bool = false) -> [OutlineLine] {
        guard case .object(var fields)? = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else { return [OutlineLine(level: 0, label: text, value: "")] }
        if withoutRows { fields["transactions"] = nil }
        return OutlineLine.make(.object(fields), level: 0)
    }
}

public struct OutlineLine: Equatable, Sendable {
    public let level: Int
    public let label: String
    public let value: String

    fileprivate static func make(_ value: JSONValue, level: Int) -> [OutlineLine] {
        switch value {
        case .scalar(let text): return [OutlineLine(level: level, label: text, value: "")]
        case .object(let fields):
            return fields.sorted { $0.key < $1.key }.flatMap { key, value -> [OutlineLine] in
                if case .scalar(let text) = value { return [OutlineLine(level: level, label: words(key), value: text)] }
                return [OutlineLine(level: level, label: words(key), value: "")] + make(value, level: level + 1)
            }
        case .array(let items):
            return items.flatMap { item -> [OutlineLine] in
                guard case .object(let fields) = item else { return make(item, level: level) }
                // One line per item: what it is, then its other facts.
                let title = ["name", "ticker", "category", "type"].first { fields[$0] != nil } ?? ""
                var facts: [String] = [], nested: [String: JSONValue] = [:]
                for (key, value) in fields.sorted(by: { $0.key < $1.key }) where key != title {
                    if case .scalar(let text) = value { facts.append("\(words(key)): \(text)") } else { nested[key] = value }
                }
                var label = ""
                if case .scalar(let text)? = fields[title] { label = text }
                return [OutlineLine(level: level, label: label, value: facts.joined(separator: "  ·  "))] + make(.object(nested), level: level + 1)
            }
        }
    }

    private static func words(_ key: String) -> String {
        let text = key.replacingOccurrences(of: "_", with: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

private indirect enum JSONValue: Decodable {
    case scalar(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .scalar(value ? "Yes" : "No") }
        else if let value = try? container.decode(Int.self) { self = .scalar(String(value)) }
        else if let value = try? container.decode(String.self) { self = .scalar(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }
}
