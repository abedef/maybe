import Foundation

/// An account statement read from something other than a CSV file, such as a PDF, ready for `ImportDraft`.
public struct Statement: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public var date: Day
        /// In the book's sign: negative is money into the account, so a card payment is negative.
        public var amount: Decimal
        public var name: String
        public var notes: String

        public init(date: Day, amount: Decimal, name: String, notes: String = "") {
            self.date = date
            self.amount = amount
            self.name = name
            self.notes = notes
        }
    }

    public var bank: String?
    /// The last four digits, which is all the app keeps of an account number.
    public let accountNumber: String?
    public var accountKind: AccountKind?
    public var currency: String?
    /// For a card or loan, the amount owed as a positive number.
    public var openingBalance: Decimal?
    public var openingDate: Day?
    public var closingBalance: Decimal?
    public var closingDate: Day?
    public var lines: [Line]
    /// Shown while the rows are checked, for example when the lines don't add up to the closing balance.
    public var warnings: [String]

    public init(bank: String? = nil, accountNumber: String? = nil, accountKind: AccountKind? = nil, currency: String? = nil,
                openingBalance: Decimal? = nil, openingDate: Day? = nil, closingBalance: Decimal? = nil, closingDate: Day? = nil,
                lines: [Line], warnings: [String] = []) {
        self.bank = bank
        self.accountNumber = accountNumber.flatMap(FileAccount.lastFour)
        self.accountKind = accountKind
        self.currency = currency
        self.openingBalance = openingBalance
        self.openingDate = openingDate
        self.closingBalance = closingBalance
        self.closingDate = closingDate
        self.lines = lines
        self.warnings = warnings
    }
}

/// What a bank's file says about an account the rows belong to.
public struct FileAccount: Equatable, Sendable {
    public var bank: String?
    /// Enough of the account number to know the account again. nil when the file doesn't tell accounts apart.
    public var number: String?
    /// The bank's own word for the account, such as "Chequing" or "Visa".
    public var label: String?
    public var kind: AccountKind?
    public var subtype: String?
    public var currency: String?
    public var openingBalance: Decimal?
    public var openingDate: Day?

    /// Shown to the user, and the name of the account if a new one is made.
    public var name: String {
        let words = [bank, label ?? kind?.singularName, number.map { "••" + $0 }].compactMap { $0 }
        return words.isEmpty ? "This statement" : words.joined(separator: " ")
    }

    /// Remembered on the account the user picks, so the next file finds it.
    var identity: String? { number.map { "\(bank ?? "") \($0)".trimmingCharacters(in: .whitespaces) } }

    static func lastFour(_ text: String) -> String? {
        let digits = text.filter { $0.isASCII && $0.isNumber }
        return digits.isEmpty ? nil : String(digits.suffix(4))
    }
}

extension Account {
    private static let statementNumbersKey = "statement_numbers"

    /// The accounts in bank files that go to this one, such as "RBC 1234".
    public internal(set) var statementNumbers: [String] {
        get { details[Account.statementNumbersKey]?.split(separator: ",").map(String.init) ?? [] }
        set { details[Account.statementNumbersKey] = newValue.isEmpty ? nil : newValue.joined(separator: ",") }
    }

    private static let firstStatementKey = "first_statement"

    /// When the earliest imported statement with an opening balance starts.
    var firstStatement: Day? {
        get { details[Account.firstStatementKey].flatMap(Day.init(iso:)) }
        set { details[Account.firstStatementKey] = newValue?.description }
    }
}
