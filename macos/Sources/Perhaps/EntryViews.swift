import LedgerCore
import SwiftUI

/// One line of a transaction list.
struct EntryRow: View {
    let entry: Entry
    let snapshot: Snapshot
    var showsAccount = true

    var body: some View {
        let book = snapshot.book
        HStack(spacing: 10) {
            badge(book)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.name).fontWeight(.medium).lineLimit(1)
                    if let transfer = book.transfer(for: entry.id) {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.caption)
                            .foregroundStyle(transfer.status == .pending ? Color.orange : Color.secondary)
                            .help(transfer.status == .pending ? "Matched automatically. Select to confirm or reject." : "Transfer")
                    }
                    if entry.transaction?.kind == .oneTime {
                        Image(systemName: "asterisk").font(.caption).foregroundStyle(.orange).help("One-time. Left out of budgets and averages.")
                    }
                    if entry.excluded { Image(systemName: "eye.slash").font(.caption).foregroundStyle(.secondary).help("Excluded from reports") }
                }
                let detail = detail(book)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 12)
            if let info = entry.transaction, !info.kind.isTransfer || info.kind == .loanPayment {
                CategoryLabel(category: book.categories[info.categoryID] ?? .uncategorized)
            }
            Text(amountText)
                .monospacedDigit()
                .foregroundStyle(entry.valuation == nil && entry.isInflow ? Color.gain : Color.primary)
                .frame(minWidth: 105, alignment: .trailing)
        }
        .opacity(entry.excluded ? 0.55 : 1)
        .padding(.vertical, 3)
    }

    /// Shown from the user's side: money in is positive.
    private var amountText: String {
        if entry.valuation != nil { return money(entry.amount, entry.currency) }
        return (entry.isInflow ? "+" : "") + money(-entry.amount, entry.currency)
    }

    private func detail(_ book: Book) -> String {
        var parts: [String] = []
        if showsAccount, let account = book.accounts[entry.accountID] { parts.append(account.name) }
        if let info = entry.transaction {
            if let merchant = book.merchants[info.merchantID] { parts.append(merchant.name) }
            parts += info.tagIDs.compactMap { book.tags[$0].map { "#" + $0.name } }
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func badge(_ book: Book) -> some View {
        switch entry.payload {
        case .transaction(let info):
            if info.kind.isTransfer {
                Badge(symbol: "arrow.left.arrow.right", color: Color(hex: "#444CE7"))
            } else {
                let category = book.categories[info.categoryID] ?? .uncategorized
                Badge(symbol: Icons.symbol(category.icon), color: Color(hex: category.colorHex))
            }
        case .trade: Badge(symbol: "chart.line.uptrend.xyaxis", color: AccountKind.investment.color)
        case .valuation: Badge(symbol: "equal", color: .secondary)
        }
    }
}

/// Everything about the selected entry, editable in place.
struct EntryInspector: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    let entry: Entry

    private var book: Book { snapshot.book }

    private func edit(_ name: String, _ change: @escaping (inout Entry) -> Void) {
        let id = entry.id
        model.perform(name) { book in
            guard var entry = book.entries[id] else { return }
            change(&entry)
            try book.saveUserEdit(entry)
        }
    }

    private func editInfo(_ name: String, _ change: @escaping (inout TransactionInfo) -> Void) {
        edit(name) { entry in
            guard var info = entry.transaction else { return }
            change(&info)
            entry.transaction = info
        }
    }

    var body: some View {
        Form {
            Section {
                if entry.valuation != nil {
                    LabeledContent("Entry", value: entry.name)
                } else {
                    CommitField("Name", value: entry.name) { text in edit("Rename") { $0.name = text } }
                }
                DayPicker("Date", day: Binding(get: { entry.date }, set: { day in if day != entry.date { edit("Change Date") { $0.date = day } } }))
                if entry.trade == nil {
                    CommitField("Amount", value: AmountField.display(abs(entry.amount))) { text in
                        guard let amount = AmountField.parse(text) else {
                            model.errorMessage = "\"\(text)\" is not a number."
                            return
                        }
                        edit("Change Amount") { $0.amount = $0.valuation != nil ? amount : ($0.isInflow ? -abs(amount) : abs(amount)) }
                    }
                }
                if entry.transaction != nil {
                    Picker("Direction", selection: Binding(get: { entry.isInflow }, set: { inflow in
                        edit("Change Direction") { $0.amount = inflow ? -abs($0.amount) : abs($0.amount) }
                    })) {
                        Text("Money out").tag(false)
                        Text("Money in").tag(true)
                    }
                }
                LabeledContent("Account", value: book.accounts[entry.accountID]?.name ?? "")
                if entry.currency != book.currency {
                    LabeledContent("In \(book.currency)", value: money(abs(snapshot.inBookCurrency(entry)), book.currency))
                }
            }
            if let info = entry.transaction { transactionSections(info) }
            if let trade = entry.trade { tradeSection(trade) }
            if entry.transaction == nil { Section { notesField } }
            if entry.valuation != .openingAnchor {
                Section {
                    Button("Delete Entry", role: .destructive) {
                        let id = entry.id
                        model.perform("Delete Entry") { $0.deleteEntries([id]) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .id(entry.id)
    }

    private var notesField: some View {
        CommitField("Notes", value: entry.notes, axis: .vertical) { text in edit("Edit Notes") { $0.notes = text } }
    }

    private func tradeSection(_ trade: TradeInfo) -> some View {
        Section("Trade") {
            LabeledContent("Security", value: book.securities[trade.securityID]?.displayName ?? "")
            Picker("Type", selection: Binding(get: { trade.quantity < 0 }, set: { isSale in editTrade { $0.isSale = isSale } })) {
                Text("Buy").tag(false)
                Text("Sell").tag(true)
            }
            tradeNumber("Quantity", abs(trade.quantity)) { $0.quantity = $1 }
            tradeNumber("Price per share (\(entry.currency))", trade.price) { $0.price = $1 }
            LabeledContent("Total", value: money(abs(entry.amount), entry.currency))
            if let account = book.accounts[entry.accountID], let price = snapshot.currentPrice(accountID: account.id, securityID: trade.securityID) {
                LabeledContent("Price now", value: unitPrice(price, account.currency))
                if let gain = snapshot.gain(on: entry) { LabeledContent("Return") { TrendLabel(trend: gain, currency: account.currency) } }
            }
        }
    }

    private func tradeNumber(_ title: String, _ value: Decimal, _ change: @escaping (inout TradeEdit, Decimal) -> Void) -> some View {
        CommitField(title, value: AmountField.display(value)) { text in
            guard let number = AmountField.parse(text) else {
                model.errorMessage = "\"\(text)\" is not a number."
                return
            }
            editTrade { change(&$0, number) }
        }
    }

    private struct TradeEdit { var isSale: Bool, quantity: Decimal, price: Decimal }

    private func editTrade(_ change: @escaping (inout TradeEdit) -> Void) {
        let id = entry.id
        model.perform("Edit Trade") { book in
            // A field also commits as it goes away, which can be because the trade was deleted.
            guard let trade = book.entries[id]?.trade else { return }
            var edit = TradeEdit(isSale: trade.quantity < 0, quantity: abs(trade.quantity), price: trade.price)
            change(&edit)
            try book.editTrade(id, isSale: edit.isSale, quantity: edit.quantity, price: edit.price)
        }
    }

    @ViewBuilder private func transactionSections(_ info: TransactionInfo) -> some View {
        Section("Details") {
            if !info.kind.isTransfer || info.kind == .loanPayment {
                CategoryPicker(book: book, flow: entry.isInflow ? .income : .expense,
                               selection: Binding(get: { info.categoryID }, set: { id in editInfo("Change Category") { $0.categoryID = id } }))
            }
            Picker("Merchant", selection: Binding(get: { info.merchantID }, set: { id in editInfo("Change Merchant") { $0.merchantID = id } })) {
                Text("None").tag(String?.none)
                Divider()
                ForEach(book.sortedMerchants) { Text($0.name).tag(Optional($0.id)) }
            }
            TagMenu(book: book, selection: Binding(get: { info.tagIDs }, set: { ids in editInfo("Change Tags") { $0.tagIDs = ids } }))
            notesField
            Button("Make a Rule from This…") { model.draftRule(from: entry) }
        }
        Section {
            Toggle("Exclude from reports and budgets", isOn: Binding(get: { entry.excluded }, set: { on in edit("Exclude") { $0.excluded = on } }))
            if !info.kind.isTransfer {
                Toggle("One-time \(entry.isInflow ? "income" : "expense")", isOn: Binding(get: { info.kind == .oneTime }, set: { on in
                    editInfo("One-Time") { $0.kind = on ? .oneTime : .standard }
                }))
                .help("Counts in balances but not in budgets and averages")
            }
        }
        transferSection
    }

    @ViewBuilder private var transferSection: some View {
        if let transfer = book.transfer(for: entry.id) {
            let otherID = transfer.inflowID == entry.id ? transfer.outflowID : transfer.inflowID
            Section("Transfer") {
                if let other = book.entries[otherID] {
                    LabeledContent(transfer.inflowID == entry.id ? "From" : "To", value: book.accounts[other.accountID]?.name ?? "")
                    LabeledContent("Other side", value: "\(money(abs(other.amount), other.currency)), \(other.date.medium)")
                }
                CommitField("Transfer notes", value: transfer.notes, axis: .vertical) { text in
                    model.perform("Edit Transfer Notes") { $0.transfers.update(transfer.id) { $0.notes = text } }
                }
                if transfer.status == .pending {
                    HStack {
                        Button("Confirm") { model.perform("Confirm Transfer") { $0.confirmTransfer(transfer.id) } }
                        Button("Not a Transfer") { model.perform("Reject Transfer") { $0.rejectTransfer(transfer.id) } }
                    }
                } else {
                    Button("Unlink") { model.perform("Unlink Transfer") { $0.rejectTransfer(transfer.id) } }
                }
            }
        } else {
            let candidates = book.transferCandidates(rates: snapshot.rates, for: entry.id, includeRejected: true)
            if !candidates.isEmpty {
                Section("Match as a transfer with") {
                    ForEach(candidates.prefix(5), id: \.self) { candidate in
                        if let other = book.entries[candidate.inflowID == entry.id ? candidate.outflowID : candidate.inflowID] {
                            Button {
                                model.perform("Match Transfer") { try $0.matchTransfer(inflowID: candidate.inflowID, outflowID: candidate.outflowID) }
                            } label: {
                                LabeledContent(other.name, value: "\(book.accounts[other.accountID]?.name ?? ""), \(other.date.medium)")
                            }
                        }
                    }
                }
            }
            let others = book.sortedAccounts.filter { $0.isActive && $0.id != entry.accountID }
            if !others.isEmpty && entry.amount != 0 {
                Section {
                    Menu(entry.isInflow ? "Transfer From…" : "Transfer To…") {
                        ForEach(others) { account in Button(account.name) { addOtherSide(in: account) } }
                    }
                } footer: {
                    FormNote("Adds the missing side to the account you choose. If you also import that account's transactions, you'll get it twice.")
                }
            }
        }
    }

    private func addOtherSide(in account: Account) {
        let id = entry.id
        if model.perform("Make Transfer", { try $0.addOtherSide(of: id, in: account.id, rates: snapshot.rates) }) { model.updateRates() }
    }
}

struct TransactionForm: View {
    private enum Kind: String, CaseIterable { case expense = "Expense", income = "Income", transfer = "Transfer" }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let snapshot: Snapshot
    @State private var kind = Kind.expense
    @State private var name = ""
    @State private var amount: Decimal?
    @State private var date = Day.today
    @State private var accountID: String
    @State private var otherAccountID = ""
    @State private var categoryID: String?
    @State private var tagIDs: [String] = []
    @State private var currency: String
    @State private var notes = ""

    init(snapshot: Snapshot, accountID: String?) {
        self.snapshot = snapshot
        let account = snapshot.book.accounts[accountID] ?? snapshot.book.sortedAccounts.first { $0.isActive && $0.kind.balanceType == .cash }
            ?? snapshot.book.sortedAccounts.first
        _accountID = State(initialValue: account?.id ?? "")
        _currency = State(initialValue: account?.currency ?? snapshot.book.currency)
    }

    private var canSave: Bool {
        guard let amount, amount > 0, !accountID.isEmpty else { return false }
        return kind == .transfer ? !otherAccountID.isEmpty && otherAccountID != accountID : !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        SheetFrame(title: "New Transaction", action: "Add", canSubmit: canSave, submit: save) {
            Form {
                Picker("Type", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                if kind != .transfer { TextField("Name", text: $name) }
                AmountField("Amount", value: $amount)
                accountPicker(kind == .transfer ? "From" : "Account", $accountID)
                if kind == .transfer {
                    accountPicker("To", $otherAccountID)
                } else {
                    CurrencyPicker(code: $currency)
                    CategoryPicker(book: snapshot.book, flow: kind == .income ? .income : .expense, selection: $categoryID)
                    TagMenu(book: snapshot.book, selection: $tagIDs)
                }
                DayPicker("Date", day: $date)
                TextField("Notes", text: $notes, axis: .vertical)
            }
            .formStyle(.grouped)
        }
        .onChange(of: accountID) { currency = snapshot.book.accounts[accountID]?.currency ?? currency }
    }

    private func accountPicker(_ title: String, _ selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            if selection.wrappedValue.isEmpty { Text("Choose…").tag("") }
            ForEach(snapshot.book.sortedAccounts.filter(\.isActive)) { Text($0.name).tag($0.id) }
        }
    }

    private func save() {
        guard let amount else { return }
        let saved = model.perform("Add Transaction") { book in
            if kind == .transfer {
                try book.addTransfer(from: accountID, to: otherAccountID, amount: amount, date: date, notes: notes, rates: snapshot.rates)
            } else {
                try book.addTransaction(accountID: accountID, name: name, amount: kind == .income ? -amount : amount, currency: currency, date: date,
                                        categoryID: categoryID, tagIDs: tagIDs, notes: notes, rates: snapshot.rates)
            }
        }
        if saved {
            dismiss()
            model.updateRates()
        }
    }
}

struct TradeForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let snapshot: Snapshot
    let accountID: String
    @State private var isSale = false
    @State private var ticker = ""
    @State private var quantity: Decimal?
    @State private var price: Decimal?
    @State private var date = Day.today

    var body: some View {
        let currency = snapshot.book.accounts[accountID]?.currency ?? snapshot.book.currency
        SheetFrame(title: "New Trade", action: "Add", canSubmit: !ticker.isEmpty && (quantity ?? 0) > 0 && price != nil, submit: save) {
            Form {
                Picker("Type", selection: $isSale) {
                    Text("Buy").tag(false)
                    Text("Sell").tag(true)
                }
                .pickerStyle(.segmented)
                TextField("Ticker", text: $ticker, prompt: Text("VTI"))
                AmountField("Quantity", value: $quantity)
                AmountField("Price per share (\(currency))", value: $price)
                DayPicker("Date", day: $date)
                if let quantity, let price { LabeledContent("Total", value: money(quantity * price, currency)) }
            }
            .formStyle(.grouped)
        }
    }

    private func save() {
        guard let quantity, let price else { return }
        if model.perform(isSale ? "Add Sale" : "Add Purchase", {
            try $0.addTrade(accountID: accountID, ticker: ticker, isSale: isSale, quantity: quantity, price: price, date: date)
        }) {
            dismiss()
            model.updateRates()
        }
    }
}

struct BalanceForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let snapshot: Snapshot
    let accountID: String
    let entryID: String?
    @State private var balance: Decimal?
    @State private var date: Day
    @State private var correctsOpening: Bool
    private let canCorrectOpening: Bool

    init(snapshot: Snapshot, accountID: String, entryID: String?) {
        self.snapshot = snapshot
        self.accountID = accountID
        self.entryID = entryID
        let entry = snapshot.book.entries[entryID]
        _balance = State(initialValue: entry?.amount ?? snapshot.currentBalance(accountID).rounded(2))
        _date = State(initialValue: entry?.date ?? .today)
        // With transactions in the account, a wrong balance nearly always means it started out wrong.
        canCorrectOpening = entry == nil && snapshot.book.followsFromOpening(accountID)
            && snapshot.entries[accountID]?.contains { $0.valuation == nil } ?? false
        _correctsOpening = State(initialValue: canCorrectOpening)
    }

    var body: some View {
        let account = snapshot.book.accounts[accountID]
        let before = snapshot.balance(accountID: accountID, on: date)?.end
        SheetFrame(title: "Update Balance", action: "Save", canSubmit: balance != nil && (!correctsOpening || before != nil), submit: save) {
            Form {
                AmountField(account?.isAsset == false ? "Amount owed" : "Balance", value: $balance)
                DayPicker("On", day: $date)
                if let account, let balance, let before, before != balance {
                    LabeledContent("Change", value: "\(money(before, account.currency)) → \(money(balance, account.currency))")
                }
                if canCorrectOpening {
                    Picker("How", selection: $correctsOpening) {
                        Text("Correct the opening balance").tag(true)
                        Text("Set the balance from this day on").tag(false)
                    }
                    .pickerStyle(.radioGroup)
                }
                Text(correctsOpening ? "The whole history shifts, so that the transactions lead to this balance." : "Later transactions build on this balance.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
        }
    }

    private func save() {
        guard let balance else { return }
        let before = snapshot.balance(accountID: accountID, on: date)?.end
        let saved = model.perform("Update Balance") { book in
            if correctsOpening, let before {
                try book.correctOpening(accountID: accountID, by: balance - before)
            } else {
                try book.reconcile(accountID: accountID, balance: balance, date: date, replacing: entryID)
            }
        }
        if saved { dismiss() }
    }
}
