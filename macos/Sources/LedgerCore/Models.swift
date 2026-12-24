import Foundation

public func newID() -> String { UUID().uuidString.lowercased() }

public enum Classification: String, Codable, CaseIterable, Sendable { case asset, liability }

public enum AccountKind: String, Codable, CaseIterable, Identifiable, Sendable {
    // Raw values match the Rails `accountable_type`. Order is the display order.
    case depository = "Depository"
    case investment = "Investment"
    case crypto = "Crypto"
    case property = "Property"
    case vehicle = "Vehicle"
    case otherAsset = "OtherAsset"
    case creditCard = "CreditCard"
    case loan = "Loan"
    case otherLiability = "OtherLiability"

    /// Which part of a balance an account's entries move.
    public enum BalanceType: Sendable { case cash, nonCash, investment }

    public var id: String { rawValue }

    public var classification: Classification {
        switch self {
        case .creditCard, .loan, .otherLiability: return .liability
        default: return .asset
        }
    }

    public var balanceType: BalanceType {
        switch self {
        case .depository, .creditCard: return .cash
        case .investment, .crypto: return .investment
        case .property, .vehicle, .otherAsset, .loan, .otherLiability: return .nonCash
        }
    }

    public var groupName: String {
        switch self {
        case .depository: return "Cash"
        case .investment: return "Investments"
        case .crypto: return "Crypto"
        case .property: return "Properties"
        case .vehicle: return "Vehicles"
        case .otherAsset: return "Other Assets"
        case .creditCard: return "Credit Cards"
        case .loan: return "Loans"
        case .otherLiability: return "Other Liabilities"
        }
    }

    public var singularName: String {
        switch self {
        case .depository: return "Cash"
        case .investment: return "Investment"
        case .crypto: return "Crypto"
        case .property: return "Property"
        case .vehicle: return "Vehicle"
        case .otherAsset: return "Other Asset"
        case .creditCard: return "Credit Card"
        case .loan: return "Loan"
        case .otherLiability: return "Other Liability"
        }
    }

    public var colorHex: String {
        switch self {
        case .depository: return "#875BF7"
        case .investment: return "#1570EF"
        case .crypto, .otherLiability: return "#737373"
        case .property: return "#06AED4"
        case .vehicle: return "#F23E94"
        case .otherAsset: return "#12B76A"
        case .creditCard: return "#F13636"
        case .loan: return "#D444F1"
        }
    }

    public var subtypes: [(key: String, label: String)] {
        switch self {
        case .depository:
            return [("checking", "Checking"), ("savings", "Savings"), ("hsa", "Health Savings Account"),
                    ("cd", "Certificate of Deposit"), ("money_market", "Money Market")]
        case .investment:
            return [("brokerage", "Brokerage"), ("pension", "Pension"), ("retirement", "Retirement"),
                    ("401k", "401(k)"), ("roth_401k", "Roth 401(k)"), ("529_plan", "529 Plan"),
                    ("hsa", "Health Savings Account"), ("mutual_fund", "Mutual Fund"),
                    ("ira", "Traditional IRA"), ("roth_ira", "Roth IRA"), ("angel", "Angel")]
        case .property:
            return [("single_family_home", "Single Family Home"), ("multi_family_home", "Multi-Family Home"),
                    ("condominium", "Condominium"), ("townhouse", "Townhouse"),
                    ("investment_property", "Investment Property"), ("second_home", "Second Home")]
        case .loan:
            return [("mortgage", "Mortgage"), ("student", "Student Loan"), ("auto", "Auto Loan"), ("other", "Other Loan")]
        case .creditCard:
            return [("credit_card", "Credit Card")]
        default:
            return []
        }
    }

    public func subtypeLabel(_ key: String?) -> String? {
        key.flatMap { key in subtypes.first { $0.key == key }?.label }
    }

    /// Extra facts recorded for this kind of account.
    public var detailFields: [DetailField] {
        switch self {
        case .creditCard: return [.availableCredit, .minimumPayment, .apr, .annualFee, .expirationDate]
        case .loan: return [.interestRate, .rateType, .termMonths]
        case .property: return [.yearBuilt, .area, .areaUnit, .address]
        case .vehicle: return [.make, .model, .year, .mileage, .mileageUnit]
        default: return []
        }
    }

    /// The names given to the balance entries the app writes.
    public func valuationName(_ kind: ValuationKind) -> String {
        switch (kind, self) {
        case (.openingAnchor, .property), (.openingAnchor, .vehicle): return "Original purchase price"
        case (.openingAnchor, .loan): return "Original principal"
        case (.openingAnchor, .investment), (.openingAnchor, .crypto), (.openingAnchor, .otherAsset): return "Opening account value"
        case (.openingAnchor, _): return "Opening balance"
        case (.reconciliation, .loan): return "Manual principal update"
        case (.reconciliation, .property), (.reconciliation, .vehicle), (.reconciliation, .investment),
             (.reconciliation, .crypto), (.reconciliation, .otherAsset): return "Manual value update"
        case (.reconciliation, _): return "Manual balance update"
        }
    }
}

