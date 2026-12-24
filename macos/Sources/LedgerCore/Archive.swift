import Foundation

/// Reads and writes the Rails app's data export: four CSV files and `all.ndjson`, one JSON object per line.
public enum Archive {
    public static func export(_ snapshot: Snapshot) -> [String: String] {
        let book = snapshot.book
        let entries = LedgerEngine.chronological(book.entries.all)
        func name(_ accountID: String) -> String { book.accounts[accountID]?.name ?? "" }

        var files: [String: String] = [:]
        files["accounts.csv"] = CSV.write([["id", "name", "type", "subtype", "balance", "currency", "created_at"]] + book.sortedAccounts.map {
            [$0.id, $0.name, $0.kind.rawValue, $0.subtype ?? "", snapshot.currentBalance($0.id).rounded(4).plain, $0.currency, timestamp($0.createdAt)]
        })
        files["transactions.csv"] = CSV.write([["date", "account_name", "amount", "name", "category", "tags", "notes", "currency"]] + entries.compactMap { entry in
            guard let info = entry.transaction else { return nil }
            return [entry.date.description, name(entry.accountID), entry.amount.plain, entry.name, book.categories[info.categoryID]?.name ?? "",
                    info.tagIDs.compactMap { book.tags[$0]?.name }.joined(separator: ","), entry.notes, entry.currency]
        })
        files["trades.csv"] = CSV.write([["date", "account_name", "ticker", "quantity", "price", "amount", "currency"]] + entries.compactMap { entry in
            guard let trade = entry.trade else { return nil }
            return [entry.date.description, name(entry.accountID), book.securities[trade.securityID]?.ticker ?? "",
                    trade.quantity.plain, trade.price.plain, entry.amount.plain, entry.currency]
        })
        files["categories.csv"] = CSV.write([["name", "color", "parent_category", "classification"]] + book.categoryTree.map {
            [$0.name, $0.colorHex, book.categories[$0.parentID]?.name ?? "", $0.flow.rawValue]
        })
        files["all.ndjson"] = lines(snapshot, entries).joined(separator: "\n") + "\n"
        return files
    }

