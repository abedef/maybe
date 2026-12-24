import Foundation

/// What a bank statement says, before any of it is in the book.
public struct Statement: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public var date: Day
        /// In the book's sign: negative is money into the account.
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
    /// The last 4 digits.
    public var accountNumber: String?
    public var accountKind: AccountKind?
    public var currency: String?
    /// For debts, balances are the amount owed.
    public var openingBalance: Decimal?
    public var openingDate: Day?
    public var closingBalance: Decimal?
    public var closingDate: Day?
    public var lines: [Line]
    public var warnings: [String]

    public init(bank: String? = nil, accountNumber: String? = nil, accountKind: AccountKind? = nil, currency: String? = nil,
                openingBalance: Decimal? = nil, openingDate: Day? = nil, closingBalance: Decimal? = nil, closingDate: Day? = nil,
                lines: [Line], warnings: [String] = []) {
        self.bank = bank
        self.accountNumber = accountNumber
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