public enum DetailField: String, CaseIterable, Sendable {
    case availableCredit, minimumPayment, apr, annualFee, expirationDate
    case interestRate, rateType, termMonths
    case yearBuilt, area, areaUnit, address
    case make, model, year, mileage, mileageUnit

    public var label: String {
        switch self {
        case .availableCredit: return "Available credit"
        case .minimumPayment: return "Minimum payment"
        case .apr: return "APR (%)"
        case .annualFee: return "Annual fee"
        case .expirationDate: return "Expiration date"
        case .interestRate: return "Interest rate (%)"
        case .rateType: return "Rate type"
        case .termMonths: return "Term (months)"
        case .yearBuilt: return "Year built"
        case .area: return "Area"
        case .areaUnit: return "Area unit"
        case .address: return "Address"
        case .make: return "Make"
        case .model: return "Model"
        case .year: return "Year"
        case .mileage: return "Mileage"
        case .mileageUnit: return "Mileage unit"
        }
    }
}

public struct Account: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var kind: AccountKind
    public var subtype: String?
    public var currency: String
    /// Disabled accounts keep their history but leave every total and report.
    public var isActive: Bool
    public var details: [String: String]
    public var importID: String?
    public var createdAt: Double

    public init(id: String = newID(), name: String, kind: AccountKind, subtype: String? = nil, currency: String,
                isActive: Bool = true, details: [String: String] = [:], importID: String? = nil,
                createdAt: Double = Date().timeIntervalSince1970) {
        self.id = id
        self.name = name
        self.kind = kind
        self.subtype = subtype
        self.currency = currency
        self.isActive = isActive
        self.details = details
        self.importID = importID
        self.createdAt = createdAt
    }

    public var classification: Classification { kind.classification }
    public var isAsset: Bool { classification == .asset }

    public subscript(field: DetailField) -> String {
        get { details[field.rawValue] ?? "" }
        set { details[field.rawValue] = newValue.isEmpty ? nil : newValue }
    }
}

public enum TransactionKind: String, Codable, CaseIterable, Sendable {
    case standard
    /// Money moved between own accounts. Not income or spending.
    case fundsMovement = "funds_movement"
    /// Paying a credit card. The card's own transactions are the spending.
    case cardPayment = "cc_payment"
    /// Paying a loan. Counts as spending.
    case loanPayment = "loan_payment"
    /// Real, but left out of budgets and averages.
    case oneTime = "one_time"

    public var isTransfer: Bool { self == .fundsMovement || self == .cardPayment || self == .loanPayment }
    public var countsInReports: Bool { self == .standard || self == .loanPayment }

    /// The kind of the paying side of a transfer into `destination`.
    public static func outflow(to destination: Account) -> TransactionKind {
        if destination.kind == .loan { return .loanPayment }
        return destination.isAsset ? .fundsMovement : .cardPayment
    }
}

public enum ValuationKind: String, Codable, Sendable {
    case openingAnchor = "opening_anchor"
    case reconciliation
}

public struct TransactionInfo: Equatable, Sendable {
    public var categoryID: String?
    public var merchantID: String?
    public var tagIDs: [String]
    public var kind: TransactionKind

    public init(categoryID: String? = nil, merchantID: String? = nil, tagIDs: [String] = [], kind: TransactionKind = .standard) {
        self.categoryID = categoryID
        self.merchantID = merchantID
        self.tagIDs = tagIDs
        self.kind = kind
    }
}

public struct TradeInfo: Equatable, Sendable {
    public var securityID: String
    /// Negative for a sale.
    public var quantity: Decimal
    public var price: Decimal

    public init(securityID: String, quantity: Decimal, price: Decimal) {
        self.securityID = securityID
        self.quantity = quantity
        self.price = price
    }
}

/// Fields a user edit protects from being overwritten by rules.
public enum LockableField: String, Codable, Sendable { case name, category, merchant, tags }

/// One dated line in an account's ledger.
public struct Entry: Identifiable, Equatable, Sendable {
    public enum Payload: Equatable, Sendable {
        case transaction(TransactionInfo)
        case trade(TradeInfo)
        case valuation(ValuationKind)
    }

    public var id: String
    public var accountID: String
    public var date: Day
    public var name: String
    /// Negative is money into the account, positive is money out.
    /// For a valuation it is the account's absolute value on `date`.
    public var amount: Decimal
    public var currency: String
    public var notes: String
    public var excluded: Bool
    public var importID: String?
    public var createdAt: Double
    public var locked: Set<LockableField>
    public var payload: Payload