    private static func timestamp(_ seconds: Double) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: seconds))
    }

    private static func lines(_ snapshot: Snapshot, _ entries: [Entry]) -> [String] {
        let book = snapshot.book
        var lines: [String] = []
        func add(_ type: String, _ data: [String: Any?]) {
            let object: [String: Any] = ["type": type, "data": data.mapValues { $0 ?? NSNull() }]
            if let json = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) {
                lines.append(String(decoding: json, as: UTF8.self))
            }
        }
        for account in book.sortedAccounts {
            add("Account", ["id": account.id, "name": account.name, "accountable_type": account.kind.rawValue, "subtype": account.subtype,
                            "balance": snapshot.currentBalance(account.id).rounded(4).plain, "currency": account.currency,
                            "classification": account.classification.rawValue, "status": account.isActive ? "active" : "disabled",
                            "created_at": timestamp(account.createdAt), "details": account.details])
        }
        for category in book.categoryTree {
            add("Category", ["id": category.id, "name": category.name, "color": category.colorHex, "lucide_icon": category.icon,
                             "classification": category.flow.rawValue, "parent_id": category.parentID])
        }
        for tag in book.sortedTags { add("Tag", ["id": tag.id, "name": tag.name, "color": tag.colorHex]) }
        for merchant in book.sortedMerchants { add("Merchant", ["id": merchant.id, "name": merchant.name, "color": merchant.colorHex]) }
        for entry in entries {
            var data: [String: Any?] = ["id": entry.id, "entry_id": entry.id, "account_id": entry.accountID, "date": entry.date.description,
                                        "amount": entry.amount.plain, "currency": entry.currency, "name": entry.name,
                                        "created_at": timestamp(entry.createdAt)]
            switch entry.payload {
            case .transaction(let info):
                data["notes"] = entry.notes
                data["excluded"] = entry.excluded
                data["category_id"] = info.categoryID
                data["merchant_id"] = info.merchantID
                data["tag_ids"] = info.tagIDs
                data["kind"] = info.kind.rawValue
                add("Transaction", data)
            case .trade(let trade):
                data["security_id"] = trade.securityID
                data["ticker"] = book.securities[trade.securityID]?.ticker
                data["qty"] = trade.quantity.plain
                data["price"] = trade.price.plain
                add("Trade", data)
            case .valuation(let kind):
                data["kind"] = kind.rawValue
                add("Valuation", data)
            }
        }
        for budget in book.budgets.all.sorted(by: { $0.month < $1.month }) {
            add("Budget", ["id": budget.id, "start_date": budget.month.description, "end_date": budget.month.endOfMonth.description,
                           "budgeted_spending": budget.spending?.plain, "expected_income": budget.expectedIncome?.plain, "currency": budget.currency])
            for (categoryID, amount) in budget.allocations.sorted(by: { $0.key < $1.key }) {
                add("BudgetCategory", ["budget_id": budget.id, "category_id": categoryID, "budgeted_spending": amount.plain, "currency": budget.currency])
            }
        }
        return lines
    }

    /// Builds a book from an `all.ndjson` file. Works for exports of the Rails app and of this one.
    /// Rails leaves transfers out of its export, so they are matched again.
    public static func read(_ text: String, currency: String, today: Day = .today) throws -> Book {
        var book = Book(currency: currency)
        var balances: [String: Decimal] = [:]
        var budgetMonths: [String: String] = [:]
        var number = 0
        var clock = Date().timeIntervalSince1970

        for line in text.split(whereSeparator: \.isNewline) {
            number += 1
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = object["type"] as? String, let data = object["data"] as? [String: Any] else {
                throw LedgerError("Line \(number) is not a line of a data export.")
            }
            let fields = Fields(type: type, line: number, data: data)
            clock += 0.001
            switch type {
            case "Account":
                let id = try fields.text("id")
                guard let kind = AccountKind(rawValue: try fields.text("accountable_type")) else { throw fields.bad("accountable_type") }
                var details = data["details"] as? [String: String] ?? [:]
                if let accountable = data["accountable"] as? [String: Any] { details.merge(railsDetails(accountable)) { $1 } }
                book.accounts.put(Account(id: id, name: try fields.text("name"), kind: kind, subtype: fields.optional("subtype"),
                                          currency: try fields.text("currency"), isActive: fields.optional("status") ?? "active" != "disabled",
                                          details: details, createdAt: clock))
                balances[id] = try fields.optionalDecimal("balance")
            case "Category":
                book.categories.put(Category(id: try fields.text("id"), name: try fields.text("name"), colorHex: fields.optional("color") ?? "#6172F3",
                                             icon: fields.optional("lucide_icon") ?? "shapes",
                                             flow: fields.optional("classification") == "income" ? .income : .expense, parentID: fields.optional("parent_id")))
            case "Tag":
                book.tags.put(Tag(id: try fields.text("id"), name: try fields.text("name"), colorHex: fields.optional("color") ?? "#6471eb"))
            case "Merchant":
                book.merchants.put(Merchant(id: try fields.text("id"), name: try fields.text("name"), colorHex: fields.optional("color") ?? "#6471eb"))
            case "Transaction", "Trade", "Valuation":
                let payload: Entry.Payload
                if type == "Transaction" {
                    payload = .transaction(TransactionInfo(categoryID: fields.optional("category_id"), merchantID: fields.optional("merchant_id"),
                                                           tagIDs: data["tag_ids"] as? [String] ?? [],
                                                           kind: fields.optional("kind").flatMap(TransactionKind.init(rawValue:)) ?? .standard))
                } else if type == "Trade" {
                    let securityID = try fields.text("security_id")
                    if book.securities[securityID] == nil { book.securities.put(Security(id: securityID, ticker: try fields.text("ticker"))) }
                    payload = .trade(TradeInfo(securityID: securityID, quantity: try fields.decimal("qty"), price: try fields.decimal("price")))
                } else {
                    // The Rails export has no kind for valuations, but the names it gives opening balances are fixed.
                    let kind = book.accounts[fields.optional("account_id")]?.kind ?? .depository
                    let isOpening = fields.optional("kind") == ValuationKind.openingAnchor.rawValue || fields.optional("name") == kind.valuationName(.openingAnchor)
                    payload = .valuation(isOpening ? .openingAnchor : .reconciliation)
                }
                guard let date = Day(iso: try fields.text("date")) else { throw fields.bad("date") }
                let id = try fields.text(data["entry_id"] == nil ? "id" : "entry_id")
                book.entries.put(Entry(id: id, accountID: try fields.text("account_id"), date: date,
                                       name: fields.optional("name") ?? type, amount: try fields.decimal("amount"), currency: try fields.text("currency"),
                                       notes: fields.optional("notes") ?? "", excluded: data["excluded"] as? Bool ?? false, createdAt: clock, payload: payload))
            case "Budget":
                guard let month = Day(iso: try fields.text("start_date")) else { throw fields.bad("start_date") }
                let budget = Budget(month: month, currency: fields.optional("currency") ?? currency,
                                    spending: try fields.optionalDecimal("budgeted_spending"), expectedIncome: try fields.optionalDecimal("expected_income"))
                budgetMonths[try fields.text("id")] = budget.id
                book.budgets.put(budget)
            case "BudgetCategory":
                guard let id = budgetMonths[try fields.text("budget_id")], let categoryID = fields.optional("category_id") else { continue }
                let amount = try fields.decimal("budgeted_spending")
                book.budgets.update(id) { $0.allocations[categoryID] = amount }
            default:
                continue
            }
        }
        guard !book.accounts.isEmpty else { throw LedgerError("The file has no accounts in it.") }
        // An entry may point at something the export left out, such as a merchant found by a bank feed.
        let categories = book.categories, merchants = book.merchants, tags = book.tags
        book.entries.updateAll { entry in
            guard var info = entry.transaction else { return }
            if categories[info.categoryID] == nil { info.categoryID = nil }
            if merchants[info.merchantID] == nil { info.merchantID = nil }
            info.tagIDs.removeAll { tags[$0] == nil }
            entry.transaction = info
        }
        for entry in book.entries.all where book.accounts[entry.accountID] == nil { book.entries.remove(entry.id) }
        for account in book.accounts.all { try addOpening(account, balance: balances[account.id] ?? 0, to: &book, today: today) }
        book.autoMatchTransfers(rates: RateTable(book.rates.all))
        return book
    }

    /// Bank-linked accounts have no opening balance in the Rails app. Working back from the exported balance gives one.
    private static func addOpening(_ account: Account, balance: Decimal, to book: inout Book, today: Day) throws {
        guard book.openingEntry(accountID: account.id) == nil else { return }
        let own = book.entries.all.filter { $0.accountID == account.id }
        guard !own.contains(where: { $0.valuation != nil }) || account.kind.balanceType == .cash else { return }
        var opening = balance
        if account.kind.balanceType != .nonCash || account.kind == .loan {
            let sum = own.filter { $0.valuation == nil && $0.currency == account.currency }.reduce(Decimal(0)) { $0 + $1.amount }
            opening += account.isAsset ? sum : -sum
        }
        if account.kind.balanceType == .investment { opening = max(opening, 0) }
        try book.setOpeningBalance(accountID: account.id, balance: opening, today: today)
    }

    private static func railsDetails(_ data: [String: Any]) -> [String: String] {
        let names: [String: DetailField] = [
            "available_credit": .availableCredit, "minimum_payment": .minimumPayment, "apr": .apr, "annual_fee": .annualFee,
            "expiration_date": .expirationDate, "interest_rate": .interestRate, "rate_type": .rateType, "term_months": .termMonths,
            "year_built": .yearBuilt, "area_value": .area, "area_unit": .areaUnit, "make": .make, "model": .model, "year": .year,
            "mileage_value": .mileage, "mileage_unit": .mileageUnit]
        var result: [String: String] = [:]
        for (key, field) in names {
            if let text = data[key] as? String { result[field.rawValue] = text }
            if let number = data[key] as? NSNumber { result[field.rawValue] = number.stringValue }
        }
        return result
    }

    private struct Fields {
        let type: String
        let line: Int
        let data: [String: Any]

        func bad(_ key: String) -> LedgerError { LedgerError("Line \(line) (\(type)) has no usable \"\(key)\".") }
        func optional(_ key: String) -> String? { data[key] as? String }
        func text(_ key: String) throws -> String {
            guard let value = optional(key) else { throw bad(key) }
            return value
        }
        func optionalDecimal(_ key: String) throws -> Decimal? {
            if let text = data[key] as? String {
                guard let value = Decimal(plain: text) else { throw bad(key) }
                return value
            }
            return (data[key] as? NSNumber)?.decimalValue
        }
        func decimal(_ key: String) throws -> Decimal {
            guard let value = try optionalDecimal(key) else { throw bad(key) }
            return value
        }
    }
}