    public init(id: String = newID(), accountID: String, date: Day, name: String, amount: Decimal, currency: String,
                notes: String = "", excluded: Bool = false, importID: String? = nil,
                createdAt: Double = Date().timeIntervalSince1970, locked: Set<LockableField> = [],
                payload: Payload = .transaction(TransactionInfo())) {
        self.id = id
        self.accountID = accountID
        self.date = date
        self.name = name
        self.amount = amount.rounded(4)
        self.currency = currency
        self.notes = notes
        self.excluded = excluded
        self.importID = importID
        self.createdAt = createdAt
        self.locked = locked
        self.payload = payload
    }

    /// nil for trades and valuations. Setting it turns the entry into a transaction.
    public var transaction: TransactionInfo? {
        get { if case .transaction(let info) = payload { return info } else { return nil } }
        set { if let newValue { payload = .transaction(newValue) } }
    }

    public var trade: TradeInfo? {
        if case .trade(let info) = payload { return info } else { return nil }
    }

    public var valuation: ValuationKind? {
        if case .valuation(let kind) = payload { return kind } else { return nil }
    }

    public var isInflow: Bool { amount < 0 }
}

public struct Category: Identifiable, Equatable, Sendable {
    public enum Flow: String, Codable, CaseIterable, Sendable { case income, expense }

    public var id: String
    public var name: String
    public var colorHex: String
    /// A Lucide icon name, as stored by the Rails app.
    public var icon: String
    public var flow: Flow
    public var parentID: String?

    public init(id: String = newID(), name: String, colorHex: String = "#6172F3", icon: String = "shapes",
                flow: Flow = .expense, parentID: String? = nil) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.icon = icon
        self.flow = flow
        self.parentID = parentID
    }

    public static let uncategorizedID = "uncategorized"
    public static let uncategorized = Category(id: uncategorizedID, name: "Uncategorized", colorHex: "#737373", icon: "circle-dashed")

    public static let palette = ["#e99537", "#4da568", "#6471eb", "#db5a54", "#df4e92",
                                 "#c44fe9", "#eb5429", "#61c9ea", "#805dee", "#6ad28a"]

    public static func defaults() -> [Category] {
        [
            Category(name: "Income", colorHex: "#e99537", icon: "circle-dollar-sign", flow: .income),
            Category(name: "Loan Payments", colorHex: "#6471eb", icon: "credit-card"),
            Category(name: "Fees", colorHex: "#6471eb", icon: "credit-card"),
            Category(name: "Entertainment", colorHex: "#df4e92", icon: "drama"),
            Category(name: "Food & Drink", colorHex: "#eb5429", icon: "utensils"),
            Category(name: "Shopping", colorHex: "#e99537", icon: "shopping-cart"),
            Category(name: "Home Improvement", colorHex: "#6471eb", icon: "house"),
            Category(name: "Healthcare", colorHex: "#4da568", icon: "pill"),
            Category(name: "Personal Care", colorHex: "#4da568", icon: "pill"),
            Category(name: "Services", colorHex: "#4da568", icon: "briefcase"),
            Category(name: "Gifts & Donations", colorHex: "#61c9ea", icon: "hand-helping"),
            Category(name: "Transportation", colorHex: "#df4e92", icon: "bus"),
            Category(name: "Travel", colorHex: "#df4e92", icon: "plane"),
            Category(name: "Rent & Utilities", colorHex: "#db5a54", icon: "lightbulb"),
        ]
    }
}

public struct Tag: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var colorHex: String

    public init(id: String = newID(), name: String, colorHex: String = "#6471eb") {
        self.id = id
        self.name = name
        self.colorHex = colorHex
    }
}

public struct Merchant: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var colorHex: String

    public init(id: String = newID(), name: String, colorHex: String = "#6471eb") {
        self.id = id
        self.name = name
        self.colorHex = colorHex
    }
}

public struct Security: Identifiable, Equatable, Sendable {
    public var id: String
    public var ticker: String
    public var name: String

    public init(id: String = newID(), ticker: String, name: String = "") {
        self.id = id
        self.ticker = ticker.uppercased()
        self.name = name
    }

    public var displayName: String { name.isEmpty ? ticker : name }
}

public struct SecurityPrice: Identifiable, Equatable, Sendable {
    public var securityID: String
    public var date: Day
    public var price: Decimal
    public var currency: String
    /// Came from a price service. The rest were entered by the user.
    public var isDownloaded: Bool

    public init(securityID: String, date: Day, price: Decimal, currency: String, isDownloaded: Bool = false) {
        self.securityID = securityID
        self.date = date
        self.price = price
        self.currency = currency
        self.isDownloaded = isDownloaded
    }

    /// One price per security per day.
    public var id: String { "\(securityID)|\(date)" }
}

public struct ExchangeRate: Identifiable, Equatable, Sendable {
    public var from: String
    public var to: String
    public var date: Day
    public var rate: Decimal

    public init(from: String, to: String, date: Day, rate: Decimal) {
        self.from = from
        self.to = to
        self.date = date
        self.rate = rate
    }

    public var id: String { "\(from)|\(to)|\(date)" }
}

/// Links the two transactions of one movement of money. IDs are entry IDs.
public struct Transfer: Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// Found by the matcher; the user can still reject it.
        case pending
        case confirmed
    }

    public var id: String
    public var inflowID: String
    public var outflowID: String
    public var status: Status
    public var notes: String

    public init(id: String = newID(), inflowID: String, outflowID: String, status: Status = .pending, notes: String = "") {
        self.id = id
        self.inflowID = inflowID
        self.outflowID = outflowID
        self.status = status
        self.notes = notes
    }
}

/// A pair the user said is not a transfer, so the matcher never proposes it again.
public struct RejectedTransfer: Identifiable, Equatable, Sendable {
    public var inflowID: String
    public var outflowID: String

    public init(inflowID: String, outflowID: String) {
        self.inflowID = inflowID
        self.outflowID = outflowID
    }

    public var id: String { "\(inflowID)|\(outflowID)" }
}

public struct Rule: Identifiable, Equatable, Sendable {
    public enum Field: String, Codable, CaseIterable, Sendable {
        case name = "transaction_name"
        case amount = "transaction_amount"
        case merchant = "transaction_merchant"
    }

    public enum Operator: String, Codable, Sendable {
        case contains = "like"
        case equal = "="
        case greater = ">"
        case greaterOrEqual = ">="
        case less = "<"
        case lessOrEqual = "<="

        public var label: String {
            switch self {
            case .contains: return "contains"
            case .equal: return "is equal to"
            case .greater: return "is greater than"
            case .greaterOrEqual: return "is at least"
            case .less: return "is less than"
            case .lessOrEqual: return "is at most"
            }
        }
    }

    public enum ActionKind: String, Codable, CaseIterable, Sendable {
        case setCategory = "set_transaction_category"
        case setTags = "set_transaction_tags"
        case setMerchant = "set_transaction_merchant"
        case setName = "set_transaction_name"
    }

    public struct Condition: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var field: Field
        public var op: Operator
        public var value: String

        public init(id: String = newID(), field: Field, op: Operator, value: String) {
            self.id = id
            self.field = field
            self.op = op
            self.value = value
        }
    }

    /// Conditions inside a group combine with `matchAny`; groups themselves must all match.
    public struct Group: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var matchAny: Bool
        public var conditions: [Condition]

        public init(id: String = newID(), matchAny: Bool = false, conditions: [Condition]) {
            self.id = id
            self.matchAny = matchAny
            self.conditions = conditions
        }
    }

    public struct Action: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var kind: ActionKind
        /// A category, tag or merchant ID, or the new name.
        public var value: String

        public init(id: String = newID(), kind: ActionKind, value: String) {
            self.id = id
            self.kind = kind
            self.value = value
        }
    }

    public var id: String
    public var name: String
    public var isActive: Bool
    /// Transactions before this day are left alone. nil means all of them.
    public var effectiveDate: Day?
    public var groups: [Group]
    public var actions: [Action]
    public var createdAt: Double

    public init(id: String = newID(), name: String = "", isActive: Bool = true, effectiveDate: Day? = nil,
                groups: [Group] = [], actions: [Action] = [], createdAt: Double = Date().timeIntervalSince1970) {
        self.id = id
        self.name = name
        self.isActive = isActive
        self.effectiveDate = effectiveDate
        self.groups = groups
        self.actions = actions
        self.createdAt = createdAt
    }
}

public struct Budget: Identifiable, Equatable, Sendable {
    /// First day of the month.
    public var month: Day
    public var currency: String
    /// nil until the user sets the budget up.
    public var spending: Decimal?
    public var expectedIncome: Decimal?
    /// Amount per category ID.
    public var allocations: [String: Decimal]

    public init(month: Day, currency: String, spending: Decimal? = nil, expectedIncome: Decimal? = nil,
                allocations: [String: Decimal] = [:]) {
        self.month = month.startOfMonth
        self.currency = currency
        self.spending = spending
        self.expectedIncome = expectedIncome
        self.allocations = allocations
    }

    public var id: String { month.description }
}

/// Remembers a finished import so it can be undone later.
public struct ImportRecord: Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: String
    public var fileName: String
    public var rowCount: Int
    public var createdAt: Double

    public init(id: String = newID(), kind: String, fileName: String, rowCount: Int,
                createdAt: Double = Date().timeIntervalSince1970) {
        self.id = id
        self.kind = kind
        self.fileName = fileName
        self.rowCount = rowCount
        self.createdAt = createdAt
    }
}
